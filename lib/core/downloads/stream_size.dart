/// Parse Content-Length header.
int? parseContentLength(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  final n = int.tryParse(trimmed);
  if (n == null || n < 0) return null;
  return n;
}

/// Format bytes as MB or GB.
String formatBytes(int bytes) {
  if (bytes < 0) return '0 B';
  const mb = 1024 * 1024;
  const gb = 1024 * 1024 * 1024;
  if (bytes >= gb) {
    return '${(bytes / gb).toStringAsFixed(1)} GB';
  }
  if (bytes >= mb) {
    return '${(bytes / mb).toStringAsFixed(0)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
  return '$bytes B';
}

/// Size label for quality list.
bool isSizeMismatch(int? expected, int actual) {
  if (expected == null || expected <= 0) return false;
  return expected != actual;
}

String sizeLabel(int? bytes) {
  if (bytes == null) return 'Size unknown';
  return formatBytes(bytes);
}
