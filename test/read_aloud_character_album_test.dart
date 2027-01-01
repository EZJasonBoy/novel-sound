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
    CharacterPortraitGenerator generate,
  ) async {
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
                isCurrent: () => true,
                onImport: () {},
                onCrop: (_) {},
                bookId: 'album-ui',
                chapterId: 'chapter',
                generator: generate,
              ),
            ),
          ),
        ),
      ),
    );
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

  Future<void> confirm(WidgetTester tester) async {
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
      await waitForPortrait(tester);
      await tester.pumpAndSettle();
      expect(draft['林雨'].portraits.length, 1);
      expect(draft['林雨'].portraits.single.prompt, '青色长衫，站立，山水背景');
      expect(store['林雨'].portraits, isEmpty);
      expect(find.text('当前封面'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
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
    await tester.pumpWidget(const SizedBox());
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
      await waitForPortrait(tester);
      await tester.pumpAndSettle();
      expect(draft['林雨'].portraits.length, 1);
      await tester.pumpWidget(const SizedBox());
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
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-portrait-edit-save')),
    );
    await tester.pumpAndSettle();
    expect(draft['林雨'].portraits.single.title, '新标题');
    expect(draft['林雨'].portraits.single.prompt, '新提示词');
    expect(find.text('新标题'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
