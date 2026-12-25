import 'models.dart';

/// Extract a resolution in pixels from a stream, without inventing one.
int? streamResolution(StreamSource source) {
  if (source.height != null && source.height! > 0) return source.height;
  for (final value in <String?>[
    source.quality,
    source.label,
    source.serverName,
  ]) {
    if (value == null) continue;
    final match = RegExp(r'(\d{3,4})\s*p', caseSensitive: false).firstMatch(value);
    if (match != null) {
      final n = int.tryParse(match.group(1)!);
      if (n != null && n > 0) return n;
    }
    final heightMatch = RegExp(r'height["\s:=]+(\d{3,4})', caseSensitive: false)
        .firstMatch(value);
    if (heightMatch != null) {
      final n = int.tryParse(heightMatch.group(1)!);
      if (n != null && n > 0) return n;
    }
  }
  return null;
}

/// Label a stream by its resolution. Unknown quality is stated plainly.
String qualityLabel(StreamSource source, int index) {
  final height = streamResolution(source);
  String base;
  if (height == null) {
    base = 'Quality ${index + 1} (unknown quality)';
  } else if (height >= 2160) {
    base = '4K';
  } else {
    base = '${height}p';
  }
  final note = (source.audio.trim().isNotEmpty)
      ? source.audio.trim()
      : (source.language?.trim().isNotEmpty == true
          ? source.language!.trim()
          : '');
  if (note.isNotEmpty) return '$base · $note';
  return base;
}

/// Underlying stream name in small print.
String streamName(StreamSource source) {
  final name = (source.serverName ?? '').trim();
  if (name.isNotEmpty) return name;
  final label = (source.label ?? '').trim();
  if (label.isNotEmpty) return label;
  return source.url;
}

/// Index of the next quality to try after a failure.
int? nextQualityIndex(
  List<String> sourceKeys,
  Set<String> failedKeys,
  int current,
) {
  for (var i = current + 1; i < sourceKeys.length; i++) {
    if (!failedKeys.contains(sourceKeys[i])) return i;
  }
  for (var i = 0; i < current; i++) {
    if (!failedKeys.contains(sourceKeys[i])) return i;
  }
  return null;
}
