import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/audio_read_aloud_art.dart';
import 'package:fqapp/pages/read_aloud_scene_surface.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:fqapp/widgets/wenku/src/performance_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _renderKey = ValueKey('scene-render');
const _animatedKey = ValueKey('read-aloud-background-animated');
const _stillKey = ValueKey('read-aloud-background-still');

ReadAloudScenePainter _painter(WidgetTester tester, {bool animated = true}) =>
    tester
            .widget<CustomPaint>(
              find.byKey(animated ? _animatedKey : _stillKey),
            )
            .painter!
        as ReadAloudScenePainter;

Future<List<int>> _pixels(WidgetTester tester, {String? artifact}) async {
  final result = await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_renderKey),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (artifact != null) {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'build/test_artifacts/read_aloud_scenes/$artifact.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(png!.buffer.asUint8List());
      }
      return pixels!.buffer.asUint8List().toList();
    } finally {
      image.dispose();
    }
  });
  return result!;
}

Widget _scene(ReadAloudBackgroundSettings settings, {bool animated = true}) =>
    MaterialApp(
      home: Scaffold(
        body: RepaintBoundary(
          key: _renderKey,
          child: ReadAloudSceneSurface(
            key: const ValueKey('scene'),
            settings: settings,
            color: const Color(0xff73976b),
            animated: animated,
          ),
        ),
      ),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'cat blinks are brief, offsettable and continuous at loop boundaries',
    () {
      expect(ReadAloudSceneMotion.catBlink(1.6), closeTo(.06, 1e-10));
      expect(ReadAloudSceneMotion.catBlink(6.8), closeTo(.06, 1e-10));
      expect(ReadAloudSceneMotion.catBlink(1.3), 1);
      expect(ReadAloudSceneMotion.catBlink(1.9), 1);
      expect(ReadAloudSceneMotion.catBlink(5), 1);
      expect(ReadAloudSceneMotion.catBlink(0), 1);
      expect(ReadAloudSceneMotion.catBlink(10), 1);
      for (var i = 0; i < 1000; i++) {
        final blink = ReadAloudSceneMotion.catBlink(i / 100);
        expect(blink, inInclusiveRange(.05, 1));
      }
    },
  );

  test('rain keeps all four NG layers and its twenty second cycle', () {
    expect(ReadAloudSceneMotion.rainCounts, [504, 384, 252, 132]);
    expect(ReadAloudSceneMotion.rainCounts.reduce((a, b) => a + b), 1272);
    for (var layer = 0; layer < 4; layer++) {
      for (var i = 0; i < ReadAloudSceneMotion.rainCounts[layer]; i++) {
        final point = ReadAloudSceneMotion.rain(i, layer, 3.25);
        expect(point.dx.isFinite && point.dy.isFinite, isTrue);
        expect(point.dx, inInclusiveRange(-40, 772));
        expect(point.dy, inInclusiveRange(-76, 1726));
        final next = ReadAloudSceneMotion.rain(i, layer, 23.25);
        expect(next.dx, closeTo(point.dx, 1e-9));
        expect(next.dy, closeTo(point.dy, 1e-9));
      }
    }
  });

  test('sakura particles preserve deterministic positions and depth', () {
    for (var i = 0; i < 360; i++) {
      final point = ReadAloudSceneMotion.petal(i, 17.25, 1);
      expect(point, ReadAloudSceneMotion.petal(i, 17.25, 1));
      expect(point.x.isFinite && point.y.isFinite, isTrue);
      expect(point.x, inInclusiveRange(-260, 1110));
      expect(point.y, inInclusiveRange(-190, 1976));
      expect(point.size, inInclusiveRange(7, 29));
      expect(point.flutter, inInclusiveRange(.5, .84));
      expect(point.alpha, inInclusiveRange(.38, .92));
      expect(point.rotation.isFinite, isTrue);
    }
    expect(
      ReadAloudSceneMotion.petal(5, 17.25, .2),
      isNot(ReadAloudSceneMotion.petal(5, 17.25, 1)),
    );
  });

  for (final effect in ReadAloudMotionEffect.values.where((e) => e.isScene)) {
    testWidgets('${effect.name} paints scenery and animates live particles', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = const ReadAloudBackgroundSettings().copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: effect,
        colorMode: ReadAloudColorMode.original,
      );
      await tester.pumpWidget(_scene(settings));
      final first = await _pixels(tester);
      await tester.pump(const Duration(seconds: 1));
      final second = await _pixels(tester, artifact: effect.name);
      expect(_painter(tester).seconds, closeTo(1, .001));
      expect(second, isNot(orderedEquals(first)));
      expect(second.length, 360 * 800 * 4);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${effect.name} pauses pixels and resumes the same timeline', (
      tester,
    ) async {
      final settings = const ReadAloudBackgroundSettings().copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: effect,
      );
      await tester.pumpWidget(_scene(settings));
      await tester.pump(const Duration(milliseconds: 1200));
      final before = _painter(tester).seconds;
      await tester.pumpWidget(_scene(settings, animated: false));
      final paused = await _pixels(tester);
      await tester.pump(const Duration(seconds: 30));
      expect(_painter(tester, animated: false).seconds, before);
      expect(await _pixels(tester), orderedEquals(paused));
      await tester.pumpWidget(_scene(settings));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_painter(tester).seconds, closeTo(before + .1, .001));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${effect.name} zero intensity retains static scenery', (
      tester,
    ) async {
      final settings = const ReadAloudBackgroundSettings().copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: effect,
        intensity: 0,
      );
      await tester.pumpWidget(_scene(settings));
      expect(find.byKey(_animatedKey), findsNothing);
      expect(find.byKey(_stillKey), findsOneWidget);
      final first = await _pixels(tester);
      await tester.pump(const Duration(seconds: 2));
      expect(_painter(tester, animated: false).seconds, 0);
      expect(await _pixels(tester), orderedEquals(first));
      expect(first.toSet().length, greaterThan(30));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'scene switches dispose the previous ticker and restore cleanly',
    (tester) async {
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.load();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReadAloudBackdrop(eink: false, oled: false, store: store),
          ),
        ),
      );
      for (final effect in [
        ReadAloudMotionEffect.cats,
        ReadAloudMotionEffect.sakura,
        ReadAloudMotionEffect.rainNight,
        ReadAloudMotionEffect.cats,
      ]) {
        await store.update(
          store.value.copyWith(
            kind: ReadAloudBackgroundKind.motion,
            effect: effect,
          ),
        );
        await tester.pump();
        expect(find.byType(ReadAloudSceneSurface), findsOneWidget);
        expect(
          find.byKey(ValueKey('read-aloud-scene-${effect.name}')),
          findsOneWidget,
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(_painter(tester).seconds, greaterThan(0));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a scene mounted while the app is inactive starts frozen', (
    tester,
  ) async {
    final store = ReadAloudBackgroundStore();
    addTearDown(store.dispose);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await store.update(
      store.value.copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: ReadAloudMotionEffect.cats,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReadAloudBackdrop(eink: false, oled: false, store: store),
        ),
      ),
    );
    expect(find.byKey(_animatedKey), findsNothing);
    expect(find.byKey(_stillKey), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(_painter(tester, animated: false).seconds, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_painter(tester).seconds, closeTo(.1, .001));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'paused lifecycle stops the scene clock without a rendered frame',
    (tester) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final settings = const ReadAloudBackgroundSettings().copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: ReadAloudMotionEffect.rainNight,
      );
      await tester.pumpWidget(_scene(settings));
      await tester.pump(const Duration(milliseconds: 450));
      final before = _painter(tester).seconds;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 30));
      expect(_painter(tester).seconds, before);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(_painter(tester).seconds, closeTo(before + .1, .001));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final effect in ReadAloudMotionEffect.values.where((e) => e.isScene)) {
    testWidgets('${effect.name} title scrim provides readable white text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: effect,
          colorMode: ReadAloudColorMode.original,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RepaintBoundary(
              key: _renderKey,
              child: ReadAloudBackdrop(
                eink: false,
                oled: false,
                store: store,
                animationAllowed: false,
              ),
            ),
          ),
        ),
      );
      final pixels = await _pixels(tester);
      for (var y = 280; y < 320; y += 8) {
        for (var x = 72; x < 288; x += 12) {
          final index = (y * 360 + x) * 4;
          final background = Color.fromARGB(
            255,
            pixels[index],
            pixels[index + 1],
            pixels[index + 2],
          );
          expect(
            1.05 / (background.computeLuminance() + .05),
            greaterThanOrEqualTo(4.5),
            reason: '$effect at ($x, $y)',
          );
        }
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final gate in [
    'playback',
    'reduceMotion',
    'accessibility',
    'highContrast',
    'performance',
    'tickerMode',
    'background',
    'eink',
  ]) {
    testWidgets('$gate freezes the player scene and preserves its preference', (
      tester,
    ) async {
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: ReadAloudMotionEffect.rainNight,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              disableAnimations: gate == 'reduceMotion',
              accessibleNavigation: gate == 'accessibility',
              highContrast: gate == 'highContrast',
            ),
            child: PerformanceScope(
              preferences: PerformancePreferences(
                enabled: gate == 'performance',
              ),
              child: TickerMode(
                enabled: gate != 'tickerMode',
                child: Scaffold(
                  body: ReadAloudBackdrop(
                    eink: gate == 'eink',
                    oled: false,
                    store: store,
                    animationAllowed: gate != 'playback',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      if (gate == 'background') {
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
      }
      expect(find.byKey(_animatedKey), findsNothing);
      if (gate == 'eink') {
        expect(find.byType(ReadAloudSceneSurface), findsNothing);
      } else {
        expect(find.byKey(_stillKey), findsOneWidget);
        final seconds = _painter(tester, animated: false).seconds;
        await tester.pump(const Duration(seconds: 5));
        expect(_painter(tester, animated: false).seconds, seconds);
      }
      expect(store.value.effect, ReadAloudMotionEffect.rainNight);
      expect(store.value.intensity, 100);
      expect(tester.takeException(), isNull);
      if (gate == 'background') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
