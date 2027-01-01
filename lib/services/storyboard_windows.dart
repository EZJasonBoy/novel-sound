import 'read_aloud_storyboard.dart';
import 'story_performance.dart';

typedef StoryboardWindow = ({int start, int end, StoryboardSource source});

/// Keep paragraph and candidate boundaries intact. An indivisible paragraph
/// that cannot fit is rejected before any of the windows is sent.
List<StoryboardWindow> planStoryboardWindows(
  StoryboardSource source,
  bool Function(StoryboardSource source) fits,
) {
  if (fits(source)) {
    return [(start: 0, end: source.text.length, source: source)];
  }
  final boundaries = [
    0,
    for (final match in RegExp('\n').allMatches(source.text))
      if (match.end < source.text.length &&
          !source.units.any(
            (unit) => unit.start < match.end && unit.end > match.end,
          ))
        match.end,
    source.text.length,
  ];
  final windows = <StoryboardWindow>[];
  var cursor = 0;
  while (cursor < boundaries.length - 1) {
    var low = cursor + 1, high = boundaries.length - 1, best = cursor;
    StoryboardSource? selected;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      final candidate = source.window(boundaries[cursor], boundaries[mid]);
      if (fits(candidate)) {
        best = mid;
        selected = candidate;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    if (selected == null) {
      throw const FormatException('单个完整段落超过模型窗口，未发送分镜请求。请核对窗口或选择更长上下文模型');
    }
    windows.add((
      start: boundaries[cursor],
      end: boundaries[best],
      source: selected,
    ));
    cursor = best;
  }
  return List.unmodifiable(windows);
}

StoryboardResult mergeStoryboardWindows(
  StoryboardSource original,
  List<StoryboardWindow> windows,
  List<StoryboardResult> results,
) {
  if (windows.length != results.length || windows.isEmpty) {
    throw const FormatException('分镜窗口结果不完整');
  }
  final units = <StoryUnit>[];
  final parts = <int, StoryPart>{};
  final scenes = <StoryScene>[];
  final performances = <int, StoryPerformance>{};
  final facts = <StoryStageFact>[];
  final issues = <String>[];
  final profiles = <String, StorySpeakerProfile>{};
  final conflictingGenders = <String>{}, conflictingAges = <String>{};
  final aliases = <StoryAliasHint>[];
  var previousEnd = 0, warnings = 0;
  for (final (i, window) in windows.indexed) {
    if (window.start != previousEnd ||
        window.end > original.text.length ||
        window.source.text !=
            original.text.substring(window.start, window.end)) {
      throw const FormatException('分镜窗口缺少或重复了原文');
    }
    final result = results[i], source = results[i].source ?? window.source;
    if (source.text != window.source.text) {
      throw const FormatException('分镜窗口正文发生变化');
    }
    final base = units.length;
    units.addAll([
      for (final unit in source.units)
        (
          start: unit.start + window.start,
          end: unit.end + window.start,
          suggestion: unit.suggestion,
        ),
    ]);
    parts.addAll(
      result.parts.map((index, part) => MapEntry(base + index, part)),
    );
    scenes.addAll([
      for (final scene in result.scenes)
        StoryScene(
          start: scene.start + base,
          end: scene.end + base,
          title: scene.title,
          location: scene.location,
          time: scene.time,
        ),
    ]);
    performances.addAll(
      result.performances.map((index, value) => MapEntry(base + index, value)),
    );
    for (final fact in result.stageEvidence?.facts ?? <StoryStageFact>[]) {
      facts.add(
        StoryStageFact(
          kind: fact.kind,
          speaker: fact.speaker,
          offset: fact.offset + window.start,
          evidenceStart: fact.evidenceStart + window.start,
          evidence: fact.evidence,
          stage: fact.stage,
          end: fact.end == null ? null : fact.end! + window.start,
          unit: fact.unit == null ? null : fact.unit! + base,
          cause: fact.cause,
        ),
      );
    }
    issues.addAll(result.stageEvidence?.issues ?? const []);
    for (final entry in result.speakerProfiles.entries) {
      final before = profiles[entry.key], value = entry.value;
      if (before?.gender != null &&
          value.gender != null &&
          before!.gender != value.gender) {
        conflictingGenders.add(entry.key);
      }
      if (before?.ageBand != null &&
          value.ageBand != null &&
          before!.ageBand != value.ageBand) {
        conflictingAges.add(entry.key);
      }
      // Conflicting observations are not promoted to a stable fact.
      profiles[entry.key] = StorySpeakerProfile(
        gender: conflictingGenders.contains(entry.key)
            ? null
            : value.gender ?? before?.gender,
        ageBand: conflictingAges.contains(entry.key)
            ? null
            : value.ageBand ?? before?.ageBand,
        voiceGenderHint: value.voiceGenderHint ?? before?.voiceGenderHint,
      );
    }
    aliases.addAll(result.aliasHints);
    warnings += result.optionalWarnings;
    previousEnd = window.end;
  }
  if (previousEnd != original.text.length) {
    throw const FormatException('分镜窗口未覆盖完整章节');
  }
  final source = StoryboardSource.fromUnits(original.text, units);
  final evidence = facts.isEmpty && issues.isEmpty
      ? null
      : StoryStageEvidence(
          protocol: 'facts2',
          signature: source.signature,
          facts: facts,
          issues: issues,
        ).verify(source, parts);
  return StoryboardResult(
    parts,
    scenes,
    source: source,
    performances: Map.unmodifiable(performances),
    stageEvidence: evidence,
    speakerProfiles: Map.unmodifiable(profiles),
    aliasHints: List.unmodifiable(aliases),
    optionalWarnings: warnings + (evidence?.issues.length ?? 0),
  );
}
