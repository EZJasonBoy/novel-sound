import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/read_aloud_casting.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/secure_key_storage_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReaderAiFeaturesStore features;
  late AiSettingsStore settings;
  const route = ReaderAiFeatureRoute(providerId: 'text', modelId: 'reader');
  final chapter = StoryboardSource('她心想：我该怎么办？', []).forGeneration;
  final requests = <List>[];
  late Future<String> Function(int) respond;
  late ReaderAiRequestCancellation token;
  const valid =
      '{"parts":[[2,"thought","林雨",null]],"scenes":[{"title":"重逢","start":1,"end":2}]}';
  const invalid = '{"parts":[[3,"thought","禁止回送",null]],"scenes":[]}';

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('storyboard-route-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    mockSecureKeyStorage();
    SharedPreferences.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => root.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/ai_request'),
      (call) async => call.method == 'acquire' ? 'test-lease' : null,
    );
    final client = MockClient((request) async {
      expect(
        request.url.toString(),
        'https://text.invalid/v1/chat/completions',
      );
      final body = jsonDecode(utf8.decode(request.bodyBytes)) as Map;
      requests.add(body['messages'] as List);
      final content = await respond(requests.length);
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'choices': [
              {
                'message': {'role': 'assistant', 'content': content},
                'finish_reason': 'stop',
              },
            ],
            'usage': {
              'prompt_tokens': 12,
              'completion_tokens': 5,
              'total_tokens': 17,
            },
          }),
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    features = http.runWithClient(
      () => ReaderAiFeaturesStore.instance,
      () => client,
    );
    settings = AiSettingsStore.instance;
    await features.load();
    await settings.upsertProvider(
      AiProviderProfile(
        id: 'text',
        label: 'text',
        baseUrl: 'https://text.invalid/v1',
        credentialRef: 'text-key',
        outputMode: AiOutputMode.jsonObject,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    await AiCredentialStore.instance.write('text-key', 'mock-text');
  });
  setUp(() async {
    requests.clear();
    token = ReaderAiRequestCancellation();
    await features.saveRoute(ReaderAiFeature.characters, route);
    await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
    respond = (i) async => i == 1 ? invalid : valid;
  });

  Future<StoryboardResult> generate({
    bool repair = true,
    bool Function()? canSend,
    Set<String>? fields,
  }) {
    return features.generateStoryboardResult(
      bookId: 'book',
      chapterId: 'chapter',
      chapter: chapter,
      hints: const {'小雨': '林雨'},
      canSend: canSend ?? () => true,
      cancellation: token,
      previousTail: '丢弃\n一\n二\n三\n四\n五\n六\n前章末句',
      allowStructuralRepair: repair,
      performanceFields: fields,
    );
  }

  test(
    'routing omits unavailable directions in the prompt and response',
    () async {
      respond = (_) async => jsonEncode({
        ...jsonDecode(valid) as Map,
        'performances': [
          {
            'unit': 2,
            'emotion': '紧张',
            'emotionIntensity': 0.6,
            'performanceInstruction': '低声',
          },
        ],
      });
      final basic = await generate(fields: const {});
      expect(requests.first.first['content'], isNot(contains('performances')));
      expect(basic.performances, isEmpty);
      final emotional = await generate(fields: const {'emotion'});
      final prompt = requests.last.first['content'] as String;
      expect(prompt, contains('情绪仅happy/sad/angry/fear/surprise/disgust'));
      expect(prompt, isNot(contains('emotionIntensity')));
      expect(prompt, isNot(contains('performanceInstruction')));
      expect(emotional.performances[1]?.emotion, '紧张');
      expect(emotional.performances[1]?.intensity, isNull);
      expect(emotional.performances[1]?.instruction, isEmpty);
    },
  );

  test(
    'new requests use compact partitions while accepting the legacy JSON replies',
    () async {
      respond = (_) async =>
          'R [["R1","林雨"]]\nA\n${[for (var i = 0; i < chapter.compactCandidateIndices.length; i++) 'D${i + 1}|H:R1'].join('\n')}';
      final result = await generate(fields: const {});
      expect(result.parts.values.single.kind, SpeechKind.thought);
      expect(result.parts.values.single.speaker, '林雨');
      final prompt = requests.single.first['content'] as String;
      expect(prompt, contains('R [["R1"'));
      expect(prompt, contains('M/F表示未具名男/女声'));
      final data = jsonDecode(requests.single.last['content'] as String) as Map;
      expect(data['紧凑分镜正文'], contains('⟦D1⟧'));
      expect(data['紧凑分镜正文'], contains('⟦/D1⟧'));
      requests.clear();
      respond = (_) async => valid;
      final legacy = await generate(fields: const {});
      expect(legacy.parts[1]?.kind, SpeechKind.thought);
    },
  );

  test(
    'repair preserves context, never numbers previous lines, and accounts for both requests',
    () async {
      await AiStore.instance.init();
      final before = (await AiStore.instance.requests()).length;
      final result = await generate();
      expect(result.parts[1]?.kind, SpeechKind.thought);
      expect(requests, hasLength(2));
      expect(requests.last.last, requests.first.last);
      final data = jsonDecode(requests.last.last['content'] as String) as Map;
      expect(data['前章末尾（仅供衔接）'], '一\n二\n三\n四\n五\n六\n前章末句');
      expect(data.containsKey('本章资料'), isFalse);
      expect(data['紧凑分镜正文'], contains('她心想：⟦D1⟧我该怎么办？⟦/D1⟧'));
      expect(
        '我该怎么办？'.allMatches(requests.last.last['content'] as String),
        hasLength(1),
      );
      expect(requests.last.toString(), contains('未通过结构校验'));
      expect(requests.last.toString(), isNot(contains('禁止回送')));
      final records = await AiStore.instance.requests();
      expect(records.length, before + 2);
      expect(records.where((e) => e.errorCode != null), hasLength(1));
      expect(records.every((e) => e.usage.totalTokens == 17), isTrue);
    },
  );

  test(
    'a second invalid reply ends repair and an unapproved retry is never sent',
    () async {
      respond = (_) async => '{"parts":[]}';
      await expectLater(generate(), throwsFormatException);
      expect(requests, hasLength(2));
      requests.clear();
      await expectLater(generate(repair: false), throwsFormatException);
      expect(requests, hasLength(1));
    },
  );

  test(
    'a route change during foreground acquisition prevents any send',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('fqapp/ai_request');
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'acquire') return null;
        await features.saveRoute(
          ReaderAiFeature.characters,
          route.copyWith(modelId: 'new-model'),
        );
        return 'changed';
      });
      try {
        await expectLater(
          generate(),
          throwsA(
            isA<AiNetworkException>().having(
              (e) => e.code,
              'code',
              'PROVIDER_CHANGED',
            ),
          ),
        );
        expect(requests, isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'acquire' ? 'test-lease' : null,
        );
      }
    },
  );

  for (final gate in ['cancel', 'route', 'chapter', 'consent']) {
    test('no follow-up after $gate changes', () async {
      respond = (_) async {
        if (gate == 'cancel') token.cancel();
        if (gate == 'route') {
          await features.saveRoute(
            ReaderAiFeature.characters,
            route.copyWith(modelId: 'another-model'),
          );
        }
        if (gate == 'consent') {
          await settings.saveDevice(
            const AiDeviceSettings(cloudConsent: false),
          );
        }
        return invalid;
      };
      await expectLater(
        generate(canSend: () => gate != 'chapter' || requests.isEmpty),
        throwsA(isA<AiNetworkException>()),
      );
      expect(requests, hasLength(1));
    });
  }

  test(
    'AI casting uses a numbered snapshot and obeys cancellation and consent',
    () async {
      final snapshot = ReadAloudCastingRequest.build(
        targets: const [
          ReadAloudCastTarget(
            key: (name: '林雨', stage: null),
            gender: 'f',
            samples: ['你好。'],
          ),
        ],
        voices: {'female': 'female 中文', 'male': 'male 中文'},
      );
      respond = (_) async => '{"a":[[1,1,0.9]]}';
      final destination = features.portraitDestination(
        ReaderAiFeature.characters,
      )!;
      final choices = await features.assignCastVoices(
        bookId: 'book',
        chapterId: 'chapter',
        request: snapshot,
        confirmedDestination: destination,
        canSend: () => true,
        cancellation: token,
      );
      expect(choices.values.single.voice, 'female');
      expect(
        jsonDecode(requests.single.last['content'] as String)['r'][0]['name'],
        '林雨',
      );
      requests.clear();
      token.cancel();
      await expectLater(
        features.assignCastVoices(
          bookId: 'book',
          chapterId: 'chapter',
          request: snapshot,
          confirmedDestination: destination,
          canSend: () => true,
          cancellation: token,
        ),
        throwsA(isA<AiNetworkException>()),
      );
      expect(requests, isEmpty);
      token = ReaderAiRequestCancellation();
      await settings.saveDevice(const AiDeviceSettings(cloudConsent: false));
      await expectLater(
        features.assignCastVoices(
          bookId: 'book',
          chapterId: 'chapter',
          request: snapshot,
          confirmedDestination: destination,
          canSend: () => true,
          cancellation: token,
        ),
        throwsA(isA<AiNetworkException>()),
      );
      expect(requests, isEmpty);
    },
  );
  test(
    'speaker identification accepts NG length names and rejects controls',
    () {
      const name = 'Alexandria Montgomery-Wellington';
      expect(
        ReaderAiFeaturesStore.parseSpeakers(
          jsonEncode({
            'speakers': {'1': name, '2': 'a' * 129, '3': 'invalid\tname'},
          }),
          {1, 2, 3},
        ),
        {1: name},
      );
    },
  );
}
