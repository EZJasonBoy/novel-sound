import 'package:shared_preferences/shared_preferences.dart';

/// A session takes a snapshot. Never persist a runtime fallback here.
enum NarrationMode {
  smart('智能模式'),
  file('文件合成'),
  direct('系统直读');

  const NarrationMode(this.label);
  final String label;
  static const key = 'tts.android.narrationMode';

  static Future<NarrationMode> load() async {
    final value = (await SharedPreferences.getInstance()).get(key);
    return values.where((mode) => mode.name == value).firstOrNull ?? smart;
  }

  Future<void> save() async {
    if (!await (await SharedPreferences.getInstance()).setString(key, name)) {
      throw StateError('朗读模式保存失败');
    }
  }
}
