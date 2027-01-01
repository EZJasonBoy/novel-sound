import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_dialogue_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('short last lines tighten width by at most one eighth', () {
    expect(dialogueWrapCandidate(200, 16, 20), closeTo(179.2, .001));
    expect(dialogueWrapCandidate(200, 16, 50), 200);
    expect(dialogueWrapCandidate(70, 16, 10), 70);
  });
  for (final scale in [1.0, 2.0]) {
    test('bubble fitting stays within narrow bounds at text scale $scale', () {
      const text = '林雨走进屋内，说：“你好，我们很快就会再见。”🌆';
      final fit = fitReadAloudDialogueBubble(
        text: text,
        style: const TextStyle(fontSize: 17, height: 1.61),
        width: 180,
        scaler: TextScaler.linear(scale),
        direction: TextDirection.ltr,
      );
      expect(fit.width, inInclusiveRange(1, 180));
      expect(fit.endPadding, inInclusiveRange(14 / 3, 14));
      expect(fit.multiline, isTrue);
      expect(text, '林雨走进屋内，说：“你好，我们很快就会再见。”🌆');
    });
  }
}
