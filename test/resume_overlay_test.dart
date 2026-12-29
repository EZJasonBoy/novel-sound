import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/resume_settings.dart';
import 'package:fqapp/widgets/home/home_reading_row.dart';
import 'package:fqapp/widgets/home/resume_card.dart';
import 'package:fqapp/widgets/home/resume_overlay.dart';

final _now = ReadingNow(
  item: MediaItem(
    id: 'resume-test',
    title: '测试小说',
    cover: '',
    author: '作者',
    badge: '',
    ep: '',
    kind: 'book',
  ),
  verb: '继续阅读',
  detail: '读到 第一章',
  progress: .3,
);

Widget _app({
  ResumeOptions options = const ResumeOptions(),
  bool active = true,
  ReadingNow? now,
  bool empty = false,
  VoidCallback? onOpen,
  GlobalKey<NavigatorState>? navigatorKey,
}) => MaterialApp(
  navigatorKey: navigatorKey,
  home: Scaffold(
    body: ResumeOverlay(
      now: empty ? null : now ?? _now,
      active: active,
      options: options,
      onOpen: onOpen ?? () {},
      bottomInset: 60,
      child: ListView(
        children: List.generate(
          40,
          (i) => SizedBox(height: 60, child: Text('row $i')),
        ),
      ),
    ),
  ),
);

void main() {
  setUp(ResumeOverlay.resetForTest);

  testWidgets('waits for a reading record and places card above navigation', (
    tester,
  ) async {
    await tester.pumpWidget(_app(empty: true));
    expect(find.byType(ResumeCard), findsNothing);
    await tester.pumpWidget(_app());
    expect(find.byType(ResumeCard), findsOneWidget);
    await tester.pumpAndSettle();
    final card = tester.getRect(find.byType(ResumeCard));
    expect(card.bottom, tester.getSize(find.byType(Scaffold)).height - 70);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('expires once and does not reappear after remount', (
    tester,
  ) async {
    await tester.pumpWidget(_app(options: const ResumeOptions(seconds: 1)));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ResumeCard), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app());
    expect(find.byType(ResumeCard), findsNothing);
  });

  testWidgets('timeout can leave a permanent draggable bookmark', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(options: const ResumeOptions(seconds: 1, keepBookmark: true)),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(
      tester.widget<ResumeCard>(find.byType(ResumeCard)).style,
      ResumeStyle.bookmark,
    );
    await tester.pumpAndSettle();
    final before = tester.getTopLeft(find.byType(ResumeCard));
    await tester.drag(
      find.byKey(const ValueKey('resume-overlay-gesture')),
      const Offset(-650, -100),
    );
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(find.byType(ResumeCard));
    expect(after.dx, 12);
    expect(after.dy, lessThan(before.dy));
    await tester.pump(const Duration(seconds: 20));
    expect(find.byType(ResumeCard), findsOneWidget);
  });

  testWidgets('user scroll retires card while bookmark style remains', (
    tester,
  ) async {
    await tester.pumpWidget(_app(options: const ResumeOptions(seconds: 0)));
    await tester.drag(find.byType(ListView), const Offset(0, -150));
    await tester.pumpAndSettle();
    expect(find.byType(ResumeCard), findsNothing);
    await tester.pumpWidget(
      _app(options: const ResumeOptions(style: ResumeStyle.bookmark)),
    );
    await tester.drag(find.byType(ListView), const Offset(0, -150));
    await tester.pumpAndSettle();
    expect(find.byType(ResumeCard), findsOneWidget);
  });

  testWidgets('style changes apply immediately and off can be enabled again', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpWidget(
      _app(options: const ResumeOptions(style: ResumeStyle.capsule)),
    );
    expect(
      tester.widget<ResumeCard>(find.byType(ResumeCard)).style,
      ResumeStyle.capsule,
    );
    await tester.pumpWidget(
      _app(options: const ResumeOptions(style: ResumeStyle.off)),
    );
    expect(find.byType(ResumeCard), findsNothing);
    await tester.pumpWidget(_app());
    expect(find.byType(ResumeCard), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('opening dismisses before navigation callback', (tester) async {
    var opened = 0;
    await tester.pumpWidget(_app(onOpen: () => opened++));
    tester.widget<ResumeCard>(find.byType(ResumeCard)).onOpen();
    await tester.pump();
    expect(opened, 1);
    expect(find.byType(ResumeCard), findsNothing);
  });

  testWidgets('covered route never shows again after returning', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(_app(navigatorKey: navigator));
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('detail')),
      ),
    );
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ResumeCard), findsNothing);
  });

  testWidgets('downward swipe closes card', (tester) async {
    await tester.pumpWidget(_app());
    await tester.drag(
      find.byKey(const ValueKey('resume-overlay-gesture')),
      const Offset(0, 60),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ResumeCard), findsNothing);
  });
  testWidgets('repeat option permits another home visit', (tester) async {
    const options = ResumeOptions(seconds: 0, oncePerLaunch: false);
    await tester.pumpWidget(_app(options: options));
    await tester.pumpWidget(_app(options: options, active: false));
    expect(find.byType(ResumeCard), findsNothing);
    await tester.pumpWidget(_app(options: options));
    expect(find.byType(ResumeCard), findsOneWidget);
  });

  testWidgets('settings changed while inactive apply on returning', (
    tester,
  ) async {
    const old = ResumeOptions(style: ResumeStyle.capsule);
    await tester.pumpWidget(_app(options: old));
    await tester.pumpWidget(_app(options: old, active: false));
    await tester.pumpWidget(
      _app(
        active: false,
        options: const ResumeOptions(style: ResumeStyle.tinted, seconds: 0),
      ),
    );
    await tester.pumpWidget(
      _app(options: const ResumeOptions(style: ResumeStyle.tinted, seconds: 0)),
    );
    expect(
      tester.widget<ResumeCard>(find.byType(ResumeCard)).style,
      ResumeStyle.tinted,
    );
    await tester.pump(const Duration(seconds: 10));
    expect(find.byType(ResumeCard), findsOneWidget);
  });

  testWidgets('zero seconds and disabled scroll preserve card', (tester) async {
    await tester.pumpWidget(
      _app(options: const ResumeOptions(seconds: 0, hideOnScroll: false)),
    );
    await tester.drag(find.byType(ListView), const Offset(0, -150));
    await tester.pump(const Duration(seconds: 30));
    expect(find.byType(ResumeCard), findsOneWidget);
  });
}
