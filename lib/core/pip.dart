import 'package:flutter/services.dart';

/// Thin wrapper around the native Picture-in-Picture entry point.
class PictureInPicture {
  PictureInPicture._();

  static const MethodChannel _channel = MethodChannel('vesper/pip');

  static Future<bool> isSupported() async {
    try {
      final result = await _channel.invokeMethod<bool>('isPipSupported');
      return result ?? false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> enter() async {
    try {
      final result = await _channel.invokeMethod<bool>('enterPip');
      return result ?? false;
    } on PlatformException {
      return false;
    }
  }
}