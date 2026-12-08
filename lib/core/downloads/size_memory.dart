import 'dart:convert';

/// Exact sizes learned from finished downloads, keyed by host+path+quality.
///
/// A signed URL's query changes between sessions, so the key deliberately drops
/// it; the quality keeps a 480p download from answering for a 720p request.
/// Bounded so the setting row cannot grow without limit.
class SizeMemory {
  SizeMemory._();

  static const int maxEntries = 200;
  static const String settingKey = 'size_memory';

  static final Map<String, int> _sizes = <String, int>{};

  static String keyOf(String url, String quality) {
    final uri = Uri.tryParse(url);
    final host = uri?.host ?? '';
    final path = uri?.path ?? url;
    final q = quality.trim().isEmpty ? 'auto' : quality.trim().toLowerCase();
    return '$host$path|$q';
  }

  static int? lookup(String url, String quality) => _sizes[keyOf(url, quality)];

  static void remember(String url, String quality, int bytes) {
    if (bytes <= 0) return;
    final key = keyOf(url, quality);
    _sizes.remove(key);
    _sizes[key] = bytes;
    while (_sizes.length > maxEntries) {
      _sizes.remove(_sizes.keys.first);
    }
  }

  static String encode() => jsonEncode(_sizes);

  static void hydrate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (value is int && value > 0) {
          _sizes[entry.key.toString()] = value;
        }
      }
    } catch (_) {
      // Corrupt memory is simply dropped.
    }
  }

  static void clearForTest() => _sizes.clear();
}
