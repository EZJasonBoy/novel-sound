import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/appearance_preferences.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/system_theme_font.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppearancePreferences prefs;
  late SharedPreferences storage;
  late Completer<Uint8List?> request;
  int calls = 0;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = await SharedPreferences.getInstance();
    prefs = AppearancePreferences();
    calls = 0;
    PlatformChannels.invoke = (channel, method, args) async {
      expect(channel, 'fqapp/system_font');
      expect(method, 'load');
      calls++;
      return request.future;
    };
  });
  tearDown(() {
    prefs.dispose();
    PlatformChannels.invoke = null;
  });

  String? current() =>
      prefs.applyFont(ThemeData()).textTheme.bodyLarge?.fontFamily;

  testWidgets('默认保留主题包字体，选择系统后才在帧后读取，异步完成不覆盖新选择', (tester) async {
    request = Completer<Uint8List?>();
    final font = await tester.runAsync(
      () => rootBundle.load('assets/fonts/RobotoMono-Medium.ttf'),
    );
    prefs.load(storage);
    final theme = ThemeData(fontFamily: 'PackageFamily');
    expect(prefs.applyFont(theme), same(theme));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(calls, 0);
    await prefs.setFont('system');
    expect(calls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(calls, 1);
    expect(current(), 'Roboto');
    await prefs.setFont('serif');
    request.complete(Uint8List.sublistView(font!));
    await tester.pumpAndSettle();
    expect(current(), 'serif');
    await prefs.setFont('system');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(current(), SystemThemeFont.familyName);
    expect(calls, 1);
    // Engine font-change notifications arrive on the platform event loop.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  });

  testWidgets('已保存系统字体首帧后加载，损坏数据回退', (tester) async {
    request = Completer<Uint8List?>();
    await storage.setString('appearance_font', 'system');
    prefs.load(storage);
    expect(calls, 0);
    request.complete(Uint8List(32));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(calls, 1);
    expect(current(), 'Roboto');
  });

  testWidgets('原生插件不可用时保留原有系统映射', (tester) async {
    PlatformChannels.invoke = (_, _, _) async => throw MissingPluginException();
    await prefs.setFont('system');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(current(), 'Roboto');
  });

  testWidgets('超时后丢弃迟到的结果', (tester) async {
    request = Completer<Uint8List?>();
    await prefs.setFont('system');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
    expect(current(), 'Roboto');
    request.completeError(MissingPluginException());
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
