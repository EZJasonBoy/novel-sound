import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_player_panel.dart';
import 'package:fqapp/widgets/wenku/src/easy_glass.dart';
import 'package:fqapp/widgets/wenku/wenku_glass.dart' show LiquidGlass;
import 'package:liquid_glass_easy/liquid_glass_easy.dart' show LiquidGlassLens;
import 'package:material_ui/material_ui.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(
    body: Center(child: SizedBox(width: 240, height: 100, child: child)),
  ),
);

void main() {
  for (final subtitle in [false, true]) {
    testWidgets(
      'NG ${subtitle ? 'subtitle' : 'transport'} saturates its lens',
      (tester) async {
        await tester.pumpWidget(
          _host(
            ReadAloudPlayerPanel(
              eink: false,
              liquid: true,
              subtitle: subtitle,
              child: const Text('清晰前景'),
            ),
          ),
        );
        final saturation = subtitle ? 1.15 : 1.30;
        expect(
          tester.widget<LiquidGlass>(find.byType(LiquidGlass)).saturation,
          saturation,
        );
        expect(
          tester
              .widget<EasyGlassSurface>(find.byType(EasyGlassSurface))
              .saturation,
          saturation,
        );
        final lens = tester.widget<LiquidGlassLens>(
          find.byType(LiquidGlassLens),
        );
        expect(lens.style.saturation, saturation);
        expect(lens.physicalOptics, isTrue);
        expect(lens.child, isNull);
        expect(find.text('清晰前景'), findsOneWidget);
        expect(find.byType(ColorFiltered), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('shared glass keeps the existing neutral saturation default', (
    tester,
  ) async {
    await tester.pumpWidget(_host(const LiquidGlass(child: Text('默认玻璃'))));
    expect(tester.widget<LiquidGlass>(find.byType(LiquidGlass)).saturation, 1);
    expect(
      tester.widget<EasyGlassSurface>(find.byType(EasyGlassSurface)).saturation,
      1,
    );
    expect(
      tester
          .widget<LiquidGlassLens>(find.byType(LiquidGlassLens))
          .style
          .saturation,
      1,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
