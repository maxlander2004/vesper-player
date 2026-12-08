import 'package:flutter/services.dart';

/// Thin wrapper around the native Picture-in-Picture entry point.
///
/// Every call is best-effort: a build without the native handler must never
/// throw out of a button press.
class PictureInPicture {
  PictureInPicture._();

  static const MethodChannel _channel = MethodChannel('vesper/pip');

  static bool? _supported;

  static Future<bool> isSupported() async {
    final cached = _supported;
    if (cached != null) return cached;
    try {
      final result = await _channel.invokeMethod<bool>('isPipSupported');
      return _supported = result ?? false;
    } on MissingPluginException {
      return _supported = false;
    } on PlatformException {
      return _supported = false;
    } on Object {
      return _supported = false;
    }
  }

  static Future<bool> enter() async {
    try {
      final result = await _channel.invokeMethod<bool>('enterPip');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on Object {
      return false;
    }
  }

  /// Lets the native side auto-enter PiP when the user leaves the app (home
  /// button) while a video is playing.
  static Future<void> setPlaying(bool playing) async {
    try {
      await _channel.invokeMethod<void>('setPlaying', playing);
    } on MissingPluginException {
      // No native side in this build; nothing to do.
    } on PlatformException {
      // Ignore: PiP auto-entry is optional.
    } on Object {
      // Ignore.
    }
  }
}
