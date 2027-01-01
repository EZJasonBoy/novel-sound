import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_channel.dart';

/// 小爱同学贡献的系统主题字体方案。每个应用会话最多注册一次，
/// 系统换字体后重启应用重新识别。缺少原生支持时沿用 Flutter 默认映射。
class SystemThemeFont {
  static const _channel = AppMethodChannel('fqapp/system_font');
  static const familyName = 'FqSystemThemeFont';
  static const maxBytes = 24 * 1024 * 1024;

  Future<String?>? _request;
  Future<String?> load() => _request ??= _load();

  Future<String?> _load() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final bytes = await _channel
          .invokeMethod<Uint8List>('load')
          .timeout(const Duration(seconds: 5));
      if (bytes == null || bytes.length < 12 || bytes.length > maxBytes) {
        return null;
      }
      final data = ByteData.sublistView(bytes);
      // TrueType, OpenType or a collection with its default face.
      if (!const {
        0x00010000,
        0x4f54544f,
        0x74746366,
      }.contains(data.getUint32(0))) {
        return null;
      }
      final loader = FontLoader(familyName)..addFont(Future.value(data));
      await loader.load();
      return familyName;
    } on Exception {
      return null;
    }
  }
}
