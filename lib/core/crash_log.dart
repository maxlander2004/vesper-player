import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Best-effort local crash/error log. No data leaves the device.
class CrashLog {
  CrashLog._();

  static File? _file;

  static Future<File> file() async {
    if (_file != null) return _file!;
    final base = await getApplicationDocumentsDirectory();
    _file = File('${base.path}/crash.log');
    return _file!;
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
    try {
      final f = await file();
      if (!await f.exists()) return '';
      return await f.readAsString();
    } on Object {
      return '';
    }
  }

  static Future<void> clear() async {
    try {
      final f = await file();
      if (await f.exists()) await f.delete();
    } on Object {
      // Best effort: a missing or locked log is not an app error.
    }
  }
}