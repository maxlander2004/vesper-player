import 'package:shared_preferences/shared_preferences.dart';

import 'crash_log.dart';

/// Opt-in, local-only telemetry. Nothing is uploaded; events are appended to
/// the same crash log the user can already view/clear, gated by a preference.
class Telemetry {
  Telemetry._();

  static const String _prefKey = 'telemetry_enabled';

  static Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefKey) ?? false;
  }

  static Future<void> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKey, value);
  }

  static Future<void> recordPlaybackFailure({
    required String context,
    required Object error,
    StackTrace? stack,
  }) async {
    if (!await isEnabled()) return;
    await CrashLog.record('playback failure [$context]: $error', stack);
  }
}