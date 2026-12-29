import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('关键词和变量只展开一次，JSON 数字分支仍转义字符串内容', () {
    const keyword = '<甲,乙>{{flag}}{{@get:{label}}}"\n';
    LegadoRequestSpec post(String body) => LegadoHttpClient.buildRequestSpec(
      '/s,${jsonEncode({'method': 'POST', 'body': body})}',
      baseUrl: 'https://example.test',
      key: keyword,
      page: 2,
      variables: const {'flag': 'ignored', 'label': 'ignored'},
    );
    final form = post('q={{key}}&page=<1,2>');
    expect(Uri.splitQueryString(form.body!), {'q': keyword, 'page': '2'});
    final raw = post('{"q":"{{key}}","first":<1,2>,"page":searchPage}');
    expect(jsonDecode(raw.body!), {'q': keyword, 'first': 2, 'page': 2});
  });

  test('默认表单按字段编码，保留已编码值、重名、无等号和空值', () {
    final form = LegadoHttpClient.buildRequestSpec(
      '/s,{"method":"POST","body":"tag=%E4%B9%A6&tag=a+b&flag&x=&b64=QQ==&q={{key}}"}',
      baseUrl: 'https://example.test',
      key: 'a b&name=+*~!',
    );
    expect(
      form.body,
      'tag=%E4%B9%A6&tag=a%2Bb&flag&x=&b64=QQ%3D%3D&q=a+b%26name%3D%2B*%7E%21',
    );
  });

  test('搜索脚本可生成整个表单或 JSON，字段值只展开一次且保留 JSON 类型', () async {
    SharedPreferences.setMockInitialValues({});
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final books = LegadoBookService();
    addTearDown(books.close);
    final requests = <(String?, String)>[];
    server.listen((request) async {
      requests.add((
        request.headers.contentType?.mimeType,
        await utf8.decoder.bind(request).join(),
      ));
      request.response.headers.contentType = ContentType.json;
      request.response.write('{"books":[{"name":"sample","url":"/book"}]}');
      await request.response.close();
    });
    Future<String> submit(String body, String key, String type) async {
      final options = jsonEncode({'method': 'POST', 'body': body});
      final source = LegadoBookSource(
        bookSourceUrl: 'http://127.0.0.1:${server.port}',
        bookSourceName: '本机回显',
        searchUrl: '/echo,$options',
        ruleSearch: const LegadoSearchRule(
          bookList: r'$.books',
          name: r'$.name',
          bookUrl: r'$.url',
        ),
      );
      final hits = await books.search(source, key, page: 2);
      expect(hits.single.name, 'sample');
      final (mime, payload) = requests.single;
      requests.clear();
      expect(mime, type);
      return payload;
    }

    const form = 'application/x-www-form-urlencoded';
    const json = 'application/json';
    expect(
      await submit("{{'q='+key+'&p='+page}}", 'a b{{page}}', form),
      'q=a+b%7B%7Bpage%7D%7D&p=2',
    );
    expect(
      await submit('q={{key.slice(1)}}&p={{page}}', 'xA&B=1', form),
      'q=A%26B%3D1&p=2',
    );
    const keyword = '书"&{{page}}';
    expect(
      jsonDecode(await submit('{{JSON.stringify([key,page])}}', keyword, json)),
      [keyword, 2],
    );
    const body =
        '{"p":{{page-1}},"s":"{{page-1}}","next":{{page>1}},"q":"{{key}}"}';
    expect(jsonDecode(await submit(body, keyword, json)), {
      'p': 1,
      's': '1',
      'next': true,
      'q': keyword,
    });
  });

  test('回显服务逐字节核对 GBK、UTF-8、escape、Big5 和 GB18030 表单及独立 JSON 请求体', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final client = LegadoHttpClient();
    addTearDown(client.close);
    final root = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final bytes = await request.fold<List<int>>(
        [],
        (all, part) => all..addAll(part),
      );
      request.response.write(
        jsonEncode({
          'bytes': bytes,
          'type': request.headers.contentType?.mimeType,
          'charset': request.headers.contentType?.charset,
        }),
      );
      await request.response.close();
    });
    Future<void> check({
      required String charset,
      required Object body,
      required String key,
      required List<int> expected,
      String? type,
    }) async {
      final options = jsonEncode({
        'method': 'POST',
        'charset': charset,
        'body': body,
        if (type != null) 'headers': {'content-type': type},
      });
      final spec = LegadoHttpClient.buildRequestSpec(
        '/echo,$options',
        baseUrl: root,
        key: key,
      );
      final response = await client.send(spec);
      final echoed = jsonDecode(response.body);
      expect(echoed['bytes'], expected, reason: '$charset $body');
      final mediaType = ContentType.parse(
        type ?? 'application/x-www-form-urlencoded',
      );
      expect(echoed['type'], mediaType.mimeType);
      expect(echoed['charset'], mediaType.charset);
    }

    await check(
      charset: 'GBK',
      body: 'category=科 幻&q={{key}}&a=%20',
      key: 'A B',
      expected: ascii.encode('category=%BF%C6+%BB%C3&q=A+B&a=%2520'),
    );
    await check(
      charset: 'gb2312',
      body: '类=科幻&q={{key}}',
      key: '书+&',
      expected: ascii.encode('%C0%E0=%BF%C6%BB%C3&q=%CA%E9%2B%26'),
    );
    await check(
      charset: 'Big5',
      body: '類型=小 說&q={{key}}',
      key: '書+😀&十',
      expected: ascii.encode(
        '%C3%FE%AB%AC=%A4%70+%BB%A1&q=%AE%D1%2B%3F%26%A4%51',
      ),
    );
    await check(
      charset: 'GB18030',
      body: '类别=㐀&q={{key}}',
      key: '书 𠮷+😀',
      expected: ascii.encode(
        '%C0%E0%B1%F0=%81%39%EE%39&q=%CA%E9+%95%34%B2%35%2B%94%39%FC%36',
      ),
    );
    await check(
      charset: 'gb18030',
      type: 'text/plain; charset=Big5',
      body: 'q={{key}}',
      key: '小說',
      expected: [0x71, 0x3d, 0xa4, 0x70, 0xbb, 0xa1],
    );
    await check(
      charset: '',
      type: 'text/plain; charset=GB18030',
      body: '{{key}}',
      key: '𠮷',
      expected: [0x95, 0x34, 0xb2, 0x35],
    );
    await check(
      charset: '',
      body: '类=书 名&key={{key}}&q=%2F',
      key: 'A+B',
      expected: ascii.encode('%E7%B1%BB=%E4%B9%A6+%E5%90%8D&key=A%2BB&q=%2F'),
    );
    await check(
      charset: 'escape',
      body: '题=书 名&q={{key}}',
      key: 'a+文😀',
      expected: ascii.encode('%u9898=%u4e66%20%u540d&q=a%2b%u6587%ud83d%ude00'),
    );
    await check(
      charset: 'gbk',
      body: {'q': '{{key}}', 'page': 3},
      key: '书"&',
      type: 'application/json',
      expected: utf8.encode(jsonEncode({'q': '书"&', 'page': 3})),
    );
    await check(
      charset: '',
      body: '书名={{key}}',
      key: 'a+b',
      type: 'text/plain',
      expected: utf8.encode('书名=a+b'),
    );
  });

  test('Big5 与 GB18030 按响应头、HTML 声明和显式字符集解码', () {
    expect(
      LegadoHttpClient.decodeResponseBytes(
        Uint8List.fromList([0xa4, 0x70, 0xbb, 0xa1]),
        contentType: 'text/html; charset = "Big5"',
      ),
      '小說',
    );
    expect(
      LegadoHttpClient.decodeResponseBytes(
        Uint8List.fromList([
          ...ascii.encode('<meta charset="GB18030">'),
          0x81,
          0x39,
          0xee,
          0x39,
          0x95,
          0x34,
          0xb2,
          0x35,
        ]),
      ),
      '<meta charset="GB18030">㐀𠮷',
    );
    expect(
      LegadoHttpClient.decodeResponseBytes(
        Uint8List.fromList([0x94, 0x39, 0xfc, 0x36]),
        charsetHint: 'GB18030',
        contentType: 'text/plain; charset=utf-8',
      ),
      '😀',
    );
  });

  test('请求 GB18030 时，服务端声明的 UTF-8 响应和 Big5 响应优先', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final client = LegadoHttpClient();
    addTearDown(client.close);
    final root = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final (type, bytes) = switch (request.uri.path) {
        '/utf8' => ('text/html; charset=utf-8', utf8.encode('小说')),
        '/meta' => ('text/html', utf8.encode('<meta charset="utf-8">小说')),
        '/big5' => ('text/html; charset=big5', [0xa4, 0x70, 0xbb, 0xa1]),
        _ => ('text/plain', [0x95, 0x34, 0xb2, 0x35]),
      };
      request.response.headers.set('content-type', type);
      request.response.add(bytes);
      await request.response.close();
    });
    Future<String> fetch(String path) async {
      final response = await client.send(
        LegadoRequestSpec(url: '$root/$path', charsetName: 'gb18030'),
      );
      return response.body;
    }

    // E5 B0 8F E8 AF B4 is also a valid GB18030 byte sequence.
    expect(await fetch('utf8'), '小说');
    expect(await fetch('meta'), '<meta charset="utf-8">小说');
    expect(await fetch('big5'), '小說');
    expect(await fetch('unlabelled'), '𠮷');
  });

  Future<void> checkRequestLine(String rule, String key, String path) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final client = LegadoHttpClient();
    addTearDown(client.close);
    final root = 'http://127.0.0.1:${server.port}';
    final spec = LegadoHttpClient.buildRequestSpec(
      rule,
      baseUrl: root,
      key: key,
    );
    expect(spec.url, '$root$path');
    final pending = client.send(spec);
    final socket = await server.first.timeout(const Duration(seconds: 5));
    addTearDown(socket.destroy);
    final header = StringBuffer();
    await for (final data in socket) {
      header.write(ascii.decode(data));
      if (!header.toString().contains('\r\n\r\n')) continue;
      socket.write(
        'HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 2\r\n\r\nok',
      );
      await socket.flush();
      await socket.close();
      break;
    }
    expect((await pending).body, 'ok');
    expect(header.toString().split('\r\n').first, 'GET $path HTTP/1.1');
  }

  test('GET 的 escape 参数在原始 HTTP 请求行中保留小写 %u 和转义分隔符', () async {
    await checkRequestLine(
      '/search?类型=科 幻&q={{key}}&flag&empty=,{"charset":"escape"}',
      '书+&%u4e66',
      '/search?%u7c7b%u578b=%u79d1%20%u5e7b&q=%u4e66%2b%26%25u4e66&flag&empty=',
    );
  });

  test('Big5 和 GB18030 的原始 GET 请求行保留多字节中的 ASCII 尾字节', () async {
    await checkRequestLine(
      '/search?類型=小說&q={{key}}&pre=%2F,{"charset":"Big5"}',
      '書 十+&',
      '/search?%C3%FE%AB%AC=%A4%70%BB%A1&q=%AE%D1%20%A4%51%2B%26&pre=%2F',
    );
    await checkRequestLine(
      '/search?类别=㐀&q={{key}},{"charset":"gb18030"}',
      '𠮷 😀',
      '/search?%C0%E0%B1%F0=%81%39%EE%39&q=%95%34%B2%35%20%94%39%FC%36',
    );
  });
}
