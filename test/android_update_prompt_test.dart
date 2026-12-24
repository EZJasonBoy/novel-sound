import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/android_update_check.dart';
import 'package:fqapp/services/app_update_models.dart';
import 'package:fqapp/widgets/android_update_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

AndroidUpdateResult available(String digest) => AndroidUpdateResult(
  UpdateStatus.available,
  target: '1.0.209',
  apk: AndroidApk(
    direct: 'https://example.invalid/app.apk',
    digest: digest,
    bytes: 1024,
    version: '1.0.209',
    code: 225,
    abi: 'arm64-v8a',
  ),
);

class _Check extends AndroidUpdateCheck {
  _Check({super.channel = 'release'});
  final calls = <(bool, bool)>[];
  Future<AndroidUpdateResult> next = Future.value(available('a' * 64));

  @override
  Future<AndroidUpdateResult> check(bool preview, {bool direct = false}) {
    calls.add((preview, direct));
    return next;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> home(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
  }

  testWidgets('启动检查只请求一次，稍后仍会提示，忽略只对当前渠道和安装包生效', (tester) async {
    await home(tester);
    BuildContext context() => tester.element(find.byType(Scaffold));
    final check = _Check(channel: 'preview');
    Future<void> open({bool startup = true}) async {
      unawaited(showAndroidUpdate(context(), check: check, startup: startup));
      await tester.pumpAndSettle();
    }

    await open();
    expect(check.calls, [(true, true)]);
    expect(find.text('下载 APK'), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    await open();
    await tester.tap(find.text('忽略此版本'));
    await tester.pumpAndSettle();
    await open();
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    await open(startup: false);
    expect(find.text('下载 APK'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    check.next = Future.value(available('b' * 64));
    await open();
    expect(find.text('下载 APK'), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    final stable = _Check();
    unawaited(showAndroidUpdate(context(), check: stable, startup: true));
    await tester.pumpAndSettle();
    expect(stable.calls, [(false, true)]);
    expect(find.text('下载 APK'), findsOneWidget);
  });

  testWidgets('关闭自动检查后启动不联网，手动检查仍可用', (tester) async {
    await home(tester);
    BuildContext context() => tester.element(find.byType(Scaffold));
    final check = _Check();
    unawaited(showAndroidUpdate(context(), check: check));
    await tester.pumpAndSettle();
    await tester.tap(find.text('启动时检查更新'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await showAndroidUpdate(context(), check: check, startup: true);
    expect(check.calls, [(false, false)]);
    unawaited(showAndroidUpdate(context(), check: check));
    await tester.pumpAndSettle();
    expect(check.calls, [(false, false), (false, false)]);
    expect(find.text('下载 APK'), findsOneWidget);
  });

  testWidgets('启动时检查失败、限流、未验证或无可下载更新时保持静默', (tester) async {
    await home(tester);
    BuildContext context() => tester.element(find.byType(Scaffold));
    final check = _Check();
    for (final status in UpdateStatus.values) {
      check.next = Future.value(AndroidUpdateResult(status));
      unawaited(showAndroidUpdate(context(), check: check, startup: true));
      await tester.pumpAndSettle();
      expect(find.byType(AndroidUpdateDialog), findsNothing);
    }
    expect(check.calls.length, UpdateStatus.values.length);
  });

  testWidgets('切到后台或切换渠道时丢弃正在查询的结果', (tester) async {
    await home(tester);
    for (final background in [true, false]) {
      final pending = Completer<AndroidUpdateResult>();
      final check = _Check()..next = pending.future;
      unawaited(
        showAndroidUpdate(
          tester.element(find.byType(Scaffold)),
          check: check,
          startup: true,
        ),
      );
      await tester.pump();
      expect(check.calls, [(false, true)]);
      if (background) {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
      } else {
        await (await SharedPreferences.getInstance()).setBool(
          'android_update_preview',
          true,
        );
      }
      pending.complete(available('a' * 64));
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byType(AndroidUpdateDialog), findsNothing);
    }
  });

  testWidgets('检查期间进入阅读页，返回结果不会覆盖当前页面', (tester) async {
    await home(tester);
    BuildContext context() => tester.element(find.byType(Scaffold));
    final pending = Completer<AndroidUpdateResult>();
    final check = _Check()..next = pending.future;
    unawaited(showAndroidUpdate(context(), check: check, startup: true));
    await tester.pump();
    expect(check.calls, [(false, true)]);
    unawaited(
      Navigator.of(
        context(),
      ).push<void>(MaterialPageRoute(builder: (_) => const Text('阅读中'))),
    );
    await tester.pumpAndSettle();
    pending.complete(available('a' * 64));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    expect(find.text('阅读中'), findsOneWidget);
  });
}
