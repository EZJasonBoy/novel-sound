import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'audio_preferences.dart';
import 'legado_http_tts_rule.dart';
import 'platform_capabilities.dart';

/// Persisted user-defined HTTP speech rules and the currently selected source.
class LegadoHttpTtsStore extends ChangeNotifier {
  LegadoHttpTtsStore._();

  static final instance = LegadoHttpTtsStore._();
  static const _rulesKey = 'legado_http_tts_rules_v1';
  static const _selectedKey = 'legado_http_tts_selected_v1';

  List<LegadoHttpTtsRule> _rules = const [];
  String? _selectedId;
  bool _loaded = false;
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();

  List<LegadoHttpTtsRule> get rules => _rules;
  String? get selectedId => _selectedId;
  bool get hasRules => _rules.isNotEmpty;

  LegadoHttpTtsRule? get selectedRule {
    final id = _selectedId;
    if (id == null) return null;
    for (final rule in _rules) {
      if (rule.id == id) return rule;
    }
    return null;
  }

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_rulesKey);
      final parsed = <LegadoHttpTtsRule>[];
      if (raw != null && raw.isNotEmpty) {
        final values = jsonDecode(raw);
        if (values is List) {
          for (final value in values) {
            if (value is Map) {
              try {
                parsed.add(LegadoHttpTtsRule.fromJson(value));
              } on FormatException {
                // One malformed saved rule must not hide the remaining rules.
              }
            }
          }
        }
      }
      _rules = List.unmodifiable(parsed);
      final selected = preferences.get(_selectedKey);
      _selectedId =
          selected is String && _rules.any((rule) => rule.id == selected)
          ? selected
          : null;
      _loaded = true;
    } catch (_) {
      _rules = const [];
      _selectedId = null;
      _loaded = true;
    } finally {
      _loading = null;
      notifyListeners();
    }
  }

  Future<void> saveRule(LegadoHttpTtsRule rule) => _merge([rule], manual: true);

  /// Merge imports by ID; existing records keep their order and selection.
  Future<void> importRules(List<LegadoHttpTtsRule> imported) =>
      _merge(imported);

  Future<void> _merge(
    List<LegadoHttpTtsRule> imported, {
    bool manual = false,
  }) => _enqueue(() async {
    final next = [..._rules];
    for (final rule in imported) {
      rule.validate();
      final index = next.indexWhere((existing) => existing.id == rule.id);
      if (index < 0) {
        next.add(rule);
      } else {
        if (!manual &&
            _selectedId == rule.id &&
            next[index].urlRule != rule.urlRule) {
          throw const FormatException('导入会替换默认朗读服务，请先手动更换或删除默认规则');
        }
        next[index] = rule;
      }
    }
    // Only an explicit save may choose a rule. Importing even a single
    // record after a deletion must not re-enable remote speech.
    await _persist(
      next,
      selectedId: _selectedId ?? (manual ? imported.single.id : null),
    );
  });

  Future<void> select(String id) => _enqueue(() async {
    if (!_rules.any((rule) => rule.id == id)) {
      throw const FormatException('找不到所选 HTTP 朗读规则');
    }
    await _persist(_rules, selectedId: id);
  });

  Future<void> delete(String id) => _enqueue(() async {
    final wasSelected = _selectedId == id;
    final next = _rules.where((rule) => rule.id != id).toList();
    if (next.length == _rules.length) return;
    await _persist(next, selectedId: wasSelected ? null : _selectedId);
    if (!wasSelected || !supportsSystemTts) return;
    final prefs = AudioPreferences.instance;
    await prefs.load();
    if (prefs.listenEngine.value == ListenEngine.http) {
      await prefs.setListenEngine(ListenEngine.system);
    }
  });

  // Serialize reads with writes too. A concurrent import must not restore a
  // deleted source from a snapshot taken before the delete was persisted.
  Future<void> _enqueue(Future<void> Function() action) {
    final write = _writes.then((_) async {
      await load();
      await action();
    });
    _writes = write.catchError((Object _) {});
    return write;
  }

  Future<void> _persist(
    List<LegadoHttpTtsRule> next, {
    required String? selectedId,
  }) async {
    final preferences = await SharedPreferences.getInstance();
    final encoded = jsonEncode([for (final rule in next) rule.toJson()]);
    if (!await preferences.setString(_rulesKey, encoded)) {
      throw StateError('HTTP 朗读规则保存失败');
    }
    final selectedSaved = selectedId == null
        ? await preferences.remove(_selectedKey)
        : await preferences.setString(_selectedKey, selectedId);
    if (!selectedSaved) {
      throw StateError('HTTP 朗读默认规则保存失败');
    }
    _rules = List.unmodifiable(next);
    _selectedId = selectedId;
    _loaded = true;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _rules = const [];
    _selectedId = null;
    _loaded = false;
    _loading = null;
    _writes = Future<void>.value();
  }
}
