// Adapted from Legado NG 18f1160b ReadAloudPlayerControls.
// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:material_ui/material_ui.dart';

import '../widgets/app_motion.dart';
import '../widgets/wenku/wenku_glass.dart' show LiquidGlass;

/// Only the material changes when optics are disabled. Keep the same hit
/// targets and text bounds during theme, motion and accessibility changes.
class ReadAloudPlayerPanel extends StatelessWidget {
  const ReadAloudPlayerPanel({
    super.key,
    required this.child,
    required this.eink,
    required this.liquid,
    this.subtitle = false,
    this.plain = false,
  });

  final Widget child;
  final bool subtitle, plain, eink, liquid;

  @override
  Widget build(BuildContext context) {
    if (plain) return Material(type: MaterialType.transparency, child: child);
    final radius = subtitle ? 15.0 : 19.0;
    final rounded = BorderRadius.circular(radius);
    final contrast = MediaQuery.highContrastOf(context);
    final optics = liquid && !contrast && !eink && AppMotion.enabled(context);
    final content = Material(type: MaterialType.transparency, child: child);
    if (eink || contrast) {
      return Material(
        color: eink ? Colors.white : const Color(0xff0b1726),
        shape: RoundedRectangleBorder(
          borderRadius: rounded,
          side: BorderSide(color: eink ? Colors.black : Colors.white),
        ),
        clipBehavior: Clip.antiAlias,
        child: content,
      );
    }
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: rounded,
        border: Border.all(color: const Color(0x12bee3ff), width: .5),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: subtitle
              ? const [Color(0x8f183b63), Color(0x91041739)]
              : const [Color(0x4f4376a6), Color(0x660a2543)],
        ),
      ),
      child: optics
          ? CustomPaint(
              foregroundPainter: ReadAloudPanelHighlightPainter(radius),
              child: content,
            )
          : content,
    );
    if (!optics) {
      return ClipRRect(
        borderRadius: rounded,
        child: ColoredBox(color: const Color(0xff122337), child: surface),
      );
    }
    return LiquidGlass(
      key: ValueKey(subtitle ? 'ng-subtitle-glass' : 'ng-transport-glass'),
      radius: radius,
      blur: subtitle ? 15 : 14,
      saturation: subtitle ? 1.15 : 1.30,
      tintColor: const Color(0xff102844),
      tintOpacity: .18,
      shadowStrength: 0,
      preserveOptics: true,
      child: surface,
    );
  }
}

/// NG panels keep their clear foreground above the refracted material.
class ReadAloudPanelHighlightPainter extends CustomPainter {
  const ReadAloudPanelHighlightPainter(this.radius);

  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final edge = RRect.fromRectAndRadius(
      bounds.deflate(.325),
      Radius.circular(radius),
    );
    canvas.drawRRect(
      edge,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .65
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0x50d5f4ff), Color(0x0ad5f4ff), Color(0x00d5f4ff)],
          stops: [0, .48, 1],
        ).createShader(bounds),
    );
  }

  @override
  bool shouldRepaint(ReadAloudPanelHighlightPainter oldDelegate) =>
      oldDelegate.radius != radius;
}

class ReadAloudPlayButtonSurface extends StatelessWidget {
  const ReadAloudPlayButtonSurface({
    super.key,
    required this.compact,
    required this.eink,
    required this.child,
  });
  final bool compact, eink;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final size = compact ? 43.0 : 48.0;
    final contrast = MediaQuery.highContrastOf(context);
    return Stack(
      alignment: Alignment.center,
      fit: StackFit.expand,
      children: [
        Center(
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: eink
                  ? Colors.black
                  : contrast
                  ? Colors.white
                  : null,
              gradient: eink || contrast
                  ? null
                  : const RadialGradient(
                      center: Alignment(-.25, -.9),
                      radius: 1,
                      colors: [
                        Colors.white,
                        Color(0xffdff8ff),
                        Color(0xffafe6ff),
                      ],
                    ),
              boxShadow: eink || contrast || !AppMotion.enabled(context)
                  ? null
                  : const [BoxShadow(color: Color(0x5567d8ff), blurRadius: 18)],
            ),
          ),
        ),
        child,
      ],
    );
  }
}
