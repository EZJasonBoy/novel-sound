import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/widgets/detail/detail_reviews_sheet.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/appearance_preferences.dart';
import 'package:fqapp/widgets/eink_scroll_area.dart';

void main() {
  final prefs = AppearancePreferences.instance;
  late SharedPreferences sp;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sp = await SharedPreferences.getInstance();
    prefs.load(sp);
    einkModeNotifier.value = true;
  });
  tearDown(() => einkModeNotifier.value = false);

  Widget page(ScrollController controller, {int count = 40}) => MaterialApp(
    home: Scaffold(
      body: EinkScrollArea(
        child: ListView.builder(
          controller: controller,
          itemExtent: 50,
          itemCount: count,
          itemBuilder: (_, i) => Text('第 $i 行'),
        ),
      ),
    ),
  );

  testWidgets('仅在墨水屏开启后显示，滚动保留上下文并钳制在列表边界', (t) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await t.pumpWidget(page(controller));
    await t.pumpAndSettle();
    final open = find.bySemanticsLabel('展开滚动按钮');
    expect(open, findsNothing);
    await prefs.setEinkScroll(true);
    await t.pumpAndSettle();
    await t.tap(open);
    await t.pump();
    final down = find.bySemanticsLabel('向下滚动');
    await t.tap(down);
    expect(controller.offset, controller.position.viewportDimension * .85);
    await t.pump();
    await t.tap(find.bySemanticsLabel('向上滚动'));
    expect(controller.offset, 0);
    for (var i = 0; i < 4; i++) {
      await t.pump();
      await t.tap(down);
    }
    expect(controller.offset, controller.position.maxScrollExtent);
    await t.tap(find.bySemanticsLabel('收起滚动按钮'));
    await t.pump();
    expect(open, findsOneWidget);
    einkModeNotifier.value = false;
    await t.pump();
    expect(open, findsNothing);
    expect(prefs.einkScroll, isTrue);
  });

  testWidgets('短列表隐藏，拖动后贴边并记住相对高度', (t) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await prefs.setEinkScroll(true);
    await t.pumpWidget(page(controller, count: 1));
    await t.pumpAndSettle();
    final open = find.bySemanticsLabel('展开滚动按钮');
    expect(open, findsNothing);
    await t.pumpWidget(page(controller));
    await t.pumpAndSettle();
    await t.drag(open, const Offset(-600, -150));
    await t.pumpAndSettle();
    expect(t.getTopLeft(open).dx, 8);
    final restored = AppearancePreferences()..load(sp);
    expect(restored.einkScrollLeft, isTrue);
    expect(restored.einkScrollY, lessThan(.5));
    restored.dispose();
  });

  testWidgets('书评浮层只移动自己的列表，展开不遮住正文或改变换行', (t) async {
    await prefs.setEinkScroll(true);
    final background = ScrollController();
    addTearDown(background.dispose);
    await t.pumpWidget(page(background));
    await t.pumpAndSettle();
    showDetailReviewsSheet(
      t.element(find.byType(Scaffold)),
      bookId: 'book',
      title: '书名',
      initialComments: BookCommentPage(
        comments: List.generate(
          20,
          (i) => BookComment(id: '$i', userName: '读者', text: '书评内容第 $i 行'),
        ),
      ),
    );
    await t.pumpAndSettle();
    Finder inside(Finder f) =>
        find.descendant(of: find.byType(DetailReviewsSheet), matching: f);
    final list = inside(find.byType(ListView));
    final before = t.getRect(list);
    await t.tap(inside(find.bySemanticsLabel('展开滚动按钮')));
    await t.pumpAndSettle();
    final down = inside(find.bySemanticsLabel('向下滚动'));
    expect(t.getRect(list), before);
    expect(t.getRect(down).left, greaterThanOrEqualTo(before.right - 8));
    await t.tap(down);
    await t.pumpAndSettle();
    expect(t.widget<ListView>(list).controller!.offset, greaterThan(0));
    expect(background.offset, 0);
  });
}
