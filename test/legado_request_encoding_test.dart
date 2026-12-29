import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_http_client.dart';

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

  test('回显服务逐字节核对 GBK、UTF-8、escape 表单及独立 JSON 请求体', () async {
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
      expect(echoed['type'], type ?? 'application/x-www-form-urlencoded');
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

  test('GET 的 escape 参数在原始 HTTP 请求行中保留小写 %u 和转义分隔符', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final client = LegadoHttpClient();
    addTearDown(client.close);
    final root = 'http://127.0.0.1:${server.port}';
    final spec = LegadoHttpClient.buildRequestSpec(
      '/search?类型=科 幻&q={{key}}&flag&empty=,{"charset":"escape"}',
      baseUrl: root,
      key: '书+&%u4e66',
    );
    const path =
        '/search?%u7c7b%u578b=%u79d1%20%u5e7b&q=%u4e66%2b%26%25u4e66&flag&empty=';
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
  });
}
