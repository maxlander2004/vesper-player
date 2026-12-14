import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../log.dart';
import 'module_runtime.dart';

/// Asks the platform whether it can start a WebView.
///
/// A missing WebView package does not fail when the controller is created: the
/// crash happens later, on the platform thread, when the widget asks Android
/// for a real `WebView`. That exception cannot reach Dart, so the app asks the
/// Android side to build a throwaway WebView first and reports the answer.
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
      final usable = await channel.invokeMethod<bool>('usable');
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
