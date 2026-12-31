import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/audio_read_aloud_background.dart';
import 'package:fqapp/pages/audio_read_aloud_music.dart';
import 'package:fqapp/services/narration_mix.dart';
import 'package:fqapp/services/read_aloud_music.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Playback extends ChangeNotifier implements SystemTtsPlayback {
  _Playback([this._mix = const NarrationMix()]);
  NarrationMix _mix;
  final changes = <NarrationMix>[];
  @override
  NarrationMix get mix => _mix;
  @override
  bool get closed => false;
  @override
  bool get supportsMix => true;
  @override
  String? get mixError => null;
  @override
  String get musicOwner => 'music-test-owner';
  @override
  bool get wantPlay => speechIntent;
  bool speechIntent = false;
  void speech(bool active) {
    speechIntent = active;
    notifyListeners();
  }

  @override
  Future<void> setMix(NarrationMix value) async {
    changes.add(value);
    _mix = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'independent controls keep pause on track changes and stop previews when hidden',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const first = LocalNarrationTrack(
        id: 'one',
        title: '第一曲',
        path: '/private/one.mp3',
      );
      const second = LocalNarrationTrack(
        id: 'two',
        title: '第二曲',
        path: '/private/two.mp3',
      );
      SharedPreferences.setMockInitialValues({
        ReadAloudMusicLibrary.preferenceKey: jsonEncode({
          'version': 1,
          'tracks': [first.toJson(), second.toJson()],
        }),
      });
      final library = ReadAloudMusicLibrary();
      await library.load();
      final playback = _Playback(
        const NarrationMix(localQueue: [first, second], localEnabled: true),
      );
      addTearDown(library.dispose);
      addTearDown(playback.dispose);
      final calls = <MethodCall>[];
      String? track;
      var revision = 0, position = 2000;
      var playing = false, paused = false;
      Map<String, Object> preview = {};
      const channel = MethodChannel('fqapp/system_tts');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        final args = (call.arguments as Map?) ?? const {};
        switch (call.method) {
          case 'prepareNarrationMusic':
            if (track != args['trackId']) {
              track = args['trackId'] as String;
              revision++;
              position = 2000;
            }
          case 'playNarrationMusic':
            playing = true;
            paused = false;
          case 'pauseNarrationMusic':
            playing = false;
            paused = true;
          case 'previewNarrationMusic':
            preview = {
              'trackId': args['trackId'] as String,
              'playing': true,
              'duration': 9000,
              'position': 500,
            };
          case 'stopNarrationMusicPreview':
            preview = {};
          case 'narrationMusicVisible':
            if (args['visible'] == false) {
              playing = false;
              preview = {};
            }
          case 'seekNarrationMusic':
            if (args['trackId'] == track && args['revision'] == revision) {
              position = args['position'] as int;
            }
          case 'narrationMusicState':
            return {
              'owner': playback.musicOwner,
              'trackId': track,
              'revision': revision,
              'duration': 60000,
              'position': position,
              'seekable': track != null,
              'playing': playing,
              'manualPaused': paused,
              'preview': preview,
            };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReadAloudGlassSurface(
              eink: false,
              liquid: false,
              child: ReadAloudMusicPanel(tts: playback, library: library),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.method == 'playNarrationMusic'), isEmpty);
      final footerButton = find.byKey(
        const ValueKey('read-aloud-music-play-pause'),
      );
      await tester.tap(footerButton);
      await tester.pumpAndSettle();
      expect(playing, isTrue);
      expect(playback.wantPlay, isFalse);
      await tester.tap(footerButton);
      await tester.pumpAndSettle();
      expect(paused, isTrue);
      expect(find.text('已单独暂停'), findsOneWidget);
      final reads = calls
          .where((c) => c.method == 'narrationMusicState')
          .length;
      await tester.pump(const Duration(seconds: 1));
      expect(
        calls.where((c) => c.method == 'narrationMusicState').length,
        reads,
      );
      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('read-aloud-music-progress')),
      );
      slider.onChangeStart!(2000);
      final originalRevision = revision;
      await tester.tap(find.byKey(const ValueKey('read-aloud-music-next')));
      await tester.pumpAndSettle();
      expect(track, 'two');
      expect(paused, isTrue);
      expect(playing, isFalse);
      slider.onChangeEnd!(45000);
      await tester.pumpAndSettle();
      final seek = calls.lastWhere((c) => c.method == 'seekNarrationMusic');
      expect((seek.arguments as Map)['trackId'], 'one');
      expect((seek.arguments as Map)['revision'], originalRevision);
      expect(position, 2000);
      playback.speech(true);
      await tester.pumpAndSettle();
      expect(paused, isTrue);
      expect(
        calls.where((c) => c.method == 'playNarrationMusic'),
        hasLength(1),
      );
      final beforePreview = playback.changes.length;
      final audition = find.byKey(
        const ValueKey('read-aloud-music-preview-one'),
      );
      await tester.ensureVisible(audition);
      await tester.tap(audition);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('read-aloud-music-preview-bar')),
        findsOneWidget,
      );
      expect(playback.changes.length, beforePreview);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      expect(
        (calls.lastWhere((c) => c.method == 'narrationMusicVisible').arguments
            as Map)['visible'],
        isFalse,
      );
      expect(preview, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        calls.where((c) => c.method == 'playNarrationMusic'),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final eink in [false, true]) {
    testWidgets(
      'music panel fits 320px large text and ${eink ? 'e-ink' : 'dark'} surface',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(320, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({
          ReadAloudMusicLibrary.preferenceKey: jsonEncode({
            'version': 1,
            'tracks': [
              const LocalNarrationTrack(
                id: 'one',
                title: '我导入的本地音频',
                path: '/private/one.mp3',
              ).toJson(),
            ],
          }),
        });
        const channel = MethodChannel('fqapp/system_tts');
        final methods = <String>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          methods.add(call.method);
          return call.method == 'narrationMusicState'
              ? <Object?, Object?>{}
              : null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final library = ReadAloudMusicLibrary();
        await library.load();
        final playback = _Playback();
        addTearDown(library.dispose);
        addTearDown(playback.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(),
            home: MediaQuery(
              data: const MediaQueryData(
                textScaler: TextScaler.linear(2.1),
                disableAnimations: true,
              ),
              child: Scaffold(
                body: ReadAloudGlassSurface(
                  eink: eink,
                  liquid: false,
                  child: ReadAloudMusicPanel(tts: playback, library: library),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('背景音乐与音效'), findsOneWidget);
        final title = tester.element(find.text('背景音乐与音效'));
        expect(
          Theme.of(title).brightness,
          eink ? Brightness.light : Brightness.dark,
        );
        expect(playback.changes, isEmpty);
        expect(methods, isNot(contains('playNarrationMusic')));
        expect(methods, isNot(contains('previewNarrationMusic')));
        await tester.ensureVisible(find.text('选为配乐'));
        await tester.tap(find.text('选为配乐'));
        await tester.pumpAndSettle();
        expect(playback.mix.localTrack?.id, 'one');
        expect(playback.mix.localEnabled, isTrue);
        expect(
          find.byKey(const ValueKey('read-aloud-music-footer')),
          findsOneWidget,
        );
        expect(
          tester
              .getRect(find.byKey(const ValueKey('read-aloud-music-footer')))
              .bottom,
          lessThanOrEqualTo(700),
        );
        final overflowingRows = <String>[];
        for (final row in tester.allRenderObjects.whereType<RenderFlex>()) {
          if (row.direction != Axis.horizontal || !row.hasSize) continue;
          var occupied = 0.0;
          var child = row.firstChild;
          while (child != null) {
            if (child.hasSize) occupied += child.size.width;
            child = row.childAfter(child);
          }
          if (occupied > row.size.width + .1) {
            overflowingRows.add(
              '${row.debugCreator}\nchildren $occupied, available ${row.size.width}',
            );
          }
        }
        expect(overflowingRows, isEmpty);
        final error = tester.takeException();
        expect(
          error,
          isNull,
          reason: error is FlutterError
              ? error.diagnostics.map((node) => node.toStringDeep()).join('\n')
              : '$error',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
