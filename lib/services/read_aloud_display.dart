import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-wide player presentation, independent of the current book and voice.
/// The keys are also used to identify controls in widget tests.
enum ReadAloudOption {
  liquid(true),
  autoHide(false),
  pages(true),
  cover(true),
  bookName(true),
  subtitle(true),
  simple(false),
  separateSides(true),
  reveal(false);

  const ReadAloudOption(this.initial);
  final bool initial;
}

enum DialogueScale {
  avatar(32, 52, 40, 5),
  font(14, 23, 17, 9),
  transparency(0, 100, 80, 100);

  const DialogueScale(this.min, this.max, this.initial, this.steps);
  final int min, max, initial, steps;
}

class ReadAloudDisplay extends ChangeNotifier {
  final _options = <ReadAloudOption, bool>{};
  final _scales = <DialogueScale, int>{};
  static const _prefix = 'read_aloud_display_v1_';
  late final Future<SharedPreferences> _preferences =
      SharedPreferences.getInstance();
  bool _disposed = false;
  bool operator [](ReadAloudOption key) => _options[key] ?? key.initial;
  int scale(DialogueScale key) => _scales[key] ?? key.initial;
  bool get liquid => this[ReadAloudOption.liquid];

  Future<void> load() async {
    final prefs = await _preferences;
    if (_disposed) return;
    for (final key in ReadAloudOption.values) {
      final saved = prefs.get('$_prefix${key.name}');
      if (saved is bool) _options.putIfAbsent(key, () => saved);
    }
    for (final key in DialogueScale.values) {
      final saved = prefs.get('$_prefix${key.name}');
      if (saved is int) {
        _scales.putIfAbsent(key, () => saved.clamp(key.min, key.max));
      }
    }
    notifyListeners();
  }

  Future<void> set(ReadAloudOption key, bool value) async {
    if (_disposed) return;
    final before = this[key];
    _options[key] = value;
    notifyListeners();
    try {
      if (!await (await _preferences).setBool('$_prefix${key.name}', value)) {
        throw StateError('显示设置保存失败');
      }
    } catch (_) {
      if (!_disposed && this[key] == value) {
        _options[key] = before;
        notifyListeners();
      }
      rethrow;
    }
  }

  void preview(DialogueScale key, int value) {
    if (_disposed) return;
    _scales[key] = value.clamp(key.min, key.max);
    notifyListeners();
  }

  Future<void> saveScale(DialogueScale key) async {
    final prefs = await _preferences;
    if (!await prefs.setInt('$_prefix${key.name}', scale(key))) {
      throw StateError('对白设置保存失败');
    }
  }

  Future<void> resetDialogue() async {
    for (final key in DialogueScale.values) {
      preview(key, key.initial);
    }
    await Future.wait([
      for (final key in [ReadAloudOption.separateSides, ReadAloudOption.reveal])
        set(key, key.initial),
      for (final key in DialogueScale.values) saveScale(key),
    ]);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
