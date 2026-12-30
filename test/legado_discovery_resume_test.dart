import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/fakes.dart';

const _source = LegadoBookSource(
  bookSourceName: '书库',
  bookSourceUrl: 'https://books.example.test',
  searchUrl: '/search?q={{key}}',
  exploreUrl: '热读::/hot',
  ruleSearch: LegadoSearchRule(bookList: '.row'),
  ruleToc: LegadoTocRule(chapterList: 'li'),
  ruleContent: LegadoContentRule(content: 'body'),
);
const _book = LegadoBookItem(
  name: '山河有信',
  author: '张甲',
  bookUrl: 'https://books.example.test/book',
  sourceUrl: 'https://books.example.test',
  sourceName: '书库',
);
const _chapters = [
  LegadoChapterItem(index: 0, title: '一', url: '/1'),
  LegadoChapterItem(index: 1, title: '二', url: '/2'),
];

class _Service extends LegadoBookService {
  bool fail = false;
  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    if (fail) throw StateError('加载详情失败');
    return book;
  }

  @override
  Future<List<LegadoChapterItem>?> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => null;

  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => _chapters;

  @override
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async => LegadoChapterContent(
    title: chapter.title,
    paragraphs: const ['重读正文。'],
    rawText: '重读正文。',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);
  late Directory directory;
  late _Service service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fq-discovery-');
    Hive.init(directory.path);
    SharedPreferences.setMockInitialValues({});
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    BookOpenPreferences.instance.resetForTest();
    LegadoSourceStore.instance.resetForTest();
    await LegadoSourceStore.instance.upsertAll([_source]);
    service = _Service();
  });
  tearDown(() async {
    service.close();
    await directory.delete(recursive: true);
  });

  for (final mode in ['独立目录', '同址目录', '作者冲突', '拒绝访问', '登录检查失败']) {
    testWidgets('列表详情失败时核对已存书籍和进度 · $mode', (tester) async {
      await prepareReaderPortTestConfiguration(tester, localBookUpdates: true);
      await BookOpenPreferences.instance.setDiscoverDirectReader(true);
      final loginFailure = mode == '登录检查失败';
      final source = _source.copyWith(
        loginCheckJs: loginFailure
            ? 'result.body() === "invalid" ? null : result'
            : 'result',
        ruleBookInfo: const LegadoBookInfoRule(tocUrl: '.toc@href'),
        ruleToc: const LegadoTocRule(
          chapterList: 'li',
          chapterName: 'a@text',
          chapterUrl: 'a@href',
        ),
      );
      await LegadoSourceStore.instance.upsertAll([source]);
      final same = mode == '同址目录';
      final denied = mode == '拒绝访问';
      final conflict = mode == '作者冲突';
      final saved = _book.copyWith(
        intro: '在架版本的完整简介',
        lastChapter: same || denied ? '' : '二',
        tocUrl: same || denied ? '' : '${source.sourceId}/toc',
      );
      final listed = conflict ? _book.copyWith(author: '另一位作者') : _book;
      final requests = <String>[];
      final api = LegadoBookService(
        tocCacheDirectoryProvider: () async => null,
        client: MockClient((request) async {
          requests.add(request.url.path);
          if (requests.length == 1 || (conflict && requests.length == 2)) {
            return http.Response(
              '<li><a href="/1">One</a></li><li><a href="/2">Two</a></li>',
              200,
            );
          }
          if (loginFailure) return http.Response('invalid', 200);
          return http.Response('', denied ? 403 : 503);
        }),
      );
      addTearDown(api.close);
      final toc = await api.toc(source, saved);
      expect(toc, hasLength(2));
      // A recycled URL can have two cached catalogues with the same chapter
      // links. The shelf history belongs only to the saved author.
      if (conflict) expect(await api.toc(source, listed), hasLength(2));
      expect(await LegadoReaderBridge.rememberBook(source, saved), isTrue);
      await completeReaderIo(tester, () async {
        await ShelfStore.instance.add(
          LegadoReaderBridge.toShelfMediaItem(source, saved),
        );
        await LibraryStore.instance.addHistory({
          'id': saved.scopedBookId,
          'bookId': saved.scopedBookId,
          'kind': 'book',
          'title': saved.name,
          'chapterId': toc.last.chapterId,
          'episode': 1,
          'progress': .5,
          'time': DateTime.now().millisecondsSinceEpoch,
        });
      });
      await tester.pumpWidget(
        MaterialApp(
          home: same
              ? Scaffold(
                  body: LegadoSourceHomeBody(
                    source: source,
                    exploreLoader: (_, _) async => [listed],
                    detailService: api,
                  ),
                )
              : LegadoSearchPage(
                  initialQuery: '山河',
                  initialSource: source,
                  detailService: api,
                  searchService: AggregatedNovelSearchService(
                    legadoCatalogLoader: () async => [source],
                    legadoSearchLoader: (_, _) async => [listed],
                  ),
                ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(listed.name));
      await pumpReaderAndSettle(tester);
      expect(find.byType(LegadoBookDetailPage), findsOneWidget);
      expect(find.byType(ReaderPage), findsNothing);
      expect(requests, [
        same || denied ? '/book' : '/toc',
        if (conflict) '/book',
        '/book',
      ]);
      final remembered = await LegadoReaderBridge.loadRememberedBook(
        saved.scopedBookId,
      );
      expect(remembered?.intro, saved.intro);
      expect(remembered?.tocUrl, saved.tocUrl);
      if (conflict || denied || loginFailure) {
        final message = loginFailure
            ? '登录检查未返回有效响应'
            : denied
            ? '403'
            : '503';
        expect(find.textContaining(message), findsWidgets);
        expect(find.text('继续阅读 · 第2章'), findsNothing);
      } else {
        expect(find.text(saved.intro), findsOneWidget);
        expect(find.text('继续阅读 · 第2章'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final (search, mode) in [
    (true, '继续'),
    (false, '继续'),
    (true, '无进度'),
    (false, '进度失效'),
    (true, '偏好关闭'),
    (false, '加载失败'),
    (true, '手动详情'),
    (false, '手动详情'),
  ]) {
    testWidgets('${search ? "社区搜索" : "发现"} • $mode', (tester) async {
      await BookOpenPreferences.instance.setDiscoverDirectReader(
        mode != '偏好关闭',
      );
      if (mode != '无进度') {
        await completeReaderIo(
          tester,
          () => LibraryStore.instance.addHistory({
            'id': _book.scopedBookId,
            'bookId': _book.scopedBookId,
            'kind': 'book',
            'title': _book.name,
            'chapterId': mode == '进度失效' ? 'removed' : _chapters.last.chapterId,
            'episode': 1,
            'progress': .5,
            'time': DateTime.now().millisecondsSinceEpoch,
          }),
        );
      }
      service.fail = mode == '加载失败';
      // Opening ReaderPage starts lazy bookmark and underline reads. Drain
      // these queues in the widget zone before closing Hive on Windows.
      await prepareReaderPortTestConfiguration(tester, localBookUpdates: true);
      await tester.pumpWidget(
        MaterialApp(
          home: search
              ? LegadoSearchPage(
                  initialQuery: '山河',
                  initialSource: _source,
                  detailService: service,
                  searchService: AggregatedNovelSearchService(
                    legadoCatalogLoader: () async => [_source],
                    legadoSearchLoader: (_, _) async => [_book],
                  ),
                )
              : Scaffold(
                  body: LegadoSourceHomeBody(
                    source: _source,
                    exploreLoader: (_, _) async => [_book],
                    detailService: service,
                  ),
                ),
        ),
      );
      await tester.pumpAndSettle();
      final target = mode == '手动详情'
          ? find.byTooltip('查看详情')
          : find.text(_book.name);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await pumpReaderAndSettle(tester);
      if (mode == '继续') {
        final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
        expect(reader.bookId, _book.scopedBookId);
        expect(reader.startIndex, 1);
      } else {
        expect(find.byType(LegadoBookDetailPage), findsOneWidget);
        expect(find.byType(ReaderPage), findsNothing);
        if (mode == '加载失败') {
          expect(find.textContaining('加载详情失败'), findsWidgets);
        } else if (mode == '无进度' || mode == '进度失效') {
          expect(find.text('开始阅读'), findsOneWidget);
        } else {
          expect(find.text('继续阅读 · 第2章'), findsOneWidget);
        }
      }
      expect(tester.takeException(), isNull);
    });
  }
}
