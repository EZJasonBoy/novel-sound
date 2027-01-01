import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_read_aloud_art.dart';
import 'package:fqapp/pages/audio_read_aloud_background.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:material_color_utilities/hct/hct.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final book = SystemTtsBook(
    bookId: 'background-test',
    title: '山风与纸页',
    chapters: [Chapter(itemId: 'one', title: '第一章', volumeName: '')],
    startIndex: 0,
    initialContent: ChapterContent(blocks: const [ChapterParagraph('风吹过窗边。')]),
  );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final brightness in Brightness.values) {
    testWidgets(
      '${brightness.name} liquid drawer matches NG tones and readable controls',
      (tester) async {
        final seed = ValueNotifier(const Color(0xff245ad1));
        addTearDown(seed.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: ReadAloudCoverTheme(
              color: seed,
              child: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      builder: (_) => const ReadAloudGlassSurface(
                        eink: false,
                        liquid: true,
                        child: SizedBox(
                          height: 180,
                          child: Center(child: Text('液态抽屉')),
                        ),
                      ),
                    ),
                    child: const Text('打开液态抽屉'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开液态抽屉'));
        await tester.pumpAndSettle();
        double contrast(Color first, Color second) {
          final a = first.computeLuminance(), b = second.computeLuminance();
          return a >= b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
        }

        Color? previous;
        final dark = brightness == Brightness.dark;
        for (final color in [
          const Color(0xff245ad1),
          const Color(0xff16832f),
          const Color(0xffcf3626),
          Colors.white,
          Colors.black,
        ]) {
          seed.value = color;
          await tester.pump();
          final theme = Theme.of(tester.element(find.text('液态抽屉')));
          final scheme = theme.colorScheme;
          final hue = Hct.fromInt(color.toARGB32()).hue;
          Color tone(double chroma, double lightness) =>
              Color(Hct.from(hue, chroma, lightness).toInt());
          expect(theme.brightness, brightness);
          expect(scheme.brightness, brightness);
          expect(scheme.surface, tone(dark ? 26 : 18, dark ? 25 : 94));
          expect(theme.cardColor, tone(dark ? 23 : 4, dark ? 16 : 99));
          expect(scheme.onSurface, tone(12, dark ? 98 : 13));
          expect(scheme.onSurfaceVariant, tone(17, dark ? 94 : 23));
          expect(scheme.primary, tone(36, dark ? 94 : 24));
          expect(scheme.primaryContainer, tone(28, dark ? 32 : 83));
          expect(
            contrast(scheme.onSurface, scheme.surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.onSurfaceVariant, scheme.surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.onSurface, theme.cardColor),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.onSurfaceVariant, theme.cardColor),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.primary, scheme.onPrimary),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.onPrimaryContainer, scheme.primaryContainer),
            greaterThanOrEqualTo(4.5),
          );
          if (previous != null && color != Colors.black) {
            expect(scheme.surface, isNot(previous));
          }
          expect(theme.extension<ThemeColors>()!.background, scheme.surface);
          expect(theme.extension<ThemeColors>()!.text, scheme.onSurface);
          previous = scheme.surface;
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '${brightness.name} e-ink keeps opaque black and white with liquid enabled',
      (tester) async {
        ThemeData? observed;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Builder(
              builder: (context) => Theme(
                data: readAloudDrawerTheme(context, eink: true, liquid: true),
                child: Builder(
                  builder: (context) {
                    observed = Theme.of(context);
                    return const Scaffold(body: Text('墨水屏抽屉'));
                  },
                ),
              ),
            ),
          ),
        );
        expect(observed!.brightness, Brightness.light);
        expect(observed!.colorScheme.surface, Colors.white);
        expect(observed!.cardColor, Colors.white);
        expect(observed!.colorScheme.onSurface, Colors.black);
        expect(observed!.colorScheme.onSurfaceVariant, Colors.black);
        expect(observed!.colorScheme.primary, Colors.black);
        expect(observed!.colorScheme.surfaceTint, Colors.transparent);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'cover-derived drawer colors stay live after modal theme capture',
    (tester) async {
      ValueNotifier<Color>? seed;
      await tester.pumpWidget(
        MaterialApp(
          home: ReadAloudCoverScope(
            child: Builder(
              builder: (context) {
                seed = ReadAloudCoverTheme.maybeOf(context)!.color;
                return Scaffold(
                  body: TextButton(
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      builder: (_) => const ReadAloudGlassSurface(
                        eink: false,
                        liquid: false,
                        child: SizedBox(
                          height: 180,
                          child: Center(child: Text('封面抽屉')),
                        ),
                      ),
                    ),
                    child: const Text('打开抽屉'),
                  ),
                );
              },
            ),
          ),
        ),
      );
      seed!.value = const Color(0xffc23529);
      await tester.tap(find.text('打开抽屉'));
      await tester.pumpAndSettle();
      Color? previous;
      double contrast(Color first, Color second) {
        final a = first.computeLuminance(), b = second.computeLuminance();
        return a >= b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
      }

      for (final color in [
        const Color(0xff245ad1),
        const Color(0xff16832f),
        Colors.white,
        Colors.black,
      ]) {
        seed!.value = color;
        await tester.pump();
        final context = tester.element(find.text('封面抽屉'));
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        expect(theme.brightness, Brightness.dark);
        expect(
          contrast(scheme.onSurface, scheme.surface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrast(scheme.onSurfaceVariant, theme.cardColor),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrast(scheme.primary, scheme.onPrimary),
          greaterThanOrEqualTo(4.5),
        );
        if (color != Colors.black) {
          expect(scheme.surface, isNot(previous));
        }
        previous = scheme.surface;
        final material = tester.widget<Material>(
          find
              .ancestor(of: find.text('封面抽屉'), matching: find.byType(Material))
              .first,
        );
        expect(material.color, scheme.surface);
        expect(theme.extension<ThemeColors>()!.background, scheme.surface);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'main backdrop publishes theme cover changes while previews stay isolated',
    (tester) async {
      const red = Color(0xffcf3626), blue = Color(0xff245ad1);
      final files = await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'read-aloud-cover-render-',
        );
        Future<String> solid(String name, Color color) async {
          final bitmap = image.Image(width: 4, height: 4);
          for (var y = 0; y < 4; y++) {
            for (var x = 0; x < 4; x++) {
              bitmap.setPixelRgba(
                x,
                y,
                (color.r * 255).round(),
                (color.g * 255).round(),
                (color.b * 255).round(),
                255,
              );
            }
          }
          final file = File('${directory.path}/$name.png');
          await file.writeAsBytes(image.encodePng(bitmap));
          return file.path;
        }

        return (directory, await solid('red', red), await solid('blue', blue));
      });
      addTearDown(() => files!.$1.delete(recursive: true));
      final seed = ValueNotifier(ReadAloudCoverTheme.fallback);
      final artwork = ValueNotifier<String?>(files!.$2);
      final store = ReadAloudBackgroundStore();
      addTearDown(seed.dispose);
      addTearDown(artwork.dispose);
      addTearDown(store.dispose);
      await store.load();
      final preview = SystemTtsBook(
        bookId: 'preview',
        title: '预览',
        coverUrl: files.$3,
        chapters: book.chapters,
        startIndex: 0,
        initialContent: book.initialContent,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ReadAloudCoverTheme(
            color: seed,
            child: ValueListenableBuilder<String?>(
              valueListenable: artwork,
              builder: (context, path, _) => Theme(
                data: ThemeData.light().copyWith(
                  extensions: [
                    ThemePresentation(
                      covers: ThemeCoverSpec(defaultCoverPath: path),
                    ),
                  ],
                ),
                child: MediaQuery(
                  data: const MediaQueryData(disableAnimations: true),
                  child: Scaffold(
                    body: Stack(
                      fit: StackFit.expand,
                      children: [
                        ReadAloudBackdrop(
                          book: book,
                          eink: false,
                          oled: false,
                          store: store,
                        ),
                        Positioned(
                          width: 50,
                          height: 60,
                          child: ReadAloudBackdrop(
                            book: preview,
                            eink: false,
                            oled: false,
                            store: store,
                            publishCoverColor: false,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> settleArtwork() async {
        for (var i = 0; i < 12; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
      }

      await settleArtwork();
      expect(seed.value, red);
      artwork.value = files.$3;
      await tester.pump();
      await settleArtwork();
      expect(seed.value, blue);
      artwork.value = null;
      await tester.pump();
      await settleArtwork();
      expect(seed.value, ReadAloudCoverTheme.fallback);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final style in ReadAloudFireStyle.values) {
    testWidgets(
      'renders ${style.name} without animation when motion is disabled',
      (tester) async {
        final store = ReadAloudBackgroundStore();
        addTearDown(store.dispose);
        await store.update(
          store.value.copyWith(
            kind: ReadAloudBackgroundKind.motion,
            fireStyle: style,
          ),
        );
        const boundary = ValueKey('background-render');
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: Scaffold(
                body: RepaintBoundary(
                  key: boundary,
                  child: ReadAloudBackdrop(
                    book: book,
                    eink: false,
                    oled: true,
                    store: store,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('read-aloud-background-still')),
          findsOneWidget,
        );
        final painted = await tester.runAsync(() async {
          final render = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(boundary),
          );
          final image = await render.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          return bytes?.lengthInBytes ?? 0;
        });
        expect(painted, greaterThan(100));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'e-ink has no animated layer and settings fit narrow large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: ReadAloudMotionEffect.fluid,
          fluidStyle: ReadAloudFluidStyle.water,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Theme(
              data: readAloudDrawerTheme(context, eink: true),
              child: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2.1)),
                child: Scaffold(
                  body: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: ReadAloudBackgroundPanel(
                        book: book,
                        eink: true,
                        oled: false,
                        store: store,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('read-aloud-background-animated')),
        findsNothing,
      );
      expect(find.text('烟雾'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'scene selectors and previews fit narrow large text and persist each choice',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.update(
        store.value.copyWith(kind: ReadAloudBackgroundKind.motion),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Theme(
              data: readAloudDrawerTheme(context, eink: false, liquid: true),
              child: MediaQuery(
                data: const MediaQueryData(
                  disableAnimations: true,
                  textScaler: TextScaler.linear(2.1),
                ),
                child: Scaffold(
                  body: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: ReadAloudBackgroundPanel(
                        book: book,
                        eink: false,
                        oled: false,
                        store: store,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final effect in ReadAloudMotionEffect.values.where(
        (e) => e.isScene,
      )) {
        final choice = find.byKey(ValueKey('read-aloud-effect-${effect.name}'));
        await tester.ensureVisible(choice);
        await tester.tap(choice);
        await tester.pumpAndSettle();
        expect(store.value.effect, effect);
        final fresh = ReadAloudBackgroundStore();
        await fresh.load();
        expect(fresh.value.effect, effect);
        expect(fresh.value.intensity, 100);
        fresh.dispose();
        expect(
          find.byKey(const ValueKey('read-aloud-background-animated')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('read-aloud-background-still')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
