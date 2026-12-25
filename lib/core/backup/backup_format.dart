import 'dart:convert';

const int backupFormatVersion = 2;

class BackupFormatException implements Exception {
  BackupFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Encode a backup payload.
String encodeBackup(Map<String, dynamic> data) {
  final payload = <String, dynamic>{'version': backupFormatVersion, ...data};
  return const JsonEncoder.withIndent('  ').convert(payload);
}

/// Decode and validate a backup payload. Throws if the version is newer.
Map<String, dynamic> decodeBackup(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! Map<String, dynamic>) {
    throw BackupFormatException('Backup file is not a JSON object.');
  }
  final version = decoded['version'];
  if (version is! int) {
    throw BackupFormatException('Unsupported backup version: $version');
  }
  if (version > backupFormatVersion) {
    throw BackupFormatException(
      'This backup is from a newer app version.',
    );
  }
  if (version < 1) {
    throw BackupFormatException('Unsupported backup version: $version');
  }
  return decoded;
}
