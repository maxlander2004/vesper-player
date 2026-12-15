import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Best-effort local crash/error log. No data leaves the device.
///
/// Dart errors arrive through [record]. A native crash (Java or Kotlin) never
/// reaches Dart, so the Android activity writes it to `native_crash.log` in
/// the app support folder, and [read] shows both in one place.
class CrashLog {
  CrashLog._();

  static File? _file;

  static Future<File> file() async {
    if (_file != null) return _file!;
    final base = await getApplicationDocumentsDirectory();
    _file = File('${base.path}/crash.log');
    return _file!;
  }

  /// The file the Android activity appends native crashes to. On Android the
  /// app support folder is the activity's `filesDir`.
  static Future<File?> nativeFile() async {
    try {
      final base = await getApplicationSupportDirectory();
      return File('${base.path}/native_crash.log');
    } on Object {
      return null;
    }
  }

  static Future<void> record(Object error, StackTrace? stack) async {
    try {
      final f = await file();
      final buffer = StringBuffer()
        ..writeln('--- ${DateTime.now().toIso8601String()} ---')
        ..writeln(error)
        ..writeln(stack ?? '')
        ..writeln();
      await f.writeAsString(buffer.toString(), mode: FileMode.append);
    } on Object {
      // Never let logging crash the app.
    }
  }

  static Future<String> read() async {
    final parts = <String>[];
    try {
      final f = await file();
      if (await f.exists()) parts.add(await f.readAsString());
    } on Object {
      // A missing or locked log is not an app error.
    }
    try {
      final native = await nativeFile();
      if (native != null && await native.exists()) {
        final text = await native.readAsString();
        if (text.trim().isNotEmpty) {
          parts.add('--- native crash (Android) ---\n$text');
        }
      }
    } on Object {
      // Best effort.
    }
    return parts.where((s) => s.trim().isNotEmpty).join('\n');
  }

  static Future<void> clear() async {
    for (final f in <File?>[await _safeFile(), await nativeFile()]) {
      try {
        if (f != null && await f.exists()) await f.delete();
      } on Object {
        // Best effort: a missing or locked log is not an app error.
      }
    }
  }

  static Future<File?> _safeFile() async {
    try {
      return await file();
    } on Object {
      return null;
    }
  }
}
