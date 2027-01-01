import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_character_album.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/read_aloud_character_art.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ReadAloudCharacterArtStore store;
  late ReadAloudCharacterArtDraft draft;
  final image = Uint8List.fromList(
    img.encodePng(img.Image(width: 40, height: 60)),
  );
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('character-album-ui-');
    store = ReadAloudCharacterArtStore(
      'album-ui',
      directory: () async => directory,
    );
    await store.load();
    draft = store.draft();
    draft.set('林雨', const ReadAloudCharacterArt(imagePrompt: '青色长衫，站立，山水背景'));
  });
  tearDown(() async {
    await draft.discard();
    draft.dispose();
    store.dispose();
    await directory.delete(recursive: true);
  });

  Future<void> open(
    WidgetTester tester,
    CharacterPortraitGenerator generate, {
    CharacterPortraitReferenceGenerator? referenceGenerate,
    CharacterPortraitLookExtractor? extract,
    String chapter = '',
    bool Function()? isCurrent,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: ReadAloudCharacterAlbum(
                draft: draft,
                name: '林雨',
                style: CharacterSilhouetteStyle.ancient,
                eink: false,
                isCurrent: isCurrent ?? () => true,
                onImport: () {},
                onCrop: (_) {},
                bookId: 'album-ui',
                chapterId: 'chapter',
                generator: generate,
                referenceGenerator: referenceGenerate,
                extractor: extract,
                chapterText: chapter,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // FileImage uses a real OS handle. Keep the fake zone alive until the
  // decoder releases it before the temporary draft is discarded on Windows.
  Future<void> closeAlbum(WidgetTester tester) async {
    final cache = PaintingBinding.instance.imageCache;
    // A failed FileImage never produces a first frame. Evict only that
    // explicitly missing file after verifying the error and zero requests.
    for (final portrait in draft['林雨'].portraits) {
      final file = File(portrait.path);
      if (!file.existsSync()) cache.evict(FileImage(file));
    }
    for (var i = 0; i < 300 && cache.pendingImageCount > 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(cache.pendingImageCount, 0);
    await tester.pumpWidget(const SizedBox());
    cache.clear();
    await tester.pump();
  }

  Future<void> waitForCandidate(WidgetTester tester) async {
    final candidate = find.byKey(
      const ValueKey('read-aloud-portrait-candidate-accept'),
    );
    for (
      var attempt = 0;
      attempt < 300 && candidate.evaluate().isEmpty;
      attempt++
    ) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    await tester.pump();
    expect(candidate, findsOneWidget);
    await tester.pumpAndSettle();
  }

  // Keep pumping the widget's fake clock while the real codec isolate and
  // filesystem finish. A future created in the fake zone cannot be awaited
  // inside runAsync without advancing that zone.
  Future<void> waitForPortrait(WidgetTester tester) async {
    for (
      var attempt = 0;
      attempt < 300 && draft['林雨'].portraits.isEmpty;
      attempt++
    ) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    await tester.pump();
    expect(draft['林雨'].portraits, isNotEmpty);
  }

  Future<void> adopt(WidgetTester tester) async {
    await waitForCandidate(tester);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-candidate-accept')),
    );
    await waitForPortrait(tester);
    await tester.pumpAndSettle();
  }

  Future<void> confirm(WidgetTester tester) async {
    await tester.ensureVisible(
      find.byKey(const ValueKey('read-aloud-portrait-generate')),
    );
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-generate')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-generate-confirm')),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'generation requires confirmation and keeps results in the draft',
    (tester) async {
      var calls = 0;
      final reply = Completer<Uint8List>();
      await open(tester, (prompt, confirmed, cancellation) {
        calls++;
        expect(prompt, '青色长衫，站立，山水背景');
        expect(confirmed, isFalse);
        return reply.future;
      });
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-portrait-generate')),
      );
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(find.textContaining('不会附带章节原文'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-portrait-generate-confirm')),
      );
      await tester.pumpAndSettle();
      expect(calls, 1);
      reply.complete(image);
      await waitForCandidate(tester);
      expect(draft['林雨'].portraits, isEmpty);
      expect(directory.listSync(), isEmpty);
      await adopt(tester);
      await tester.pumpAndSettle();
      expect(draft['林雨'].portraits.length, 1);
      expect(draft['林雨'].portraits.single.description, '青色长衫，站立，山水背景');
      expect(
        draft['林雨'].portraits.single.prompt,
        characterPortraitPrompt(
          name: '林雨',
          description: '青色长衫，站立，山水背景',
          styleId: '',
        ),
      );
      expect(store['林雨'].portraits, isEmpty);
      expect(find.text('当前封面'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await closeAlbum(tester);
    },
  );

  testWidgets('stopping generation discards a late provider response', (
    tester,
  ) async {
    final reply = Completer<Uint8List>();
    ReaderAiRequestCancellation? request;
    await open(tester, (_, _, cancellation) {
      request = cancellation;
      return reply.future;
    });
    await confirm(tester);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-generate-stop')),
    );
    expect(request?.isCancelled, isTrue);
    reply.complete(image);
    await tester.pumpAndSettle();
    expect(draft['林雨'].portraits, isEmpty);
    expect(directory.listSync(), isEmpty);
    await closeAlbum(tester);
  });

  testWidgets(
    'over-budget generation waits for a second explicit confirmation',
    (tester) async {
      final flags = <bool>[];
      final reply = Completer<Uint8List>();
      await open(tester, (_, confirmed, _) {
        flags.add(confirmed);
        if (!confirmed) {
          throw const AiNetworkException('BUDGET_CONFIRM', '本次图片生成将超出预算');
        }
        return reply.future;
      });
      await confirm(tester);
      expect(flags, [false]);
      expect(find.text('本次请求将超出预算'), findsOneWidget);
      await tester.tap(find.text('仍然请求'));
      await tester.pumpAndSettle();
      expect(flags, [false, true]);
      reply.complete(image);
      await adopt(tester);
      await tester.pumpAndSettle();
      expect(draft['林雨'].portraits.length, 1);
      await closeAlbum(tester);
    },
  );

  testWidgets('album title and prompt edits persist in the draft', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await draft.addPortrait('林雨', image, title: '旧标题', prompt: '旧提示词');
    });
    final id = draft['林雨'].portraits.single.id;
    await open(tester, (_, _, _) async => image);
    await tester.tap(find.byKey(ValueKey('read-aloud-portrait-edit-$id')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-portrait-title')),
      '新标题',
    );
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-portrait-prompt')),
      '新提示词',
    );
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-portrait-description')),
      '青色长衫',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('read-aloud-portrait-edit-save')),
    );
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-edit-save')),
    );
    await tester.pumpAndSettle();
    expect(draft['林雨'].portraits.single.title, '新标题');
    expect(draft['林雨'].portraits.single.prompt, '新提示词');
    expect(draft['林雨'].portraits.single.description, '青色长衫');
    expect(
      tester
          .widget<Text>(find.byKey(ValueKey('read-aloud-portrait-title-$id')))
          .data,
      '新标题',
    );
    expect(tester.takeException(), isNull);
    await closeAlbum(tester);
  });

  testWidgets('candidate discard leaves no imported file or changed cover', (
    tester,
  ) async {
    await open(tester, (_, _, _) async => image);
    await confirm(tester);
    await waitForCandidate(tester);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-candidate-discard')),
    );
    await tester.pumpAndSettle();
    expect(draft['林雨'].portraits, isEmpty);
    expect(directory.listSync(), isEmpty);
    await closeAlbum(tester);
  });

  testWidgets('reference defaults to the cover and waits for confirmation', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await draft.addPortrait('林雨', image, title: '日常');
    });
    Uint8List? sentReference;
    var calls = 0;
    await open(
      tester,
      (_, _, _) async => image,
      referenceGenerate:
          ({
            required prompt,
            required styleId,
            required imageSizeKey,
            required reference,
            required confirmedOverBudget,
            required cancellation,
          }) async {
            calls++;
            sentReference = reference;
            return image;
          },
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('read-aloud-portrait-generate')),
    );
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-generate')),
    );
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.textContaining('及所选参考图“日常”'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-generate-confirm')),
    );
    await waitForCandidate(tester);
    expect(calls, 1);
    expect(sentReference, isNotNull);
    expect(img.decodePng(sentReference!)?.width, 40);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-candidate-discard')),
    );
    await tester.pumpAndSettle();
    expect(draft['林雨'].portraits.length, 1);
    await closeAlbum(tester);
  });

  testWidgets('reference defaults to cover and explicit none is respected', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await draft.addPortrait('林雨', image, title: '日常');
    });
    var sent = false;
    await open(
      tester,
      (_, _, _) async => image,
      referenceGenerate:
          ({
            required prompt,
            required styleId,
            required imageSizeKey,
            required reference,
            required confirmedOverBudget,
            required cancellation,
          }) async {
            sent = true;
            expect(reference, isNull);
            return image;
          },
    );
    final toggle = find.byKey(
      const ValueKey('read-aloud-portrait-reference-toggle'),
    );
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final none = find.byKey(
      const ValueKey('read-aloud-portrait-reference-none'),
    );
    await tester.ensureVisible(none);
    await tester.tap(none);
    await tester.pumpAndSettle();
    await confirm(tester);
    await waitForCandidate(tester);
    expect(sent, isTrue);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-candidate-discard')),
    );
    await tester.pumpAndSettle();
    expect(draft['林雨'].portraits.length, 1);
    await closeAlbum(tester);
  });

  testWidgets('missing selected reference fails before any generation', (
    tester,
  ) async {
    var calls = 0;
    draft.set(
      '林雨',
      draft['林雨'].copyWith(
        portraitPath: '${directory.path}/missing.png',
        images: [
          CharacterPortraitImage(
            id: 'missing',
            path: '${directory.path}/missing.png',
            title: '缺失参考图',
          ),
        ],
      ),
    );
    await open(tester, (_, _, _) async {
      calls++;
      return image;
    });
    await confirm(tester);
    final warning = find.textContaining('所选参考图无法读取');
    for (var i = 0; i < 200 && warning.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(calls, 0);
    expect(find.textContaining('所选参考图无法读取'), findsOneWidget);
    expect(draft['林雨'].portraits.length, 1);
    await closeAlbum(tester);
  });

  testWidgets(
    'chapter look preview requires acceptance before changing the prompt',
    (tester) async {
      var calls = 0;
      await open(
        tester,
        (_, _, _) async => image,
        chapter: '她穿着青色长衫。',
        extract: (_, _) async {
          calls++;
          return const CharacterPortraitLook(
            title: '雨夜青衣',
            description: '青色长衫，发式略散',
            quotes: ['她穿着青色长衫。'],
            clicked: true,
          );
        },
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('read-aloud-portrait-extract')),
      );
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-portrait-extract')),
      );
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(find.textContaining('本章完整正文'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-portrait-extract-confirm')),
      );
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(draft['林雨'].imagePrompt, '青色长衫，站立，山水背景');
      expect(find.text('“她穿着青色长衫。”'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-portrait-look-accept')),
      );
      await tester.pumpAndSettle();
      expect(draft['林雨'].imagePrompt, '青色长衫，发式略散');
      expect(store['林雨'].imagePrompt, isEmpty);
      await closeAlbum(tester);
    },
  );

  testWidgets(
    'late chapter appearance results are discarded after context changes',
    (tester) async {
      var current = true;
      ReaderAiRequestCancellation? request;
      final reply = Completer<CharacterPortraitLook>();
      await open(
        tester,
        (_, _, _) async => image,
        chapter: '她穿着青色长衫。',
        isCurrent: () => current,
        extract: (cancellation, _) {
          request = cancellation;
          return reply.future;
        },
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('read-aloud-portrait-extract')),
      );
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-portrait-extract')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-portrait-extract-confirm')),
      );
      await tester.pumpAndSettle();
      current = false;
      reply.complete(
        const CharacterPortraitLook(
          title: '雨夜青衣',
          description: '青衣',
          quotes: ['她穿着青色长衫。'],
          clicked: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(request, isNotNull);
      expect(
        find.byKey(const ValueKey('read-aloud-portrait-look-accept')),
        findsNothing,
      );
      expect(draft['林雨'].imagePrompt, '青色长衫，站立，山水背景');
      await closeAlbum(tester);
    },
  );
}
