import 'package:flutter/services.dart';

class Casting {
  Casting._();

  static const MethodChannel _channel = MethodChannel('vesper/cast');

  static Future<bool> isAvailable() async {
    try {
      final result = await _channel.invokeMethod<bool>('isCastAvailable');
      return result ?? false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> showCastDialog() async {
    try {
      await _channel.invokeMethod<void>('showCastDialog');
    } on PlatformException {
      // Not available; callers should gate on isAvailable().
    }
  }
}