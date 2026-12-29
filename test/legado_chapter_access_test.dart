import 'dart:convert';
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
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_catalogue.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/fakes.dart';

const _host = 'https://access.example.test';
const _source = LegadoBookSource(
  bookSourceUrl: _host,
  bookSourceName: '章节权限',
  ruleToc: LegadoTocRule(
    chapterList: r'$.rows',
    chapterName: r'$.title',
    chapterUrl: r'$.url',
    updateTime: r'$.date',
    isVip: r'$.vip',
    isPay: r'$.paid',
    formatJs: 'title+"-"+index',
  ),
  ruleContent: LegadoContentRule(
    content: r'$.body',
    payAction: '@js:java.ajax("https://access.example.test/pay")',
  ),
);
const _book = LegadoBookItem(
  sourceUrl: _host,
  sourceName: '章节权限',
  bookUrl: '$_host/book',
  name: '春日',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LegadoBookService service;
  final requests = <String>[];
  LegadoBookService createService({bool disk = true}) => LegadoBookService(
    tocCacheDirectoryProvider: () async => disk ? root : null,
    client: MockClient((request) async {
      requests.add(request.url.path);
      final body = switch (request.url.path) {
        '/book' => {
          'rows': [
            {
              'title': '序',
              'url': '/free',
              'vip': false,
              'paid': false,
              'date': '昨天',
            },
            {
              'title': '上',
              'url': '/paid',
              'vip': true,
              'paid': true,
              'date': '今天',
            },
            {
              'title': '下',
              'url': '/locked',
              'vip': true,
              'paid': false,
              'date': '刚刚',
            },
          ],
        },
        '/free' => {'body': '开放的章节正文。'},
        '/unknown' => {
          'rows': [
            {'title': '试读', 'url': '/preview', 'vip': true},
            {'title': '登录', 'url': '/login', 'vip': true, 'paid': ''},
            {'title': '过期', 'url': '/stale', 'vip': true, 'paid': null},
          ],
        },
        '/preview' => {'body': '“请先登录后再阅读。”他合上电脑。'},
        '/login' => {'body': '请先登录后再阅读。'},
        '/titled-dialogue' => {'body': '第一章\n“请先登录后再阅读。”他合上电脑。'},
        '/paged' => {'body': '第一页正文。', 'next': '/titled-login'},
        '/titled-login' => {'body': '<h1>第一章</h1><p>请先登录后再阅读。</p>'},
        '/renamed-error' => {
          'heading': '调整后的章名',
          'body': '调整后的章名\n403 Forbidden',
        },
        '/renamed-paged' => {
          'heading': '调整后的章名',
          'body': '第一页确有可读正文。',
          'next': '/renamed-login',
        },
        '/renamed-login' => {'body': '<h1>调整后的章名</h1><p>请先登录</p>'},
        '/renamed-dialogue' => {
          'heading': '调整后的章名',
          'body': '他输入了网址。',
          'next': '/screen',
        },
        '/screen' => {'body': '屏幕上显示了四个字。\n请先登录'},
        '/paid' => {'body': '已购章节正文。'},
        '/stale' => {'body': '本章节为 VIP 章节，请订阅后阅读。'},
        '/error' => {'body': '403 Forbidden'},
        _ => {'body': '请购买本章后阅读。'},
      };
      return http.Response.bytes(
        utf8.encode(jsonEncode(body)),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    requests.clear();
    root = await Directory.systemTemp.createTemp('legado-access-');
    Hive.init(root.path);
    LegadoSourceStore.instance.resetForTest();
    await LegadoSourceStore.instance.upsertAll([_source]);
    service = createService();
  });
  tearDown(() async {
    service.close();
    await ChapterCacheStore.instance.closeForTesting();
    await Hive.close();
    await root.delete(recursive: true);
  });

  test('免费、已购和未购识别贯穿标题脚本、两种目录缓存、正文下载', () async {
    final toc = await service.toc(_source, _book);
    // The formatJs global index is one-based. The reader index is zero-based.
    expect(toc.map((c) => c.title), ['序-1', '上-2', '下-3']);
    expect(toc.map((c) => c.index), [0, 1, 2]);
    expect(toc.map((c) => c.updateTime), ['昨天', '今天', '刚刚']);
    final cold = createService();
    addTearDown(cold.close);
    final restored = (await cold.cachedToc(_source, _book))!;
    final catalogue = LegadoReaderCatalogue(restored);
    final saved = CachedBook.fromMap(catalogue.cachedBook(_book).toMap())!;
    expect(saved.chapters.map((c) => c.tag), [
      '免费 · 昨天',
      '已购 · 今天',
      'VIP 未购 · 刚刚',
    ]);
    final cache = MemoryChapterCache();
    final task = ChapterDownload(
      cache: cache,
      book: saved,
      loader: (chapter) => catalogue.load(_source, _book, chapter, cold),
    );
    addTearDown(task.dispose);
    await task.start(startIndex: 0, count: 3, pin: true);
    expect(task.value.failed, isTrue);
    expect(task.value.errorReason, contains('VIP'));
    expect(await cache.cachedChapterIds(saved.id), {
      toc[0].chapterId,
      toc[1].chapterId,
    });
    expect(requests, ['/book', '/free', '/paid']);
    expect(restored.last.accessPage(_source).toString(), '$_host/locked');
    expect(
      restored.last
          .accessPage(
            _source.copyWith(
              ruleContent: const LegadoContentRule(
                payAction: 'https://access.example.test/help',
              ),
            ),
          )
          .toString(),
      '$_host/help',
    );
  });

  test('只有 VIP 规则时允许原站正常返回的试读，无需购买也不执行付费动作', () async {
    final source = _source.copyWith(
      ruleToc: const LegadoTocRule(
        chapterList: r'$.rows',
        chapterName: r'$.title',
        chapterUrl: r'$.url',
        isVip: r'$.vip',
      ),
    );
    final book = _book.copyWith(tocUrl: '$_host/unknown');
    final chapter = (await service.toc(source, book)).first;
    expect(chapter.tag, 'VIP · 购买状态未知');
    expect(chapter.requiresPurchase, isFalse);
    final content = await service.content(source, book, chapter);
    expect(content.rawText, contains('他合上电脑'));
    expect(requests, ['/unknown', '/preview']);
  });

  test('付款字段缺失、空值与 null 经标题脚本和磁盘恢复仍为未知，正文缓存排除登录提示', () async {
    final book = _book.copyWith(tocUrl: '$_host/unknown');
    await service.toc(_source, book);
    final cold = createService();
    addTearDown(cold.close);
    final toc = (await cold.cachedToc(_source, book))!;
    expect(toc.map((c) => c.title), ['试读-1', '登录-2', '过期-3']);
    expect(toc.map((c) => c.payKnown), everyElement(isFalse));
    expect(toc.map((c) => c.tag), everyElement('VIP · 购买状态未知'));
    final catalogue = LegadoReaderCatalogue(toc);
    final cache = MemoryChapterCache();
    final task = ChapterDownload(
      cache: cache,
      book: catalogue.cachedBook(book),
      loader: (chapter) => catalogue.load(_source, book, chapter, cold),
    );
    addTearDown(task.dispose);
    await task.start(startIndex: 0, count: 2, pin: true);
    expect(task.value.failed, isTrue);
    expect(await cache.cachedChapterIds(book.scopedBookId), {
      toc.first.chapterId,
    });
    expect(requests, ['/unknown', '/preview', '/login']);
  });

  test('权限变动的订阅提示和伪成功的错误页面均不能作为正文', () async {
    for (final path in ['stale', 'error']) {
      await expectLater(
        service.content(
          _source,
          _book,
          LegadoChapterItem(
            index: 0,
            title: '已购章',
            url: '$_host/$path',
            isVip: true,
            isPay: true,
          ),
        ),
        throwsStateError,
      );
    }
  });

  test('重复标题后的登录或错误页不可缓存，分页中途拦截也不能保存半章，正常对白保留', () async {
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(
        content: r'$.body',
        nextContentUrl: r'$.next',
        title: r'$.heading',
      ),
    );
    const paths = [
      'titled-dialogue',
      'titled-login',
      'paged',
      'renamed-error',
      'renamed-paged',
    ];
    final toc = [
      for (var i = 0; i < paths.length; i++)
        LegadoChapterItem(index: i, title: '第一章', url: '$_host/${paths[i]}'),
    ];
    final catalogue = LegadoReaderCatalogue(toc);
    final cache = MemoryChapterCache();
    final task = ChapterDownload(
      cache: cache,
      book: catalogue.cachedBook(_book),
      loader: (chapter) => catalogue.load(source, _book, chapter, service),
    );
    addTearDown(task.dispose);
    for (var i = 0; i < toc.length; i++) {
      await task.start(startIndex: i, count: 1, pin: true);
      expect(task.value.failed, i != 0, reason: paths[i]);
      if (i != 0) expect(task.value.errorReason, contains('权限提示'));
    }
    expect(await cache.cachedChapterIds(_book.scopedBookId), {
      toc.first.chapterId,
    });
    expect(requests, [
      '/titled-dialogue',
      '/titled-login',
      '/paged',
      '/titled-login',
      '/renamed-error',
      '/renamed-paged',
      '/renamed-login',
    ]);
  });

  test('标题规则改名后，保留分页中以普通叙述开头的短正文', () async {
    final chapter = await service.content(
      _source.copyWith(
        ruleContent: const LegadoContentRule(
          content: r'$.body',
          nextContentUrl: r'$.next',
          title: r'$.heading',
        ),
      ),
      _book,
      const LegadoChapterItem(
        index: 0,
        title: '第一章',
        url: '$_host/renamed-dialogue',
      ),
    );
    expect(chapter.title, '调整后的章名');
    expect(chapter.paragraphs, ['他输入了网址。', '屏幕上显示了四个字。', '请先登录']);
    expect(requests, ['/renamed-dialogue', '/screen']);
  });

  testWidgets('点击未购章节先提示并展示原站域名，取消不请求正文或付款脚本', (tester) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await completeReaderIo(tester, () async {
        await ChapterCacheStore.instance.closeForTesting();
        await Hive.close();
      });
    });
    await tester.runAsync(() async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      await ChapterCacheStore.instance.cachedChapterIds(_book.scopedBookId);
    });
    final online = createService(disk: false);
    addTearDown(online.close);
    await tester.binding.setSurfaceSize(const Size(340, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoBookDetailPage(
          source: _source,
          book: _book,
          service: online,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('目录'));
    await tester.pumpAndSettle();
    for (final tag in ['免费 · 昨天', '已购 · 今天', 'VIP 未购 · 刚刚']) {
      expect(find.text(tag), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('legado-toc-row-2')));
    await tester.pumpAndSettle();
    expect(find.textContaining('access.example.test'), findsOneWidget);
    expect(find.text('前往原站'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(requests, ['/book']);
    expect(tester.takeException(), isNull);
  });
}
