import 'package:shared_preferences/shared_preferences.dart';

import 'android_update_check.dart';
import 'app_update_models.dart';

/// Startup and ignore decisions belong to the selected feed. The same preview
/// version can be rebuilt with a different APK, so only the digest suppresses it.
class AndroidUpdatePreferences {
  AndroidUpdatePreferences(this._prefs, bool preview)
    : _channel = preview ? 'preview' : 'release',
      interval = Duration(hours: preview ? 6 : 24);

  final SharedPreferences _prefs;
  final String _channel;
  final Duration interval;
  String get _scheduleKey => 'android_update_schedule_$_channel';
  String get _ignoredKey => 'android_update_ignored_$_channel';

  bool isDue(DateTime now) {
    final schedule = _prefs.getStringList(_scheduleKey);
    if (schedule == null || schedule.length != 2) return true;
    final last = int.tryParse(schedule.first);
    final next = int.tryParse(schedule.last);
    // Don't lock out updates if the device clock was corrected backwards.
    final time = now.millisecondsSinceEpoch;
    return last == null || next == null || time < last || time >= next;
  }

  Future<void> recordCheck(DateTime now, AndroidUpdateResult result) async {
    final delay = switch (result.status) {
      UpdateStatus.unavailable ||
      UpdateStatus.unverified ||
      UpdateStatus.rateLimited => const Duration(minutes: 30),
      _ => interval,
    };
    var next = now.add(delay);
    final retry = result.retryAt;
    if (retry != null && retry.isAfter(next)) next = retry;
    await _prefs.setStringList(_scheduleKey, [
      now.millisecondsSinceEpoch.toString(),
      next.millisecondsSinceEpoch.toString(),
    ]);
  }

  // Earlier builds stored just the digest. Keep those choices restorable.
  ({String digest, String? version})? get ignored {
    final saved = _prefs.getString(_ignoredKey);
    if (saved == null || saved.isEmpty) return null;
    final fields = saved.split('|');
    return (
      digest: fields.first,
      version: fields.length == 2 ? fields.last : null,
    );
  }

  Future<bool> ignore(AndroidApk apk) =>
      _prefs.setString(_ignoredKey, '${apk.digest}|${apk.version}');

  Future<bool> restore() async {
    // Allow the next startup to check this feed even within the old interval.
    if (!await _prefs.remove(_scheduleKey)) return false;
    return _prefs.remove(_ignoredKey);
  }
}
