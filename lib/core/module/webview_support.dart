import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../log.dart';
import 'module_runtime.dart';

/// Asks the platform whether it can start a WebView.
///
/// `WebViewController()` does create the native WebView, and a missing package
/// comes back as a `PlatformException`, so the constructor's catch is real.
/// This probe asks first anyway: it is cheap, it runs before any controller is
/// built, and it answers with a plain yes or no instead of a plugin error.
class WebViewSupport {
  WebViewSupport._();

  static const MethodChannel channel = MethodChannel('vesper/webview');

  static const String problemMessage =
      'This device has no working Android WebView, so modules cannot run. '
      'Install or update "Android System WebView" and open the app again.';

  static bool? _usable;

  /// Last answer, or null before the first probe.
  @visibleForTesting
  static bool? get lastKnown => _usable;

  /// True when this device can run a WebView. Unknown platforms (tests, other
  /// operating systems) answer true, so nothing new can block them.
  static Future<bool> probe({bool refresh = false}) async {
    final cached = _usable;
    if (cached != null && !refresh) return cached;
    try {
      // Never let a silent platform reply hang every module call: an answer
      // that does not arrive within a few seconds is treated as usable, and
      // the real WebView start reports its own error if there is one.
      final usable = await channel
          .invokeMethod<bool>('usable')
          .timeout(const Duration(seconds: 4), onTimeout: () => null);
      _usable = usable ?? true;
      return _usable!;
    } on MissingPluginException {
      _usable = true;
      return true;
    } on PlatformException catch (error, stack) {
      AppLog.caught('ask the platform whether a WebView works', error, stack);
      _usable = true;
      return true;
    }
  }

  /// The error to show instead of an empty module screen, when the last probe
  /// said the device has no WebView.
  static ModuleRuntimeException? get problem {
    if (_usable != false) return null;
    return ModuleRuntimeException(problemMessage);
  }

  @visibleForTesting
  static void reset() {
    _usable = null;
  }
}
