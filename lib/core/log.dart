import 'package:flutter/foundation.dart';

/// Turns a caught-and-ignored error into a log line that names the step.
///
/// Before this, failures in cleanup, progress saving and notification updates
/// vanished. Nothing user-visible changes: the step still continues, but the
/// reason is now in the run log.
class AppLog {
  AppLog._();

  /// Set to false in tests that assert on other output.
  static bool enabled = true;

  static void caught(String step, Object error, [StackTrace? stack]) {
    if (!enabled) return;
    debugPrint('[AppLog] $step failed: $error');
    if (stack != null && kDebugMode) {
      debugPrint('$stack');
    }
  }
}
