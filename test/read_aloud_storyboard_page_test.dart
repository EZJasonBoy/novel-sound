import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_read_aloud_storyboard.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const firstBody = '🌆夜幕降临。林雨说：“请进。”';
  const secondBody = '多年以后，林雨说：“好久不见。”';
  late _Playback playback;
  late _ChapterCache cache;
  int networkReads = 0;
  NarrationRoles script(String id, String title, String body, int chapter) =>
      NarrationRoles(
        'book',
        id,
        '$title\n$body',
        'engine',
        position: (chapter: chapter, base: 0),
      )..enabled = true;
  Future<void> seed(NarrationRoles roles, String title, String stage) async {
    final index = roles.source.units.indexWhere(
      (unit) => roles.text.substring(unit.start, unit.end).contains('“'),
    );
    final parts = <int, StoryPart>{
      index: (kind: SpeechKind.dialogue, speaker: '林雨', stage: stage),
    };
    await roles.storyboardCache.save(
      roles.source,
      parts,
      title: title,
      scenes: [
        StoryScene(
          start: 0,
          end: roles.source.units.length,
          title: title == '第一章' ? '夜色中的门外' : '重逢',
        ),
      ],
    );
    roles.useStoryboard(parts);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    networkReads = 0;
    cache = _ChapterCache();
    final current = script('c1', '第一章', firstBody, 0);
    await seed(current, '第一章', '童年');
    await seed(script('c2', '第二章', secondBody, 1), '第二章', '青年');
    cache.texts['c2'] = ChapterContent.fromPlainText(secondBody).toCacheText();
    playback = _Playback(
      current,
      SystemTtsBook(
        bookId: 'book',
        title: '测试小说',
        chapters: [
          Chapter(itemId: 'c1', title: '第一章', volumeName: ''),
          Chapter(itemId: 'c2', title: '第二章', volumeName: ''),
        ],
        startIndex: 0,
        initialContent: ChapterContent.fromPlainText(firstBody),
        cache: cache,
        textLoader: (_) async {
          networkReads++;
          throw StateError('No network');
        },
      ),
    );
  });

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  Future<void> mount(
    WidgetTester tester, {
    double width = 390,
    double scale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showReadAloudStoryboard(context, playback, liquid: false),
              child: const Text('打开分镜'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开分镜'));
    await flush(tester);
  }

  testWidgets(
    'scene groups show exact current text and seek with source UTF-16 coordinates',
    (tester) async {
      await mount(tester);
      expect(find.text('夜色中的门外'), findsOneWidget);
      final unit = playback.roles.source.units.indexWhere(
        (unit) =>
            playback.roles.text.substring(unit.start, unit.end).contains('“'),
      );
      await tester.ensureVisible(
        find.byKey(ValueKey('read-aloud-story-$unit')),
      );
      await tester.tap(find.byKey(ValueKey('read-aloud-story-$unit')));
      await flush(tester);
      expect(playback.seek, (
        chapter: 'c1',
        offset: playback.roles.source.units[unit].start,
      ));
      expect(playback.applied, 0);
    },
  );

  testWidgets(
    'book cache opens a different local chapter without switching or network',
    (tester) async {
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
      await flush(tester);
      await tester.tap(find.text('第二章'));
      await flush(tester);
      expect(find.text('重逢'), findsOneWidget);
      expect(find.text('“好久不见。”'), findsOneWidget);
      expect(find.text('仅查看缓存，不改变当前朗读'), findsOneWidget);
      expect(cache.reads, ['c2']);
      expect(networkReads, 0);
      expect(playback.roles.chapterId, 'c1');
      expect(playback.applied, 0);
      expect(find.byTooltip('校正第 1 段说话人'), findsNothing);
      await tester.tap(find.text('返回当前章'));
      await flush(tester);
      expect(find.text('夜色中的门外'), findsOneWidget);
    },
  );

  testWidgets(
    'imported book cache can read its local chapter loader without a text cache',
    (tester) async {
      const localId = 'local_123_abcdef';
      final first = NarrationRoles(
        localId,
        'c1',
        '第一章\n$firstBody',
        'engine',
        position: (chapter: 0, base: 0),
      )..enabled = true;
      final second = NarrationRoles(
        localId,
        'c2',
        '第二章\n$secondBody',
        'engine',
        position: (chapter: 1, base: 0),
      )..enabled = true;
      await seed(first, '第一章', '童年');
      await seed(second, '第二章', '青年');
      var localReads = 0;
      playback = _Playback(
        first,
        SystemTtsBook(
          bookId: localId,
          title: '本地小说',
          chapters: playback.book.chapters,
          startIndex: 0,
          initialContent: ChapterContent.fromPlainText(firstBody),
          localOnly: true,
          textLoader: (chapter) async {
            localReads++;
            expect(chapter.itemId, 'c2');
            return ChapterContent.fromPlainText(secondBody).toCacheText();
          },
        ),
      );
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
      await flush(tester);
      await tester.tap(find.text('第二章'));
      await flush(tester);
      expect(find.text('“好久不见。”'), findsOneWidget);
      expect(localReads, 1);
      expect(networkReads, 0);
      expect(playback.roles.chapterId, 'c1');
    },
  );

  testWidgets('missing or changed local body shows labels and coordinates', (
    tester,
  ) async {
    cache.texts['c2'] = ChapterContent.fromPlainText('被替换的章节正文。').toCacheText();
    await mount(tester);
    await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
    await flush(tester);
    await tester.tap(find.text('第二章'));
    await flush(tester);
    expect(find.textContaining('本地正文缺失或与分镜签名不符'), findsOneWidget);
    expect(find.textContaining('UTF-16'), findsWidgets);
    expect(find.textContaining('被替换'), findsNothing);
    expect(find.text('林雨 · 青年'), findsOneWidget);
    expect(networkReads, 0);
    expect(playback.seek, isNull);
  });

  testWidgets(
    'stage timeline is original-book ordered and opens cached details',
    (tester) async {
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-1')));
      await flush(tester);
      expect(find.text('林雨 · 童年'), findsOneWidget);
      expect(find.text('林雨 · 青年'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('林雨 · 童年')).dy,
        lessThan(tester.getTopLeft(find.text('林雨 · 青年')).dy),
      );
      await tester.tap(find.text('林雨 · 青年'));
      await flush(tester);
      expect(find.text('重逢'), findsOneWidget);
      expect(playback.roles.chapterId, 'c1');
    },
  );

  testWidgets('unquoted narrator can be corrected, persisted and restored', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.byKey(const ValueKey('read-aloud-story-correct-0')));
    await flush(tester);
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-story-correction-name')),
      '林雨',
    );
    await tester.tap(find.text('保存校正'));
    await flush(tester);
    expect(playback.applied, 1);
    expect(playback.roles.speaker(0), '林雨');
    expect(playback.roles.manual[0], '林雨');
    expect(find.textContaining('已校正'), findsWidgets);
    final restored = script('c1', '第一章', firstBody, 0);
    await restored.load();
    expect(restored.manual[0], '林雨');
    await tester.tap(find.byKey(const ValueKey('read-aloud-story-correct-0')));
    await flush(tester);
    await tester.tap(find.text('恢复自动'));
    await flush(tester);
    expect(playback.applied, 2);
    expect(playback.roles.manual, isEmpty);
    expect(playback.seek, isNull);
  });

  testWidgets(
    'generation requires explicit external-send confirmation and cancel leaves cache',
    (tester) async {
      await mount(tester);
      await tester.tap(find.text('重新生成'));
      await flush(tester);
      expect(find.text('生成本章分镜？'), findsOneWidget);
      expect(find.textContaining('发送给「人物卡提取」配置的服务商'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await flush(tester);
      expect(playback.applied, 0);
      expect(await StoryboardCache.chapters('book'), hasLength(2));
      expect(networkReads, 0);
    },
  );

  testWidgets(
    'narrow screen large text keeps controls reachable without overflow',
    (tester) async {
      await mount(tester, width: 320, scale: 2);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
      await flush(tester);
      expect(find.text('本书已缓存分镜'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-1')));
      await flush(tester);
      expect(find.text('人物阶段时间线'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

class _ChapterCache implements ChapterCache {
  final texts = <String, String>{};
  final reads = <String>[];
  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async {
    reads.add(chapterId);
    return texts[chapterId];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Playback extends ChangeNotifier implements SystemTtsPlayback {
  _Playback(this.roles, this.book);
  @override
  NarrationRoles roles;
  @override
  final SystemTtsBook book;
  @override
  bool get closed => false;
  @override
  bool get canSeekSentence => true;
  @override
  int get spokenOffset => 0;
  @override
  String get chapterTitle => '第一章';
  ({String chapter, int offset})? seek;
  int applied = 0;
  @override
  void seekToSentence(String chapterId, int offset) =>
      seek = (chapter: chapterId, offset: offset);
  @override
  Future<void> applyRoles(NarrationRoles draft) async {
    await draft.save();
    roles = draft;
    applied++;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
