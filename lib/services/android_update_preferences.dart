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
    if (schedule == null || schedule.length < 2) return true;
    final last = int.tryParse(schedule.first);
    final next = int.tryParse(schedule[1]);
    // Don't lock out updates if the device clock was corrected backwards.
    final time = now.millisecondsSinceEpoch;
    return last == null || next == null || time < last || time >= next;
  }

  Future<void> recordCheck(DateTime now, AndroidUpdateResult result) async {
    final backoff = switch (result.status) {
      UpdateStatus.unavailable ||
      UpdateStatus.unverified ||
      UpdateStatus.rateLimited => true,
      _ => false,
    };
    var next = now.add(backoff ? const Duration(minutes: 30) : interval);
    final retry = result.retryAt;
    if (retry != null && retry.isAfter(next)) next = retry;
    await save(
      _prefs,
      () => _prefs.setStringList(_scheduleKey, [
        now.millisecondsSinceEpoch.toString(),
        next.millisecondsSinceEpoch.toString(),
        if (backoff || retry != null) 'backoff',
      ]),
    );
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

  // SharedPreferences mutates the process-wide cache before disk I/O.
  // A failed write must not affect the next dialog or startup in this process.
  static Future<bool> save(
    SharedPreferences prefs,
    Future<bool> Function() write,
  ) async {
    try {
      if (await write()) return true;
    } on Exception {
      // A platform error and a false return both require a cache refresh.
    }
    await prefs.reload();
    return false;
  }

  Future<bool> ignore(AndroidApk apk) => save(
    _prefs,
    () => _prefs.setString(_ignoredKey, '${apk.digest}|${apk.version}'),
  );

  Future<bool> restore() async {
    final schedule = _prefs.getStringList(_scheduleKey);
    // Only reset a regular reminder. Older two-field schedules lacked a
    // backoff marker, so preserve deadlines other than the normal interval.
    final last = schedule != null && schedule.length == 2
        ? int.tryParse(schedule.first)
        : null;
    final regular =
        schedule != null &&
        last != null &&
        int.tryParse(schedule.last) == last + interval.inMilliseconds;
    if (regular && !await save(_prefs, () => _prefs.remove(_scheduleKey))) {
      return false;
    }
    if (await save(_prefs, () => _prefs.remove(_ignoredKey))) return true;
    // Undo the first write unless another check already supplied a deadline.
    if (regular && !_prefs.containsKey(_scheduleKey)) {
      await save(_prefs, () => _prefs.setStringList(_scheduleKey, schedule));
    }
    return false;
  }
}
