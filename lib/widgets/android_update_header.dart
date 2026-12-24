import 'package:material_ui/material_ui.dart';

/// The version and download size remain readable even when there's no room
/// for the decorative illustration (large text or narrow split screen).
class AndroidUpdateHeader extends StatelessWidget {
  const AndroidUpdateHeader({required this.title, this.subtitle, super.key});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(.65, -1),
          radius: 1,
          colors: [
            colors.primary.withValues(alpha: 0.16),
            colors.primary.withValues(alpha: 0),
          ],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context);
          final illustrate = constraints.maxWidth >= scale.scale(148) + 144;
          return Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        namesRoute: true,
                        child: Text(
                          title,
                          style: theme.textTheme.titleLarge?.copyWith(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          subtitle!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (illustrate)
                  CustomPaint(
                    size: const Size(104, 76),
                    painter: _PaperPlane(colors.primary),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PaperPlane extends CustomPainter {
  const _PaperPlane(this.accent);
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final trail = Path()
      ..moveTo(2, 54)
      ..cubicTo(14, 70, 37, 73, 37, 57)
      ..cubicTo(37, 45, 17, 50, 25, 62)
      ..quadraticBezierTo(36, 77, 60, 45);
    ink
      ..color = accent.withValues(alpha: 0.65)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final curve = trail.computeMetrics().first;
    for (var d = 0.0; d < curve.length; d += 7) {
      canvas.drawPath(curve.extractPath(d, d + 3), ink);
    }

    ink.style = PaintingStyle.fill;
    void facet(Color color, List<Offset> points) {
      canvas.drawPath(Path()..addPolygon(points, true), ink..color = color);
    }

    const tip = Offset(92, 6);
    const fold = Offset(52, 39);
    const crease = Offset(58, 42);
    const tail = Offset(54, 56);
    facet(Color.lerp(accent, Colors.black, .23)!, [fold, tip, tail]);
    facet(Color.lerp(accent, Colors.white, .36)!, [
      const Offset(29, 29),
      tip,
      fold,
    ]);
    facet(Color.lerp(accent, Colors.white, .66)!, [
      crease,
      tail,
      const Offset(66, 47),
    ]);
    facet(accent, [tip, crease, const Offset(79, 55)]);

    void sparkle(double x, double y, double r) {
      canvas.drawPath(
        Path()
          ..moveTo(x, y - r)
          ..quadraticBezierTo(x, y, x + r, y)
          ..quadraticBezierTo(x, y, x, y + r)
          ..quadraticBezierTo(x, y, x - r, y)
          ..quadraticBezierTo(x, y, x, y - r),
        ink..color = accent.withValues(alpha: .72),
      );
    }

    sparkle(23, 15, 7);
    sparkle(92, 51, 4);
    canvas.drawCircle(const Offset(10, 33), 2, ink);
    canvas.drawCircle(const Offset(69, 65), 1.5, ink);
  }

  @override
  bool shouldRepaint(_PaperPlane oldDelegate) => oldDelegate.accent != accent;
}
