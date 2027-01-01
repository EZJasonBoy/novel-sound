import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unorm_dart/unorm_dart.dart' as unicode;

import 'narration_sentence.dart';
import 'narration_delivery.dart';
import 'legado_http_tts_voice.dart';
import 'system_tts_voice_binding.dart';
import 'read_aloud_storyboard.dart';
import 'story_performance.dart';
import 'storyboard_dialogue.dart';
import 'reader_content_config.dart' show ReaderChineseConverter;

export 'storyboard_dialogue.dart' show DialogueLine;

/// 使用朗读队列相同的 UTF-16 坐标。人名只是标注，不拼进朗读正文。
class NarrationRoles {
  NarrationRoles(
    this.bookId,
    this.chapterId,
    this.text,
    this.engine, {
    this.position = const (chapter: 0, base: 0),
  }) : lines = storyboardDialogues(text);

  final String bookId, chapterId, text;
  final String? engine;
  final List<DialogueLine> lines;
  final StoryPosition position;
  late final _localSource = StoryboardSource(text, storyboardDialogues(text));
  late StoryboardSource _source = _localSource;
  StoryboardSource get generationSource => _localSource.forGeneration;
  StoryboardSource get source => _source;
  late final StoryboardCache storyboardCache = StoryboardCache(
    bookId,
    chapterId,
    position,
  );
  Map<int, StoryPart>? storyboard;
  Map<int, StoryPerformance> performances = const {};
  List<StoryScene> _scenes = const [];

  /// The same UTF-16 lookup is used by foreground, prefetch and native plans.
  Map<String, String> expressionAt(int offset) {
    if (!enabled || offset < 0 || offset >= text.length) return const {};
    int firstEndingAfter(int length, int target, int Function(int) end) {
      var low = 0, high = length;
      while (low < high) {
        final mid = (low + high) ~/ 2;
        if (end(mid) <= target) {
          low = mid + 1;
        } else {
          high = mid;
        }
      }
      return low;
    }

    final line = firstEndingAfter(lines.length, offset, (i) => lines[i].end);
    final role = line < lines.length && lines[line].start <= offset
        ? speaker(line)
        : narrator;
    final identity = {'roleName': role, 'roleTag': ?profiles[role]};
    if (performances.isEmpty && _scenes.isEmpty) {
      // A generic dialogue fallback is not a speaker identity. Clearing the
      // last storyboard must drop its expression and return to basic speech.
      return (role == fallback || role == narrator) &&
              !profiles.containsKey(role)
          ? const {}
          : identity;
    }
    final units = source.units;
    final i = firstEndingAfter(units.length, offset, (i) => units[i].end);
    if (i == units.length || units[i].start > offset) return identity;
    final p = performances[i];
    final j = firstEndingAfter(_scenes.length, i, (j) => _scenes[j].end);
    final scene = j < _scenes.length && _scenes[j].start <= i
        ? _scenes[j]
        : null;
    final context = [
      if (scene != null) ...[scene.title, scene.location, scene.time],
      if (p != null) p.context,
    ].where((s) => s.isNotEmpty).join(' · ');
    return {
      ...identity,
      if (scene != null && scene.title.isNotEmpty) 'sceneTitle': scene.title,
      if (context.isNotEmpty) 'sceneContext': context,
      if (p != null) ...{
        if (p.instruction.isNotEmpty) 'performanceInstruction': p.instruction,
        if (p.styles.isNotEmpty) 'styleTags': p.styles.join(','),
        if (p.emotion.isNotEmpty) 'emotion': p.emotion,
        if (p.intensity != null) 'emotionIntensity': p.intensity.toString(),
      },
    };
  }

  final _parts = <int, StoryPart>{};
  final _previousStages = <String, String>{};
  StoryStageResolution? _stageResolution;
  final stageVoices = <String, Map<String, String>>{};
  final _automatic = <String, String>{};
  Iterable<String> get allVoices sync* {
    yield* voices.values;
    if (stagedVoices) {
      for (final binding in stageVoices.values) {
        yield* binding.values;
      }
    }
  }

  void bindVoice(String name, String? voice) {
    _automatic.remove(name);
    if (voice == null) {
      voices.remove(name);
    } else {
      voices[name] = voice;
    }
  }

  bool automatic(String name) =>
      voices[name] != null && voices[name] == _automatic[name];
  SpeechKind? kindAt(int? line) =>
      line == null || manual[line] == narrator ? null : _parts[line]?.kind;
  String? stageAt(int line) {
    if (line < 0 ||
        line >= lines.length ||
        kindAt(line) == SpeechKind.temporary) {
      return null;
    }
    final name = speaker(line);
    if (name == narrator || name == fallback) return null;
    final evidence = _stageResolution;
    if (evidence != null) return evidence.stageAt(name, lines[line].start);
    for (var i = line; i >= 0; i--) {
      final part = _parts[i];
      if (part?.stage != null &&
          part!.kind != SpeechKind.temporary &&
          canonical(part.speaker) == name) {
        return part.stage;
      }
    }
    return _previousStages[name];
  }

  String? voiceAt(int line) {
    final name = speaker(line);
    if (voices[name] != null && !automatic(name)) return voices[name];
    final stage = kindAt(line) == SpeechKind.temporary
        ? null
        : _stageResolution?.bindingAt(name, lines[line].start) ??
              (_stageResolution == null ? stageAt(line) : null);
    return (stagedVoices ? (stageVoices[name]?[stage]) : null) ??
        voices[name] ??
        inheritedVoice(name);
  }

  void useStoryboard(
    Map<int, StoryPart>? parts, {
    Map<int, String> savedCorrections = const {},
  }) {
    final oldManual = {
      ...savedCorrections,
      for (final e in manual.entries) lines[e.key].start: e.value,
    };
    final oldInferred = {
      for (final e in inferred.entries) lines[e.key].start: e.value,
    };
    lines.clear();
    manual.clear();
    inferred.clear();
    _parts.clear();
    _stageResolution = null;
    if (!identical(storyboard, parts)) {
      performances = const {};
      _scenes = const [];
    }
    storyboard = parts;
    _identified.clear();
    if (parts != null) {
      for (final part in parts.values) {
        if (part.kind == SpeechKind.temporary ||
            part.kind == SpeechKind.narrator ||
            part.speaker == fallback ||
            part.speaker == narrator) {
          continue;
        }
        _identified.putIfAbsent(_identityKey(part.speaker), () => part.speaker);
      }
    }
    if (parts == null && oldManual.isEmpty) {
      lines.addAll(storyboardDialogues(text));
    } else {
      for (final (i, u) in source.units.indexed) {
        final part = parts?[i];
        if (u.suggestion == null &&
            !oldManual.containsKey(u.start) &&
            (part == null || part.kind == SpeechKind.narrator)) {
          continue;
        }
        if (part != null) _parts[lines.length] = part;
        lines.add((
          start: u.start,
          end: u.end,
          suggested: u.suggestion ?? fallback,
        ));
      }
    }
    for (final (i, line) in lines.indexed) {
      if (oldManual[line.start] case final name?) manual[i] = name;
      if (oldInferred[line.start] case final name?) inferred[i] = name;
    }
  }

  void correctStoryboardUnit(int unit, String? speaker) {
    if (unit < 0 || unit >= source.units.length) {
      throw RangeError.index(unit, source.units);
    }
    final name = speaker?.trim();
    if (name != null &&
        (name.isEmpty ||
            name.characters.length > nameLimit ||
            name.contains(RegExp(r'[\x00-\x1f]')))) {
      throw const FormatException('角色名无效');
    }
    final corrections = {
      for (final entry in manual.entries) lines[entry.key].start: entry.value,
    };
    final start = source.units[unit].start;
    if (name == null) {
      corrections.remove(start);
    } else {
      corrections[start] = name;
    }
    final stageResolution = _stageResolution;
    manual.clear();
    useStoryboard(storyboard, savedCorrections: corrections);
    _stageResolution = stageResolution;
  }

  Future<void> reloadStoryboard({StoryboardSource? previewSource}) async {
    final current = await storyboardCache.load(
      previewSource ?? _localSource,
      invalidateMismatch: previewSource == null,
      legacySource: () =>
          StoryboardSource(text, storyboardDialogues(text, legacy: true)),
    );
    final splitCorrections = <int, String>{};
    if (!identical(current.source, source) && manual.isNotEmpty) {
      // Manual annotations apply to the old span, including any new inner
      // voice starting after the narrator's introduction. Do not propagate a
      // correction into the next sentence or across changed source text.
      final corrected = {
        for (final e in manual.entries)
          lines[e.key].start: (lines[e.key].end, e.value),
      };
      (int, String)? active;
      for (final unit in current.source.units) {
        active = corrected[unit.start] ?? active;
        if (active != null && unit.end <= active.$1) {
          splitCorrections[unit.start] = active.$2;
        }
      }
    }
    _source = current.source;
    final stageContext = await storyboardCache.stageContext(
      source,
      canonical: canonical,
    );
    _previousStages
      ..clear()
      ..addAll(current.stages)
      ..addAll(stageContext.opening.current);
    useStoryboard(current.parts, savedCorrections: splitCorrections);
    performances = current.performances;
    _scenes = current.scenes;
    _stageResolution = stageContext.resolution;
  }

  bool enabled = false;
  bool stagedVoices = true;
  final voices = <String, String>{};
  final deliveries = <String, RoleDelivery>{};
  bool balance = false;
  String roleFor(int? line) => line == null ? narrator : speaker(line);
  RoleDelivery? deliveryFor(String name) =>
      deliveries[name] ?? (name == narrator ? null : deliveries[fallback]);
  final manual = <int, String>{};
  final inferred = <int, String>{};
  static const nameLimit = 24;
  static const fallback = '对话';
  static const narrator = '旁白';

  final aliases = <String, String>{};
  final profiles = <String, String>{};
  final remembered = <String>{};
  String get _profileKey => 'tts_profiles_v1_$bookId';
  final _identified = <String, String>{};
  static Future<void> prepareNames() async {
    if (ReaderChineseConverter.isLoadedFor(1)) return;
    try {
      await ReaderChineseConverter.loadSimplified();
    } catch (error) {
      debugPrint('Role dictionary unavailable: ${error.runtimeType}');
    }
  }

  final _keys = <String, String>{};
  String _identityKey(String name) {
    String normalize() {
      final normalized = unicode.nfkc(name).trim();
      return ReaderChineseConverter.convert(normalized, 1).toLowerCase();
    }

    if (!ReaderChineseConverter.isLoadedFor(1)) return normalize();
    return _keys.putIfAbsent(name, normalize);
  }

  /// As in CompactStoryboardAttribution, a registered name comes before a
  /// normalized alias. Never choose between conflicting voice owners.
  String canonical(String name) {
    if (name == fallback || name == narrator) return name;
    if (aliases[name] case final target?) return target;
    if (voices.containsKey(name) ||
        remembered.contains(name) ||
        profiles.containsKey(name) ||
        stageVoices.containsKey(name) ||
        deliveries.containsKey(name)) {
      return name;
    }
    final key = _identityKey(name);
    String? found;
    for (final names in [
      voices.keys,
      stageVoices.keys,
      profiles.keys,
      deliveries.keys,
      remembered,
      aliases.values,
    ]) {
      for (final n in names) {
        if (n == narrator ||
            n == fallback ||
            aliases.containsKey(n) ||
            _identityKey(n) != key) {
          continue;
        }
        if (found != null && found != n) return name;
        found = n;
      }
    }
    if (found != null) return found;
    for (final entry in aliases.entries) {
      if (_identityKey(entry.key) != key) continue;
      if (found != null && found != entry.value) return name;
      found = entry.value;
    }
    return found ?? _identified[key] ?? name;
  }

  String speaker(int i) {
    final part = _parts[i];
    if (manual[i] == null && part?.kind == SpeechKind.temporary) {
      return part!.speaker;
    }
    return canonical(
      manual[i] ?? part?.speaker ?? inferred[i] ?? lines[i].suggested,
    );
  }

  void setIdentity(String name, String aliasText, String profile) {
    profile = profile.trim();
    if (profile.isNotEmpty && !_validProfile(profile)) {
      throw const FormatException('音色标签过长');
    }
    final list = aliasText
        .split(RegExp(r'[,，、\s]+'))
        .where((s) => s.isNotEmpty)
        .toSet();
    if (name.characters.length > nameLimit ||
        aliases.containsKey(name) ||
        list.any(
          (a) =>
              a == name ||
              a.characters.length > nameLimit ||
              a == fallback ||
              a == narrator ||
              aliases.containsValue(a) ||
              aliases[a] != null && aliases[a] != name,
        )) {
      throw const FormatException('别名重复或存在循环');
    }
    aliases.removeWhere((_, target) => target == name);
    for (final a in list) {
      aliases[a] = name;
      final style = deliveries.remove(a);
      if (style != null) deliveries.putIfAbsent(name, () => style);
      final old = voices.remove(a);
      if (old != null) voices.putIfAbsent(name, () => old);
      final stages = stageVoices.remove(a);
      if (stages != null) stageVoices.putIfAbsent(name, () => stages);
      profiles.remove(a);
    }
    if (profile.isEmpty) {
      profiles.remove(name);
    } else {
      profiles[name] = profile;
    }
  }

  int autoAssign(Map<String, String> options) {
    var changed = 0;
    for (final name in cast.where((n) => n != fallback)) {
      if (voices.containsKey(name)) continue;
      final tag = profiles[name] ?? name;
      final gender = RegExp('女|姑娘|小姐|婆婆').hasMatch(tag)
          ? '女'
          : RegExp('男|公子|老爷|大叔').hasMatch(tag)
          ? '男'
          : '';
      final age = RegExp('童|孩').hasMatch(tag)
          ? '童'
          : RegExp('老|爷爷|婆婆').hasMatch(tag)
          ? '老'
          : RegExp('青|少').hasMatch(tag)
          ? '青'
          : '';
      if (gender.isEmpty && age.isEmpty) continue;
      int best = 0;
      String? choice;
      for (final v in options.entries) {
        final label = v.value.toLowerCase();
        final female = RegExp(r'女|female|woman').hasMatch(label);
        final male = !female && RegExp(r'男|male|man\b').hasMatch(label);
        if (gender == '男' && female || gender == '女' && male) continue;
        final matched =
            age.isNotEmpty &&
            (age == '童'
                    ? RegExp('童|孩|child')
                    : age == '老'
                    ? RegExp('老|elder|senior')
                    : RegExp('青|少|young'))
                .hasMatch(label);
        final score =
            (matched ? 4 : 0) +
            (gender == '男' && male || gender == '女' && female ? 3 : 0);
        if (score > best) {
          best = score;
          choice = v.key;
        }
      }
      if (choice != null) {
        voices[name] = choice;
        _automatic[name] = choice;
        changed++;
      }
    }
    return changed;
  }

  Map<String, Object> get _identity => {
    'aliases': aliases,
    'deliveries': deliveries,
    'balance': balance,
    'profiles': profiles,
    'names': cast.where((n) => n != fallback).take(300).toList(),
  };
  String exportCast() =>
      jsonEncode({'version': 1, ..._identity, 'voices': voices});
  void importCast(String input, Set<String> available) {
    if (input.length > 64000) throw const FormatException();
    final data = jsonDecode(input);
    if (data is! Map || data['version'] != 1 || data['voices'] is! Map) {
      throw const FormatException();
    }
    final candidate = NarrationRoles(bookId, chapterId, '', engine);
    candidate._readIdentity(data);
    for (final e in (data['voices'] as Map).entries) {
      if (e.key is! String ||
          (e.key as String).trim().isEmpty ||
          (e.key as String).characters.length > nameLimit ||
          e.value is! String) {
        throw const FormatException();
      }
      if (available.contains(e.value)) candidate.voices[e.key] = e.value;
    }
    candidate._normalizeVoices();
    aliases
      ..clear()
      ..addAll(candidate.aliases);
    profiles
      ..clear()
      ..addAll(candidate.profiles);
    remembered
      ..clear()
      ..addAll(candidate.remembered);
    deliveries
      ..clear()
      ..addAll(candidate.deliveries);
    balance = candidate.balance;
    voices
      ..clear()
      ..addAll(candidate.voices);
  }

  // Aliases are shared by all engines. A direct assignment takes precedence
  // over an old assignment saved under an alias by another engine.
  void _normalizeVoices() {
    for (final entry in aliases.entries) {
      final voice = voices.remove(entry.key);
      if (voice != null) voices.putIfAbsent(entry.value, () => voice);
    }
  }

  static bool _validProfile(Object? value) =>
      value is String &&
      value.trim().isNotEmpty &&
      value.characters.length <= 24;

  void _readIdentity(dynamic data, {bool strict = true}) {
    bool valid(dynamic v) =>
        v is String &&
        v.trim().isNotEmpty &&
        v.characters.length <= nameLimit &&
        v != fallback &&
        v != narrator;
    if (data is! Map ||
        data['names'] is! List ||
        data['aliases'] is! Map ||
        data['profiles'] is! Map) {
      throw const FormatException();
    }
    balance = data['balance'] == true;
    final styles = data['deliveries'];
    if (styles is Map) {
      for (final entry in styles.entries.take(302)) {
        if ((valid(entry.key) ||
                entry.key == narrator ||
                entry.key == fallback) &&
            entry.value is Map) {
          deliveries[entry.key] = RoleDelivery.read(entry.value);
        }
      }
    }
    for (final name in data['names']) {
      if (!valid(name)) {
        if (strict) throw const FormatException();
        continue;
      }
      remembered.add(name);
    }
    for (final entry in (data['aliases'] as Map).entries) {
      if (!valid(entry.key) ||
          !valid(entry.value) ||
          data['aliases'].containsKey(entry.value)) {
        if (strict) throw const FormatException();
        continue;
      }
      aliases[entry.key] = entry.value;
    }
    for (final entry in (data['profiles'] as Map).entries) {
      if (!valid(entry.key) || !_validProfile(entry.value)) {
        if (strict) throw const FormatException();
        continue;
      }
      profiles[entry.key] = entry.value;
    }
  }

  Set<String> get cast => <String>{
    fallback,
    for (var i = 0; i < lines.length; i++) speaker(i),
    ...voices.keys,
    ...stageVoices.keys,
    ...deliveries.keys,
    ...aliases.values,
    ...profiles.keys,
    for (final name in remembered) canonical(name),
  }..remove(narrator);

  List<int> relatedLines(int i) {
    final source = speaker(i);
    if (source == fallback || source == narrator) return [i];
    return [
      for (var j = 0; j < lines.length; j++)
        if (j == i || (!manual.containsKey(j) && speaker(j) == source)) j,
    ];
  }

  String? inheritedVoice(String name) => switch (name) {
    narrator => null,
    fallback => voices[narrator],
    _ => voices[fallback] ?? voices[narrator],
  };

  static String inheritLabel(String name) => switch (name) {
    narrator => '跟随朗读音色',
    fallback => '跟随旁白',
    _ => '跟随默认对话',
  };

  /// 找到当前或下一个对白，把旁白和台词切开，暂停后从句中恢复也能匹配。
  ({int end, String? voice, int? line}) segment(int start, int end) {
    if (!enabled) return (end: end, voice: null, line: null);
    var lo = 0, hi = lines.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (lines[mid].end <= start) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo == lines.length) {
      return (end: end, voice: voices[narrator], line: null);
    }
    final line = lines[lo];
    if (start < line.start) {
      return (
        end: end.clamp(start + 1, line.start),
        voice: voices[narrator],
        line: null,
      );
    }
    return (line: lo, end: end.clamp(start + 1, line.end), voice: voiceAt(lo));
  }

  String get _bookKey => 'tts_roles_v1_$bookId';
  String get _stagedVoicesKey => 'tts_staged_voices_v1_$bookId';
  String get _voiceKey => 'tts_cast_v1_${jsonEncode([bookId, engine])}';
  String get _stagesKey => 'tts_stages_v1_${jsonEncode([bookId, engine])}';
  String get _fixedKey => 'tts_fixed_v1_$bookId';
  bool _qualified(String voice) =>
      SystemTtsVoiceBinding.isEncoded(voice) ||
      HttpTtsVoiceBinding.isEncoded(voice);

  // A fully qualified manual choice names its own engine. Untagged legacy
  // voices and automatic matches only make sense in their original engine.
  Map<String, Object> get _fixed => {
    'voices': {
      for (final e in voices.entries)
        if (_qualified(e.value) && !automatic(e.key)) e.key: e.value,
    },
    'stages': {
      for (final e in stageVoices.entries)
        e.key: {
          for (final s in e.value.entries)
            if (_qualified(s.value)) s.key: s.value,
        },
    },
  };
  void _restoreFixed(Object? data) {
    if (data is! Map || data['voices'] is! Map || data['stages'] is! Map) {
      return;
    }
    voices.removeWhere((key, v) => _qualified(v) && !automatic(key));
    for (final e in (data['voices'] as Map).entries) {
      if (e.value is String && _qualified(e.value)) bindVoice(e.key, e.value);
    }
    for (final m in stageVoices.values) {
      m.removeWhere((_, voice) => _qualified(voice));
    }
    for (final e in (data['stages'] as Map).entries) {
      if (e.value is! Map) continue;
      for (final s in (e.value as Map).entries) {
        if (voiceStages.contains(s.key) &&
            s.value is String &&
            _qualified(s.value)) {
          (stageVoices[e.key] ??= {})[s.key] = s.value;
        }
      }
    }
  }

  String _linesFor(String id, String body) =>
      'tts_lines_v1_${sha256.convert(utf8.encode(jsonEncode([bookId, id, body])))}';
  String get _lineKey => _linesFor(chapterId, text);

  Future<void> load({
    StoryboardSource? previewSource,
    String? originalId,
    String? originalText,
    int originalOffset = 0,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled = prefs.getBool(_bookKey) ?? false;
      stagedVoices = prefs.getBool(_stagedVoicesKey) ?? true;
      final cast = jsonDecode(prefs.getString(_voiceKey) ?? '{}');
      if (cast is Map) voices.addAll(cast.cast<String, String>());
      final bindings = prefs.get(_stagesKey);
      if (bindings is String) {
        try {
          final saved = jsonDecode(bindings);
          if (saved is Map) {
            final auto = saved['auto'];
            if (auto is Map) {
              for (final e in auto.entries) {
                if (e.value is String && voices[e.key] == e.value) {
                  _automatic[e.key] = e.value;
                }
              }
            }
            final stages = saved['stages'];
            if (stages is Map) {
              for (final e in stages.entries) {
                if (e.value is! Map) continue;
                stageVoices[e.key] = {
                  for (final s in (e.value as Map).entries)
                    if (voiceStages.contains(s.key) && s.value is String)
                      s.key: s.value,
                };
              }
            }
          }
        } on FormatException {
          // Invalid optional stage data leaves existing fixed voices intact.
        }
      }
      final fixed = prefs.get(_fixedKey);
      if (fixed is String) {
        try {
          _restoreFixed(jsonDecode(fixed));
        } on FormatException {
          // Legacy per-engine bindings remain usable.
        }
      }
      final savedIdentity = prefs.getString(_profileKey);
      if (savedIdentity != null) {
        try {
          _readIdentity(jsonDecode(savedIdentity), strict: false);
          _normalizeVoices();
        } on FormatException {
          // A malformed profile must not disable per-line corrections.
          aliases.clear();
          profiles.clear();
          remembered.clear();
        }
      }
      var raw = prefs.getString(_lineKey);
      Map<int, int>? remap;
      // Before EPUB splitting, manual edits were keyed by the whole file.
      // Inherit only exact matching ranges until this chapter has its own edits.
      if (raw == null && originalId != null && originalText != null) {
        raw = prefs.getString(_linesFor(originalId, originalText));
        if (raw != null && originalText != text) {
          final local = {
            for (final (i, line) in storyboardDialogues(
              text,
              legacy: true,
            ).indexed)
              (originalOffset + line.start, originalOffset + line.end): i,
          };
          remap = {};
          for (final (i, line) in storyboardDialogues(
            originalText,
            legacy: true,
          ).indexed) {
            final index = local[(line.start, line.end)];
            if (index != null) remap[i] = index;
          }
        }
      }
      final saved = jsonDecode(raw ?? '{}');
      if (saved is! Map) return;
      if (previewSource != null || enabled || prefs.containsKey(_stagesKey)) {
        await reloadStoryboard(previewSource: previewSource);
      }
      if (saved['coordinates'] == true && saved['manual'] is Map) {
        final extra = <int, String>{};
        for (final e in (saved['manual'] as Map).entries) {
          final start = int.tryParse(e.key.toString());
          if (start != null && e.value is String) {
            extra[start - (remap == null ? 0 : originalOffset)] = e.value;
          }
        }
        if (extra.isNotEmpty) {
          final resolution = _stageResolution;
          useStoryboard(storyboard, savedCorrections: extra);
          _stageResolution = resolution;
        }
      }
      final offsets = {for (final (i, line) in lines.indexed) line.start: i};
      final legacy = storyboardDialogues(text, legacy: true);
      for (final key in ['manual', 'inferred']) {
        final map = saved[key];
        if (map is! Map) continue;
        for (final entry in map.entries) {
          final old = int.tryParse(entry.key.toString());
          final index = remap == null ? old : remap[old];
          final i = saved['coordinates'] == true
              ? offsets[(old ?? -1) - (remap == null ? 0 : originalOffset)]
              : index != null && index >= 0 && index < legacy.length
              ? offsets[legacy[index].start]
              : null;
          if (i != null &&
              i >= 0 &&
              i < lines.length &&
              entry.value is String) {
            (key == 'manual' ? manual : inferred)[i] = entry.value as String;
          }
        }
      }
    } catch (_) {
      // 可选配置损坏不应阻止系统朗读。
      enabled = false;
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    final data = jsonEncode({
      'coordinates': true,
      'manual': manual.map((i, name) => MapEntry('${lines[i].start}', name)),
      'inferred': inferred.map(
        (i, name) => MapEntry('${lines[i].start}', name),
      ),
    });
    if (!await prefs.setString(_profileKey, jsonEncode(_identity)) ||
        !await prefs.setString(_fixedKey, jsonEncode(_fixed)) ||
        !await prefs.setString(
          _stagesKey,
          jsonEncode({'auto': _automatic, 'stages': stageVoices}),
        ) ||
        !await prefs.setString(_voiceKey, jsonEncode(voices)) ||
        !await prefs.setString(_lineKey, data) ||
        !await prefs.setBool(_stagedVoicesKey, stagedVoices) ||
        !await prefs.setBool(_bookKey, enabled)) {
      throw StateError('角色配置保存失败');
    }
  }

  NarrationRoles draft() =>
      NarrationRoles(bookId, chapterId, text, engine, position: position)
        .._source = source
        ..useStoryboard(
          storyboard,
          savedCorrections: {
            for (final entry in manual.entries)
              lines[entry.key].start: entry.value,
          },
        )
        .._previousStages.addAll(_previousStages)
        ..performances = performances
        .._scenes = _scenes
        .._stageResolution = _stageResolution
        ..stageVoices.addAll(stageVoices.map((k, v) => MapEntry(k, Map.of(v))))
        .._automatic.addAll(_automatic)
        ..enabled = enabled
        ..stagedVoices = stagedVoices
        ..balance = balance
        ..deliveries.addAll(deliveries)
        ..voices.addAll(voices)
        ..remembered.addAll(remembered)
        ..profiles.addAll(profiles)
        ..aliases.addAll(aliases)
        ..manual.addAll(manual)
        ..inferred.addAll(inferred);

  Map<String, String> get speakerHints => {
    ...Map.fromEntries(aliases.entries.take(40)),
    for (final name in cast.where((n) => n != fallback).take(40))
      name: canonical(name),
  };

  Map<int, String> get contexts {
    final result = <int, String>{};
    for (var i = 0; i < lines.length && result.length < 60; i++) {
      if (manual.containsKey(i) || inferred.containsKey(i)) continue;
      final line = lines[i];
      final before = text
          .substring((line.start - 50).clamp(0, line.start), line.start)
          .runes
          .toList()
          .reversed
          .take(24)
          .toList()
          .reversed;
      final phrase = text.substring(line.start, line.end).runes.take(100);
      final after = text.substring(line.end).runes.take(16);
      result[i] = jsonEncode({
        '上文': String.fromCharCodes(before),
        '台词': String.fromCharCodes(phrase),
        '下文': String.fromCharCodes(after),
      });
    }
    return result;
  }
}

/// Shared by current speech, timeline navigation and future chapter prewarm.
/// A role boundary may leave a silent prefix even in an audible sentence.
({int start, int end, int? line, String? voice})? nextNarrationCue(
  String text,
  int cursor, {
  required int maxLength,
  int trailerAllowance = 0,
  NarrationRoles? roles,
  String? voice,
}) {
  while (true) {
    final sentence = nextSentenceRange(
      text,
      cursor,
      maxLength: maxLength,
      trailerAllowance: trailerAllowance,
    );
    if (sentence == null) return null;
    final part = roles?.segment(sentence.start, sentence.end);
    final end = part?.end ?? sentence.end;
    if (end == sentence.end || hasSpeech(text.substring(sentence.start, end))) {
      return (
        start: sentence.start,
        // Legacy dialogue boundaries can split a cluster of closing marks.
        end:
            end < sentence.end &&
                isSpeechTrailer(text.substring(end, sentence.end))
            ? sentence.end
            : end,
        line: part?.line,
        voice: part?.voice ?? voice,
      );
    }
    cursor = end;
  }
}
