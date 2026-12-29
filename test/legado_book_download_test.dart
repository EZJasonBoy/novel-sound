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
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_book_download.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/shelf_store.dart';

const _host = 'https://books.example.test';
const _source = LegadoBookSource(
  bookSourceUrl: _host,
  bookSourceName: '下载书站',
  ruleBookInfo: LegadoBookInfoRule(name: 'h1@text', downloadUrls: 'a@href'),
);
const _book = LegadoBookItem(
  sourceUrl: _host,
  sourceName: '下载书站',
  bookUrl: '$_host/detail',
  name: '归舟',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <String>[];
  final fileSource = _source.copyWith(bookSourceType: 3);
  late Directory root;
  late LegadoBookService service;
  late LegadoBookDownload downloader;
  late ImportedBookStore files;
  final shelf = ShelfStore.instance;
  Future<http.Response> respond(http.Request request) async {
    requests.add(request.url.path);
    expect(request.method, 'GET');
    expect(request.headers.containsKey('Cookie'), isFalse);
    expect(request.headers.containsKey('Authorization'), isFalse);
    String type = 'text/plain';
    String body;
    switch (request.url.path) {
      case '/detail':
        type = 'text/html';
        body =
            '<h1>归舟</h1><a href="/story.txt">TXT</a><a href="/story.txt">重复</a><a href="/story.epub">EPUB</a>';
      case '/story.txt':
        body = '第一章 初遇\n雨后江面。\n“请先登录后再阅读。”他指着屏幕。\n第二章 归途\n归舟已至。';
      case '/forbidden.txt':
        body = '403 Forbidden';
      case '/login.txt':
        body = '请先登录后再阅读。';
      case '/oversize.txt':
        body = '大' * 500;
      case '/redirect.txt':
        return http.Response(
          '',
          302,
          headers: {'location': 'http://127.0.0.1/secret'},
        );
      case '/url.txt':
        body = 'https://books.example.test/next.txt';
      case '/bad.epub':
        body = '这不是电子书';
      default:
        body = '<!doctype html><html><body>请登录</body></html>';
    }
    return http.Response.bytes(
      utf8.encode(body),
      200,
      headers: {'content-type': '$type; charset=utf-8'},
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
    requests.clear();
    root = await Directory.systemTemp.createTemp('legado-file-');
    Hive.init(root.path);
    await shelf.init();
    files = ImportedBookStore(rootDirectoryProvider: () async => root);
    service = LegadoBookService(
      client: MockClient(respond),
      tocCacheDirectoryProvider: () async => null,
    );
    downloader = LegadoBookDownload(
      importedBookStore: files,
      maxBytes: 1024,
      lookup: (host) async => [
        InternetAddress(
          host == 'blocked.example.test' ? '127.0.0.1' : '1.1.1.1',
        ),
      ],
      clientFactory: (_) => MockClient(respond),
    );
  });
  tearDown(() async {
    service.close();
    await Hive.close();
    await root.delete(recursive: true);
  });

  test('详情解析多地址，去重，纯文件不请求目录和正文，混合书源保留在线能力', () async {
    final info = await service.bookInfo(_source, _book);
    expect(info.downloadUrls, ['$_host/story.txt', '$_host/story.epub']);
    expect(info.downloadOnly(_source), isTrue);
    expect(
      info.downloadOnly(
        _source.copyWith(
          ruleToc: const LegadoTocRule(chapterList: 'li'),
          ruleContent: const LegadoContentRule(content: 'main'),
        ),
      ),
      isFalse,
    );
    await expectLater(service.toc(_source, info), throwsStateError);
    await expectLater(
      service.content(
        _source,
        info,
        const LegadoChapterItem(index: 0, title: '链接', url: '$_host/story.txt'),
      ),
      throwsStateError,
    );
    const direct = LegadoBookItem(
      sourceUrl: _host,
      sourceName: '下载书站',
      bookUrl: '$_host/story.txt',
      name: '归舟',
    );
    expect((await service.bookInfo(_source, direct)).downloadUrls, [
      '$_host/story.txt',
    ]);
    expect(requests, ['/detail']);
    expect(
      LegadoBookSource.fromJson(_source.toJson()).ruleBookInfo!.downloadUrls,
      'a@href',
    );
  });

  test('文件型书源从管理入口单独解析，用户选择后写入真实本地书和书架，后续无效响应保留旧书', () async {
    expect(fileSource.canSearchNovels, isFalse);
    final info = await downloader.resolveFileSource(
      fileSource,
      '$_host/detail',
      service: service,
    );
    expect(info.downloadUrls, ['$_host/story.txt', '$_host/story.epub']);
    expect(requests, ['/detail']);
    final book = await downloader.importBook(
      info.downloadUrls.first,
      title: info.name,
    );
    expect(book.format, 'txt');
    expect(book.title, '归舟');
    expect(shelf.containsItem(book.toMediaItem()), isTrue);
    expect(await files.readTxtSource(book.id), contains('归舟已至'));
    for (final path in [
      'invalid.txt',
      'url.txt',
      'forbidden.txt',
      'login.txt',
      'bad.epub',
      'oversize.txt',
      'redirect.txt',
    ]) {
      await expectLater(
        downloader.importBook('$_host/$path', title: '归舟'),
        throwsA(isA<FormatException>()),
      );
    }
    expect((await files.books()).single.id, book.id);
    expect(shelf.containsItem(book.toMediaItem()), isTrue);
    expect(await files.readTxtSource(book.id), contains('雨后江面'));
    expect(await files.readTxtSource(book.id), contains('请先登录后再阅读'));
    expect(requests, isNot(contains('/secret')));
  });

  test('拒绝非网络、内部地址、含凭据、域名解析到本机以及受保护域名，不发请求', () async {
    for (final url in [
      'file:///book.txt',
      'http://127.0.0.1/book.txt',
      'http://192.168.2.8/book.txt',
      'https://user:pass@books.example.test/book.txt',
      'https://blocked.example.test/book.txt',
      'https://fanqienovel.com/book.txt',
    ]) {
      await expectLater(
        downloader.importBook(url, title: '归舟'),
        throwsA(isA<FormatException>()),
      );
    }
    expect(requests, isEmpty);
  });

  testWidgets('下载型详情显示文件按钮，选择前不下载、不直读和不加入在线书架', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoBookDetailPage(
          source: _source,
          book: _book,
          service: service,
          autoOpenReader: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('开始阅读'), findsNothing);
    expect(find.text('加入书架'), findsNothing);
    expect(find.text('加载目录失败'), findsNothing);
    await tester.tap(find.byKey(const Key('legado-file-download')));
    await tester.pumpAndSettle();
    expect(find.textContaining('story.txt'), findsOneWidget);
    expect(find.textContaining('story.epub'), findsOneWidget);
    expect(requests, ['/detail']);
    Navigator.of(tester.element(find.textContaining('story.txt'))).pop();
    await tester.pumpAndSettle();
    expect(requests, ['/detail']);
  });
}
