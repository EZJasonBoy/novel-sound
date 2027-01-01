import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_character_art.dart';

/// Original vector artwork. The same bust is cropped at the shoulders in
/// avatars and extended to the waist in portrait cards.
class CharacterSilhouettePainter extends CustomPainter {
  const CharacterSilhouettePainter({
    required this.gender,
    required this.role,
    required this.style,
    required this.avatar,
    required this.eink,
  });

  final CharacterArtGender gender;
  final CharacterArtRole role;
  final CharacterSilhouetteStyle style;
  final bool avatar, eink;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final neutral =
        role == CharacterArtRole.neutral ||
        gender == CharacterArtGender.unknown;
    final female = !neutral && gender == CharacterArtGender.female;
    final lead = role == CharacterArtRole.lead;
    final ancient = !neutral && style == CharacterSilhouetteStyle.ancient;
    final fantasy = !neutral && style == CharacterSilhouetteStyle.fantasy;
    final modern = !neutral && style == CharacterSilhouetteStyle.modern;
    final paper = eink
        ? Colors.white
        : neutral
        ? const Color(0xffe3e8f1)
        : female
        ? const Color(0xfff7dde0)
        : const Color(0xffd6e6fa);
    final ink = eink
        ? Colors.black
        : neutral
        ? const Color(0xff647087)
        : female
        ? const Color(0xff75495f)
        : const Color(0xff364f76);
    final shade = eink ? ink : Color.lerp(ink, paper, .17)!;
    final paint = Paint();
    void fill(Path path, [Color? color]) =>
        canvas.drawPath(path, paint..color = color ?? ink);
    void circle(double x, double y, double radius, [Color? color]) =>
        canvas.drawCircle(Offset(x, y), radius, paint..color = color ?? ink);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = eink ? 1.4 : .95
      ..color = eink ? paper : Color.lerp(ink, paper, .72)!;
    void stroke(Path path) => canvas.drawPath(path, line);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, paint..color = paper);
    final scale = math.max(size.width / (avatar ? 78 : 100), size.height / 150);
    canvas.translate(size.width / 2, 0);
    canvas.scale(scale);
    canvas.translate(-50, 0);
    if (!lead && !neutral) {
      canvas.translate(100, 3);
      canvas.scale(-1, 1);
    }
    // Back hair, ribbons and hairpins behind the jaw.
    if (ancient || (female && lead)) {
      fill(
        Path()
          ..moveTo(32, 35)
          ..cubicTo(26, 65, 42, 73, 6, 93)
          ..quadraticBezierTo(25, 91, 31, 81)
          ..lineTo(28, 110)
          ..lineTo(75, 104)
          ..quadraticBezierTo(84, 120, 98, 107)
          ..cubicTo(68, 112, 79, 62, 68, 31)
          ..close(),
        shade,
      );
    }
    if (ancient) {
      circle(53, 15, lead ? 11 : 8);
      if (female) {
        circle(64, 20, 8);
        fill(
          Path()
            ..moveTo(41, 22)
            ..lineTo(79, 10)
            ..lineTo(80, 13)
            ..close(),
        );
        for (final x in [74.0, 78.0]) {
          final y = x == 74 ? 28.0 : 24.0;
          fill(
            Path()
              ..moveTo(x, 12)
              ..lineTo(x + 1, 12)
              ..lineTo(x, y)
              ..close(),
          );
          circle(x, y, 1.45);
        }
      } else {
        fill(
          Path()
            ..moveTo(40, 19)
            ..lineTo(38, 9)
            ..lineTo(52, 14)
            ..lineTo(63, 8)
            ..lineTo(62, 20)
            ..close(),
        );
      }
      stroke(
        Path()
          ..moveTo(42, 16)
          ..quadraticBezierTo(53, 13, 62, 17),
      );
    } else if (fantasy) {
      for (final side in [-1, 1]) {
        canvas.save();
        canvas.translate(50, 0);
        canvas.scale(side.toDouble(), 1);
        fill(
          Path()
            ..moveTo(9, 23)
            ..lineTo(25, 9)
            ..lineTo(23, 21)
            ..lineTo(32, 18)
            ..quadraticBezierTo(26, 32, 13, 34)
            ..close(),
        );
        canvas.restore();
      }
      if (lead) {
        fill(
          Path()
            ..moveTo(40, 19)
            ..lineTo(49, 2)
            ..lineTo(57, 21)
            ..close(),
        );
        circle(49, 14, 2, paper);
      }
    } else if (modern && female && !lead) {
      fill(
        Path()
          ..moveTo(61, 29)
          ..cubicTo(85, 9, 75, 50, 90, 54)
          ..quadraticBezierTo(70, 57, 66, 40)
          ..close(),
        shade,
      );
    }
    // Slight three-quarter turn. A narrow cut separates the jaw and collar.
    fill(
      Path()
        ..moveTo(42, 48)
        ..lineTo(60, 44)
        ..lineTo(61, 58)
        ..quadraticBezierTo(63, 63, 74, 66)
        ..lineTo(55, 106)
        ..lineTo(25, 68)
        ..quadraticBezierTo(43, 63, 42, 57)
        ..close(),
      shade,
    );
    fill(
      Path()
        ..moveTo(32, 34)
        ..cubicTo(30, 8, 72, 8, 68, 37)
        ..lineTo(65, 45)
        ..quadraticBezierTo(60, 46, 57, 50)
        ..quadraticBezierTo(50, 56, 44, 57)
        ..lineTo(37, 54)
        ..lineTo(34, 46)
        ..lineTo(30, 45)
        ..lineTo(33, 39)
        ..close(),
    );
    if (female) {
      fill(
        Path()
          ..moveTo(31, 47)
          ..cubicTo(20, 19, 43, 10, 57, 16)
          ..cubicTo(80, 19, 65, 51, 77, 62)
          ..quadraticBezierTo(61, 60, 58, 44)
          ..lineTo(58, 57)
          ..quadraticBezierTo(54, 43, 56, 39)
          ..lineTo(32, 33)
          ..quadraticBezierTo(29, 46, 32, 53)
          ..close(),
      );
      stroke(
        Path()
          ..moveTo(34, 35)
          ..quadraticBezierTo(41, 32, 46, 23)
          ..quadraticBezierTo(47, 33, 61, 38)
          ..quadraticBezierTo(58, 41, 61, 46),
      );
      circle(61, 48, 1.5, paper);
      if (lead) {
        stroke(
          Path()
            ..moveTo(62, 51)
            ..lineTo(63, 55),
        );
      }
    } else if (!ancient && !neutral) {
      fill(
        Path()
          ..moveTo(30, 36)
          ..lineTo(26, 25)
          ..lineTo(32, 26)
          ..lineTo(28, 18)
          ..lineTo(40, 19)
          ..lineTo(43, 12)
          ..lineTo(47, 16)
          ..lineTo(lead ? 61 : 54, 10)
          ..lineTo(59, 16)
          ..quadraticBezierTo(77, 21, 68, 41)
          ..lineTo(64, 52)
          ..lineTo(58, 38)
          ..close(),
      );
      stroke(
        Path()
          ..moveTo(33, 35)
          ..lineTo(46, 26)
          ..lineTo(42, 33)
          ..quadraticBezierTo(56, 24, 59, 40)
          ..quadraticBezierTo(65, 35, 62, 43),
      );
    } else if (ancient) {
      stroke(
        Path()
          ..moveTo(32, 35)
          ..quadraticBezierTo(37, 34, 44, 24)
          ..quadraticBezierTo(51, 35, 60, 37)
          ..lineTo(60, 43),
      );
    }
    stroke(
      Path()
        ..moveTo(42, 57)
        ..quadraticBezierTo(49, 56, 54, 52),
    );
    // Tailored shoulders, mantle and neckline.
    final shoulder = female ? 17.0 : 10.0;
    fill(
      Path()
        ..moveTo(0, 155)
        ..lineTo(shoulder, 85)
        ..quadraticBezierTo(shoulder + 1, 72, 36, 63)
        ..lineTo(39, 59)
        ..lineTo(49, 79)
        ..lineTo(63, 58)
        ..lineTo(67, 63)
        ..quadraticBezierTo(99 - shoulder, 71, 100 - shoulder, 84)
        ..lineTo(100, 155)
        ..close(),
    );
    if (fantasy) {
      fill(
        Path()
          ..moveTo(4, 70)
          ..lineTo(24, 69)
          ..lineTo(19, 49)
          ..lineTo(49, 80)
          ..lineTo(84, 47)
          ..lineTo(77, 68)
          ..lineTo(97, 66)
          ..lineTo(89, 101)
          ..lineTo(7, 102)
          ..close(),
      );
      stroke(
        Path()
          ..moveTo(23, 60)
          ..lineTo(49, 85)
          ..lineTo(80, 59)
          ..moveTo(8, 74)
          ..lineTo(25, 78)
          ..lineTo(39, 97)
          ..lineTo(49, 91)
          ..lineTo(60, 97)
          ..lineTo(75, 77)
          ..lineTo(94, 71)
          ..moveTo(10, 81)
          ..lineTo(37, 109)
          ..lineTo(49, 104)
          ..lineTo(63, 109)
          ..lineTo(91, 80),
      );
      fill(
        Path()
          ..moveTo(44, 87)
          ..lineTo(49, 79)
          ..lineTo(54, 87)
          ..lineTo(49, 96)
          ..close(),
        paper,
      );
    } else if (ancient) {
      stroke(
        Path()
          ..moveTo(38, 62)
          ..lineTo(48, 83)
          ..moveTo(31, 67)
          ..lineTo(44, 91)
          ..moveTo(63, 60)
          ..lineTo(29, 120)
          ..moveTo(70, 66)
          ..lineTo(36, 123)
          ..moveTo(13, 119)
          ..quadraticBezierTo(52, 126, 86, 118)
          ..moveTo(12, 128)
          ..quadraticBezierTo(52, 134, 88, 127),
      );
    } else if (modern) {
      stroke(
        Path()
          ..moveTo(38, 62)
          ..lineTo(24, 80)
          ..lineTo(32, 82)
          ..lineTo(26, 88)
          ..lineTo(50, 121)
          ..lineTo(75, 87)
          ..lineTo(68, 81)
          ..lineTo(76, 78)
          ..lineTo(64, 61)
          ..lineTo(50, 106)
          ..close()
          ..moveTo(39, 64)
          ..lineTo(38, 83)
          ..lineTo(48, 76)
          ..lineTo(60, 83)
          ..lineTo(61, 65),
      );
      circle(50, 129, 1.45, paper);
      circle(50, 140, 1.45, paper);
    } else {
      stroke(
        Path()
          ..moveTo(34, 65)
          ..quadraticBezierTo(50, 96, 67, 65)
          ..moveTo(32, 68)
          ..quadraticBezierTo(49, 103, 69, 68),
      );
    }
    if (lead && !neutral && !fantasy) {
      circle(73, 91, 3.6, paper);
      circle(73, 91, 2);
      stroke(
        Path()
          ..moveTo(73, 95)
          ..quadraticBezierTo(77, 106, 86, 96),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(CharacterSilhouettePainter oldDelegate) =>
      oldDelegate.gender != gender ||
      oldDelegate.role != role ||
      oldDelegate.style != style ||
      oldDelegate.avatar != avatar ||
      oldDelegate.eink != eink;
}
