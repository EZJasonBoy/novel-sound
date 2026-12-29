import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';

const _source = LegadoBookSource(
  bookSourceUrl: 'https://host-api.example.test',
  bookSourceName: '脚本宿主',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LegadoBookService api;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
    api = LegadoBookService();
  });
  tearDown(() {
    LegadoSourceStore.instance.resetForTest();
    api.close();
  });
  Future<dynamic> run(String code, [LegadoBookSource source = _source]) =>
      api.jsEngine.eval(
        code,
        LegadoJsContext(source: source, baseUrl: source.bookSourceUrl),
      );
  test('繁简转换复用阅读器字典，内联函数可同步返回', () async {
    expect(await run("java.t2s('繁體書')"), '繁体书');
    expect(
      await run(
        "toT('简体书')",
        _source.copyWith(jsLib: 'function toT(text){return java.s2t(text);}'),
      ),
      '簡體書',
    );
  });
  test('字节数组使用 Java 有符号表示，显式字符集按传入名称解码', () async {
    expect(await run('java.base64Decode("ytU=", "GBK")'), '收');
    expect(
      await run('java.base64DecodeToByteArray("AP9/").join(",")'),
      '0,-1,127',
    );
    expect(await run('java.base64DecodeToByteArray("  ") == null'), isTrue);
    expect(
      await run('java.hexDecodeToByteArray("007F80FF").join(",")'),
      '0,127,-128,-1',
    );
    expect(await run('java.base64Encode("a", 3)'), 'YQ');
    expect(await run('java.base64Encode("a", 4)'), 'YQ==\r\n');
    expect(await run('java.base64Encode("a")'), 'YQ==');
    expect(await run('java.base64Decode("w6k=",2)'), 'é');
  });
  test('WebView UA 只在脚本使用时读取，读取来自平台通道', () async {
    const channel = MethodChannel('test/legado-ua');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    LegadoWebViewClient.debugNativeChannel = channel;
    addTearDown(() {
      LegadoWebViewClient.debugNativeChannel = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'defaultUserAgent');
      calls++;
      return 'Mock WebView 123';
    });
    expect(await run("java.get('x')"), '');
    expect(calls, 0);
    expect(await run('java.getWebViewUA()'), 'Mock WebView 123');
    expect(calls, 1);
  });
}
