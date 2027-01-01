import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:characters/characters.dart';

typedef ReadAloudBubbleFit = ({
  double width,
  double endPadding,
  bool multiline,
});

double dialogueWrapCandidate(double width, double em, double lastWidth) {
  if (lastWidth > em * 2.25 || width < em * 6) return width;
  return width - math.min(width / 8, em * 1.3);
}

/// Measures the complete original line, so progressive reveal keeps its width.
/// Only layout changes. Playback offsets remain in the original UTF-16 text.
ReadAloudBubbleFit fitReadAloudDialogueBubble({
  required String text,
  required TextStyle style,
  required double width,
  required TextScaler scaler,
  required TextDirection direction,
  Locale? locale,
  double padding = 14,
}) {
  width = math.max(1, width);
  final em = scaler.scale(style.fontSize ?? 16);
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textScaler: scaler,
    textDirection: direction,
    locale: locale,
  )..layout(maxWidth: width);
  try {
    var lines = painter.computeLineMetrics();
    if (lines.length > 1) {
      final candidate = dialogueWrapCandidate(width, em, lines.last.width);
      if (candidate < width) {
        painter.layout(maxWidth: candidate);
        final next = painter.computeLineMetrics();
        if (next.length <= lines.length) {
          lines = next;
        } else {
          painter.layout(maxWidth: width);
        }
      }
    }
    var longest = 0.0, ink = 0.0;
    for (final line in lines) {
      final position = painter.getPositionForOffset(
        Offset(line.left, line.baseline),
      );
      final range = painter.getLineBoundary(position);
      final last = text
          .substring(
            range.start.clamp(0, text.length),
            range.end.clamp(0, text.length),
          )
          .trimRight()
          .characters
          .lastOrNull;
      final trim = '。，、；：'.contains(last ?? '\u0000')
          ? .4
          : '？！\u201d\u2019」』）》'.contains(last ?? '\u0000')
          ? .25
          : 0;
      longest = math.max(longest, line.width);
      ink = math.max(ink, line.width - em * trim);
    }
    return (
      // Allow for fractional glyph advances rounded by Paragraph.layout.
      width: (longest.ceilToDouble() + 1).clamp(1, width),
      endPadding: padding - (longest - ink).clamp(0, padding * 2 / 3),
      multiline: lines.length > 1,
    );
  } finally {
    painter.dispose();
  }
}
