import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/storyboard_windows.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'NG compression keeps original P and D numbers while limiting evidence to visible source',
    () {
      final text = [
        '甲说：“你好。”',
        for (var i = 0; i < 10; i++) '第$i段无人说话。',
        '甲说：“再见。”',
      ].join('\n');
      final original = StoryboardSource(text, const []).forGeneration;
      final compressed = original.compactWindow;
      final prompt = compressed.compactPrompt(const {});
      expect(prompt, contains('【P12】'));
      expect(prompt, contains('⟦D1⟧'));
      expect(prompt, contains('⟦D2⟧'));
      expect(prompt, isNot(contains('第5段无人说话')));
      expect(compressed.signature, original.signature);
      final result = compressed.decodeResult(
        'R [["R1","甲"]]\nA\nD1|R1\nD2|R1\nT [["R1","第5段无人说话"]]',
        performanceFields: const {},
      );
      expect(result.parts, hasLength(2));
      expect(
        () => compressed.decodeResult(
          'R [["R1","甲"]]\nA\nD1|R1\nD2|R1\nS [["P1","开场"],["P7","猜测转场"]]',
          performanceFields: const {'sceneContext'},
        ),
        throwsFormatException,
      );
      expect(
        () => compressed.decodeResult('{"parts":[],"scenes":[]}'),
        throwsFormatException,
      );
    },
  );

  test(
    'planning preserves whole paragraphs candidates and original UTF-16',
    () {
      final text = [for (var i = 0; i < 12; i++) '🌙甲说：“第$i句。”'].join('\n');
      final source = StoryboardSource(text, const []).forGeneration;
      final windows = planStoryboardWindows(
        source,
        (part) => part.text.length < 45,
      );
      expect(windows.length, greaterThan(1));
      expect(windows.map((window) => window.source.text).join(), text);
      for (final window in windows) {
        expect(window.source.compactCandidateIndices, isNotEmpty);
        expect(
          window.source.units.every(
            (unit) => unit.start >= 0 && unit.end <= window.source.text.length,
          ),
          isTrue,
        );
        expect(window.start == 0 || text[window.start - 1] == '\n', isTrue);
      }
      expect(
        () => planStoryboardWindows(
          StoryboardSource('甲' * 200, const []),
          (part) => part.text.length < 20,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'window results lift extra thoughts scenes performances and W facts before cache reload',
    () async {
      const first = '🌙甲年满八岁。甲说：“你好。”\n';
      const second = '十年后他长大成为十八岁青年。甲说：“再见。”秘密未说出口';
      const text = '$first$second';
      final original = StoryboardSource(text, const []).forGeneration;
      final windows = <StoryboardWindow>[
        (start: 0, end: first.length, source: original.window(0, first.length)),
        (
          start: first.length,
          end: text.length,
          source: original.window(first.length, text.length),
        ),
      ];
      final results = [
        windows[0].source.decodeResult(
          'R [["R1","甲"]]\nA\nD1|R1\nE [["D1",["低声"],"",null]]\nW [["a","R1",[8,8],"P1","年满八岁"]]',
          performanceFields: const {'styleTags'},
        ),
        windows[1].source.decodeResult(
          'R [["R1","甲"]]\nA\nD1|R1\nT [["R1","秘密未说出口"]]\nW [["g","R1","P1","P1","长大成为十八岁青年",[18,18]],["u","R1",[8,8],["D1"]]]',
          performanceFields: const {},
        ),
      ];
      final merged = mergeStoryboardWindows(original, windows, results);
      expect(merged.source!.text, text);
      expect(
        merged.parts.values.where((part) => part.kind == SpeechKind.thought),
        hasLength(1),
      );
      final thought = merged.parts.entries
          .singleWhere((entry) => entry.value.kind == SpeechKind.thought)
          .key;
      expect(merged.source!.units[thought].start, text.indexOf('秘密未说出口'));
      expect(merged.performances.values.single.styles, ['低声']);
      expect(merged.scenes.first.start, 0);
      expect(merged.scenes.last.end, merged.source!.units.length);
      expect(merged.stageEvidence!.issues, isEmpty);
      expect(
        merged.stageEvidence!.facts
            .singleWhere((fact) => fact.kind == 'g')
            .offset,
        first.length,
      );
      final temporary = merged.stageEvidence!.facts.singleWhere(
        (fact) => fact.kind == 'u',
      );
      expect(merged.source!.units[temporary.unit!].start, temporary.offset);
      final roles = NarrationRoles('window-memory', 'chapter', text, 'engine')
        ..enabled = true;
      roles.manual[0] = '用户人物';
      await roles.save();
      await roles.storyboardCache.save(
        merged.source!,
        merged.parts,
        scenes: merged.scenes,
        performances: merged.performances,
        stageEvidence: merged.stageEvidence,
      );
      await roles.reloadStoryboard();
      expect(roles.speaker(0), '用户人物');
      expect(roles.source.signature, merged.source!.signature);
      final stored = (await StoryboardCache.chapters('window-memory')).single;
      expect(stored.stageEvidence!.signature, stored.signature);
      expect(stored.stageEvidence!.facts, hasLength(3));
    },
  );

  test(
    'merging rejects missing windows and contradictory profile facts stay unknown',
    () {
      const text = '第一段\n第二段\n第三段';
      final original = StoryboardSource(text, const []).forGeneration;
      final windows = <StoryboardWindow>[
        (start: 0, end: 4, source: original.window(0, 4)),
        (start: 4, end: 8, source: original.window(4, 8)),
        (start: 8, end: text.length, source: original.window(8, text.length)),
      ];
      final results = [
        for (final gender in ['m', 'f', 'm'])
          StoryboardResult(
            const {},
            const [],
            speakerProfiles: {'甲': StorySpeakerProfile(gender: gender)},
          ),
      ];
      expect(
        mergeStoryboardWindows(
          original,
          windows,
          results,
        ).speakerProfiles['甲']!.gender,
        isNull,
      );
      expect(
        () =>
            mergeStoryboardWindows(original, windows, results.take(2).toList()),
        throwsFormatException,
      );
    },
  );
}
