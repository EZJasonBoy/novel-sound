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
