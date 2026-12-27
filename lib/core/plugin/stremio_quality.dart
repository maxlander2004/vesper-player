import 'dart:convert';
import 'dart:math' as math;

import '../models.dart';

/// Default quality window kept on Home and in the source lists.
const int kMinDefaultQuality = 480;
const int kMaxDefaultQuality = 1080;
const String kDefaultQualityRangeLabel = '480p-1080p';

final RegExp _qualityToken =
    RegExp(r'(?<![0-9])(\d{3,4})\s*p(?![a-z0-9])', caseSensitive: false);
final RegExp _fourKToken =
    RegExp(r'(?<![a-z0-9])4k(?![a-z0-9])', caseSensitive: false);

/// Every resolution written in [text], e.g. `480p`, `720p`, `1080p`, `4K`.
Set<int> qualitiesInText(String? text) {
  if (text == null || text.trim().isEmpty) return <int>{};
  final out = <int>{};
  for (final match in _qualityToken.allMatches(text)) {
    final height = int.tryParse(match.group(1)!);
    if (height != null && height >= 144) out.add(height);
  }
  if (_fourKToken.hasMatch(text)) out.add(2160);
  return out;
}

/// The highest resolution written in [text], or null when none is stated.
int? bestHeightInText(String? text) {
  final heights = qualitiesInText(text);
  if (heights.isEmpty) return null;
  return heights.reduce(math.max);
}

/// Whether a stream at [height] is inside the default 480p–1080p window.
/// Unknown heights stay visible so a source without a label is not hidden.
bool isQualityAllowed(int? height, {bool allowOutOfRange = false}) {
  if (allowOutOfRange) return true;
  if (height == null || height <= 0) return true;
  return height >= kMinDefaultQuality && height <= kMaxDefaultQuality;
}

String heightLabel(int height) => height >= 2160 ? '4K' : '${height}p';

/// Human range such as `480p-1080p`.
String qualityRangeLabel(Iterable<int> heights) {
  final list = heights.where((h) => h > 0).toList()..sort();
  if (list.isEmpty) return kDefaultQualityRangeLabel;
  if (list.first == list.last) return heightLabel(list.first);
  return '${heightLabel(list.first)}-${heightLabel(list.last)}';
}

/// Read the quality range advertised by an add-on manifest (name, description
/// or catalog text). Falls back to `480p-1080p`, the default filter window.
String addonQualityRange(Map<String, dynamic> manifest) {
  String encoded;
  try {
    encoded = jsonEncode(manifest);
  } catch (_) {
    encoded = manifest.toString();
  }
  final heights = qualitiesInText(encoded)
      .where((h) => h >= kMinDefaultQuality && h <= kMaxDefaultQuality)
      .toList()
      .toSet();
  if (heights.isEmpty) return kDefaultQualityRangeLabel;
  return qualityRangeLabel(heights);
}

/// `Name 480p-1080p`, shown before a source is opened.
String addonDisplayLabel(String name, String range) {
  final cleanName = name.trim();
  final cleanRange = range.trim().isEmpty ? kDefaultQualityRangeLabel : range.trim();
  if (cleanName.isEmpty) return cleanRange;
  return '$cleanName $cleanRange';
}

/// Drops streams whose only known resolutions are outside 480p–1080p.
List<StreamSource> filterStreamsByQuality(
  List<StreamSource> sources, {
  bool allowOutOfRange = false,
}) {
  if (allowOutOfRange) return sources;
  return sources.where((s) {
    final height = s.height ??
        bestHeightInText([s.quality, s.label, s.serverName].join(' '));
    return isQualityAllowed(height, allowOutOfRange: allowOutOfRange);
  }).toList(growable: false);
}
