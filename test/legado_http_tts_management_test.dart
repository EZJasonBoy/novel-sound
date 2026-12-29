import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_http_tts_preview.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/system_tts.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart' show MemoryReaderStore;

const _source = 'https://8.8.8.8/catalog.json';
const _speech =
    'https://8.8.4.4/read?t={{speakTextEncoded}}&id={{currentToneID}}';

Map<String, Object> _rule(int id) => {
  'id': id,
  'name': '规则$id',
  'url': _speech,
  'speakersJson': jsonEncode([
    {'speakerName': '甲', 'toneID': 5},
    {
      'groupName': '普通话',
      'items': [
        {
          'name': '乙',
          'toneId': 'A&B',
          'tags': ['女声'],
        },
      ],
    },
  ]),
  'emotions': [
    {'name': '高兴', 'tag': 'happy'},
    {'emotionName': '平静', 'emotionTag': 'neutral'},
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoHttpTtsStore.instance;
  final prefs = AudioPreferences.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
    prefs.resetForTest();
    await store.load();
    await prefs.load();
  });

  test('撤销默认后写规则失败，原规则保留但重启后也不再自动使用', () async {
    final original = SharedPreferencesStorePlatform.instance;
    final storage = _FailRules();
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = storage;
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = original;
    });
    await store.saveRule(LegadoHttpTtsRule.fromJson(_rule(1)));
    await prefs.setListenEngine(ListenEngine.http);
    storage.fail = true;
    await expectLater(store.delete('1'), throwsStateError);
    expect(store.selectedRule, isNull);
    expect(store.rules.single.id, '1');
    store.resetForTest();
    await store.load();
    expect(store.selectedRule, isNull);
    expect(store.rules.single.id, '1');
    expect(prefs.listenEngine.value, ListenEngine.system);
  });

  test('分组与扁平音色可混用，真实请求按选择展开 URL、请求头和 body', () async {
    final rule = LegadoHttpTtsRule.fromJson({
      ..._rule(5),
      'url':
          '$_speech,${jsonEncode({
            'method': 'POST',
            'headers': {'X-Emotion': '{{currentEmotionTag}}'},
            'body': '{{currentSpeakerName}}/{{currentEmotionName}}:{{speakText}}',
          })}',
    });
    expect(rule.id, '5');
    expect(rule.speakers.map((e) => e.id), ['5', 'A&B']);
    expect(rule.speakers.last.group, '普通话');
    expect(rule.speakers.last.tags, ['女声']);
    expect(rule.activeSpeaker?.name, '甲');
    expect(rule.activeEmotion, isNull);
    final selected = rule.copyWith(
      selectedToneId: 'A&B',
      selectedEmotionTag: 'happy',
    );
    late http.Request sent;
    final synth = LegadoHttpTtsSynthesizer(
      clientFactory: () => MockClient((request) async {
        sent = request;
        return http.Response.bytes(
          _sample(),
          200,
          headers: {'content-type': 'audio/wav'},
        );
      }),
    );
    await synth.synthesize(rule: selected, text: '海风 & 灯塔', rate: 1);
    expect(sent.url.queryParameters, {'t': '海风 & 灯塔', 'id': 'A&B'});
    expect(sent.headers['X-Emotion'], 'happy');
    expect(utf8.decode(sent.bodyBytes), '乙/高兴:海风 & 灯塔');
    expect(selected.copyWith(selectedEmotionTag: null).activeEmotion, isNull);
  });

  test('模板拒绝可执行表达式、动态主机与非法音色标识', () {
    for (final url in [
      'https://{{currentToneID}}/tts',
      'https://8.8.4.4/?x={{currentToneID.trim()}}',
    ]) {
      expect(
        () => LegadoHttpTtsRule.fromJson({..._rule(1), 'url': url}),
        throwsFormatException,
      );
    }
    expect(
      () => LegadoHttpTtsRule.fromJson({..._rule(1), 'speakersJson': '[{}]'}),
      throwsFormatException,
    );
    expect(
      () => LegadoHttpTtsRule.fromJson({
        ..._rule(1),
        'selectedToneId': 'unknown',
      }),
      throwsFormatException,
    );
  });

  test('URL 批量导入和刷新只修改同来源，保留音色、情绪和显式选择，重启后可继续刷新', () async {
    var payload = jsonEncode([
      {..._rule(1), 'allowLocalTarget': true},
      _rule(2),
    ]);
    final synth = LegadoHttpTtsSynthesizer(
      clientFactory: () => MockClient((request) async {
        expect(request.url.toString(), _source);
        expect(request.followRedirects, isFalse);
        return http.Response.bytes(utf8.encode(payload), 200);
      }),
    );
    await store.importRules([LegadoHttpTtsRule.fromJson(_rule(88))]);
    await store.importRules(await synth.fetchRules(_source));
    expect(store.selectedId, isNull);
    final first = store.rules.firstWhere((rule) => rule.id == '1');
    expect(first.allowLocalTarget, isFalse);
    expect(first.importUrl, _source);
    await store.saveRule(
      first.copyWith(selectedToneId: 'A&B', selectedEmotionTag: 'neutral'),
    );
    await store.select('1');
    await prefs.setListenEngine(ListenEngine.http);
    store.resetForTest();
    await store.load();
    expect(store.selectedRule!.importUrl, _source);
    payload = jsonEncode([
      {..._rule(1), 'name': '更新后'},
      _rule(3),
    ]);
    final change = store.planImport(
      await synth.fetchRules(_source),
      refreshUrl: _source,
    );
    expect(change.added, 1);
    expect(change.removed, 1);
    expect(change.updated, 1);
    expect(change.clearsSelection, isFalse);
    expect(store.rules.map((rule) => rule.id), ['88', '1', '2']);
    await store.applyImport(change);
    store.resetForTest();
    await store.load();
    expect(store.rules.map((rule) => rule.id), ['88', '1', '3']);
    expect(store.selectedRule?.name, '更新后');
    expect(store.selectedRule?.activeSpeaker?.name, '乙');
    expect(store.selectedRule?.activeEmotion?.name, '平静');
    expect(prefs.listenEngine.value, ListenEngine.http);
  });

  test('来源冲突、服务变化和删除当前音色不能静默改投，过时预览不能覆盖新改动', () async {
    final first = LegadoHttpTtsRule.fromJson(
      _rule(1),
    ).copyWith(importUrl: _source, selectedToneId: 'A&B');
    await store.saveRule(first);
    await prefs.setListenEngine(ListenEngine.http);
    expect(
      () => store.planImport([
        first.copyWith(importUrl: 'https://other.test/sub'),
      ]),
      throwsFormatException,
    );
    final stale = store.planImport([
      first.copyWith(name: '更新'),
    ], refreshUrl: _source);
    final lost = store.planImport([
      LegadoHttpTtsRule.fromJson({
        ..._rule(1),
        'speakersJson': '[]',
        'importUrl': _source,
      }),
    ], refreshUrl: _source);
    expect(lost.clearsSelection, isTrue);
    final change = store.planImport([
      first.copyWith(urlRule: 'https://example.com/other'),
    ], refreshUrl: _source);
    expect(change.clearsSelection, isTrue);
    await store.applyImport(change);
    await expectLater(store.applyImport(stale), throwsStateError);
    expect(store.selectedRule, isNull);
    expect(prefs.listenEngine.value, ListenEngine.system);
  });

  test('刷新前校验地址并限制响应，来源错误与取消不改变原配置', () async {
    final original = LegadoHttpTtsRule.fromJson(
      _rule(1),
    ).copyWith(importUrl: _source);
    await store.saveRule(original);
    final responses = [
      http.Response(
        'redirect',
        302,
        headers: {'location': 'https://other.test'},
      ),
      http.Response('x' * (256 * 1024 + 1), 200),
      http.Response('invalid', 200),
      http.Response('[]', 200),
      http.Response('failed', 500),
    ];
    final synth = LegadoHttpTtsSynthesizer(
      clientFactory: () => MockClient((_) async => responses.removeAt(0)),
    );
    for (final url in [
      'file:///tmp/test',
      'https://user@8.8.8.8/path',
      'http://127.0.0.1/test',
      'http://169.254.169.254/',
    ]) {
      await expectLater(
        synth.fetchRules(url),
        throwsA(anyOf(isA<LegadoHttpTtsException>(), isA<FormatException>())),
      );
    }
    expect(responses, hasLength(5));
    for (var i = 0; i < 5; ++i) {
      await expectLater(
        synth.fetchRules(_source),
        throwsA(anyOf(isA<LegadoHttpTtsException>(), isA<FormatException>())),
      );
    }
    await expectLater(
      synth.fetchRules(_source, cancellation: BackendRequest()..cancel()),
      throwsA(isA<BackendRequestAborted>()),
    );
    expect(responses, isEmpty);
    expect(store.selectedRule, same(original));
  });

  test('播放中刷新移除默认服务，释放解码器且下一段不发往剩余服务', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in [
      'fqapp/system_tts',
      'fqapp/native_player',
      'plugins.flutter.io/path_provider',
    ]) {
      final channel = MethodChannel(name);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async =>
            name.endsWith('path_provider') ? Directory.systemTemp.path : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final entries = [
      for (final id in [1, 2])
        LegadoHttpTtsRule.fromJson(_rule(id)).copyWith(importUrl: _source),
    ];
    await store.importRules(entries);
    await store.select('1');
    await prefs.setListenEngine(ListenEngine.http);
    final player = ControlledNativePlayer();
    final requests = <Uri>[];
    final synth = LegadoHttpTtsSynthesizer(
      clientFactory: () => MockClient((request) async {
        requests.add(request.url);
        return http.Response.bytes(
          _sample(),
          200,
          headers: {'content-type': 'audio/wav'},
        );
      }),
    );
    final playback = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'http-refresh',
        title: '听书',
        startIndex: 0,
        chapters: [Chapter(itemId: '1', title: '第一章', volumeName: '')],
        initialContent: ChapterContent.fromCacheText('第一段。第二段。'),
        historyStore: MemoryReaderStore(),
      ),
      beforePlay: () async {},
      onStop: () {},
      httpRule: store.selectedRule,
      httpSynthesizer: synth,
      httpPlayerFactory: () => player,
    );
    addTearDown(playback.close);
    final playing = player.playingStream.firstWhere((value) => value);
    playback.start();
    await playing.timeout(const Duration(seconds: 5));
    expect(player.isPlaying, isTrue);
    final update = store.planImport([entries.last], refreshUrl: _source);
    expect(update.clearsSelection, isTrue);
    await store.applyImport(update);
    expect(playback.closed, isTrue);
    await playback.close();
    expect(player.disposed, isTrue);
    expect(store.rules.single.id, '2');
    expect(store.selectedRule, isNull);
    expect(requests, hasLength(1));
    expect(requests.single.queryParameters['t'], isNot('test text'));
  });

  for (final finish in ['complete', 'cancel', 'error']) {
    test('草稿 WAV 试听使用独立本地文件且结束后清理，默认设置不变 $finish', () async {
      final original = LegadoHttpTtsRule.fromJson(_rule(1));
      await store.saveRule(original);
      final temp = await Directory.systemTemp.createTemp('fq-tts-preview-test');
      addTearDown(() => temp.delete(recursive: true));
      final player = ControlledNativePlayer();
      final preview = LegadoHttpTtsPreview(
        playerFactory: () => player,
        temporaryDirectory: () async => temp,
      );
      final sound = LegadoHttpTtsAudio(
        bytes: _sample(),
        contentType: 'audio/wav',
      );
      final request = BackendRequest();
      final started = Completer<void>();
      final playing = preview.play(
        sound,
        cancellation: request,
        onPlaying: started.complete,
      );
      await started.future.timeout(const Duration(seconds: 3));
      expect(player.isPlaying, isTrue);
      final path = Uri.parse(player.calls.first.substring('create:'.length));
      expect(path.scheme, 'file');
      expect(await File.fromUri(path).readAsBytes(), sound.bytes);
      switch (finish) {
        case 'complete':
          player.emitCompleted();
          await playing;
        case 'cancel':
          request.cancel();
          await expectLater(playing, throwsA(isA<BackendRequestAborted>()));
        case 'error':
          player.errors.add(StateError('bad audio'));
          await expectLater(playing, throwsA(isA<LegadoHttpTtsException>()));
      }
      expect(player.disposed, isTrue);
      expect(await temp.list().isEmpty, isTrue);
      expect(store.selectedRule, same(original));
      expect(prefs.listenEngine.value, ListenEngine.smart);
    });
  }
}

class _FailRules extends InMemorySharedPreferencesStore {
  _FailRules() : super.withData({});
  bool fail = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (fail && key.endsWith('legado_http_tts_rules_v1')) return false;
    return super.setValue(valueType, key, value);
  }
}

Uint8List _sample() {
  // A 100 ms 440 Hz tone in mono PCM WAV.
  const frames = 800;
  final data = ByteData(44 + frames * 2);
  final bytes = data.buffer.asUint8List();
  bytes.setAll(0, ascii.encode('RIFF'));
  data.setUint32(4, bytes.length - 8, Endian.little);
  bytes.setAll(8, ascii.encode('WAVEfmt '));
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, 8000, Endian.little);
  data.setUint32(28, 16000, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  bytes.setAll(36, ascii.encode('data'));
  data.setUint32(40, frames * 2, Endian.little);
  for (var i = 0; i < frames; i++) {
    data.setInt16(
      44 + 2 * i,
      (math.sin(2 * math.pi * 440 * i / 8000) * 4096).round(),
      Endian.little,
    );
  }
  return bytes;
}
