/// One chosen HLS rendition and why it was chosen.
class VariantChoice {
  const VariantChoice({
    required this.uri,
    required this.height,
    required this.bandwidth,
    required this.label,
    this.reason = '',
  });

  /// Resolved (or raw) URI of the media playlist for this rendition.
  final String uri;

  /// Height in pixels parsed from RESOLUTION, never from a non-numeric label.
  final int height;

  /// BANDWIDTH declared for this rendition only.
  final int bandwidth;

  /// Human label, e.g. `720p`.
  final String label;

  /// Non-empty when the requested quality had to be substituted.
  final String reason;

  String get qualityLabel => label;
}

/// Parses a requested quality into a height. Only real `NNNp` labels count;
/// a label such as `HD-2` yields 0.
int parseRequestedHeight(String quality) {
  final q = quality.trim().toLowerCase();
  if (q == 'auto' || q == 'best' || q.isEmpty) return 0;
  final match = RegExp(r'(\d{3,4})\s*p\b').firstMatch(q);
  if (match != null) return int.tryParse(match.group(1)!) ?? 0;
  // Some callers pass "720" without the trailing p.
  final bare = RegExp(r'^(\d{3,4})$').firstMatch(q);
  if (bare != null) return int.tryParse(bare.group(1)!) ?? 0;
  return 0;
}

/// Height from a rendition label such as `720p`. Returns 0 for labels like
/// `HD-2` that do not contain a real height.
int parseLabelHeight(String label) {
  final match = RegExp(r'(\d{3,4})\s*p\b', caseSensitive: false).firstMatch(label);
  if (match == null) return 0;
  return int.tryParse(match.group(1)!) ?? 0;
}

VariantChoice? chooseVariant(String masterText, String requestedQuality) {
  final lines = masterText.split('\n');
  final variants = <({int bandwidth, int height, String name, String uri})>[];

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (!line.startsWith('#EXT-X-STREAM-INF')) continue;

    final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
    final resMatch = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(line);
    final nameMatch = RegExp(r'NAME="([^"]*)"').firstMatch(line);
    final bandwidth = int.tryParse(bwMatch?.group(1) ?? '') ?? 0;
    final height = resMatch != null
        ? (int.tryParse(resMatch.group(2)!) ?? 0)
        : parseLabelHeight(nameMatch?.group(1) ?? '');
    String? uri;
    for (var j = i + 1; j < lines.length; j++) {
      final candidate = lines[j].trim();
      if (candidate.isEmpty || candidate.startsWith('#')) continue;
      uri = candidate;
      break;
    }
    if (uri == null || uri.isEmpty) continue;
    variants.add((
      bandwidth: bandwidth,
      height: height,
      name: nameMatch?.group(1) ?? '',
      uri: uri,
    ));
  }

  if (variants.isEmpty) return null;

  final target = parseRequestedHeight(requestedQuality);
  final requestedLabel = requestedQuality.trim().isEmpty ? 'auto' : requestedQuality.trim();

  // Auto/best or an unparseable request picks the highest bandwidth.
  // A request for the smallest rendition picks the lowest bandwidth. This
  // must run BEFORE the auto/best branch, which would otherwise swallow
  // these labels and return the biggest file.
  final lowered = requestedQuality.trim().toLowerCase();
  if (lowered == 'smallest' || lowered == 'lowest' || lowered == 'data saver') {
    final smallest = variants.reduce(
      (a, b) => a.bandwidth <= b.bandwidth ? a : b,
    );
    return VariantChoice(
      uri: smallest.uri,
      height: smallest.height,
      bandwidth: smallest.bandwidth,
      label: _labelFor(smallest.height, smallest.name, smallest.bandwidth),
    );
  }

  if (target == 0 &&
      (requestedQuality.trim().isEmpty ||
          requestedQuality.trim().toLowerCase() == 'auto' ||
          requestedQuality.trim().toLowerCase() == 'best')) {
    final best = variants.reduce(
      (a, b) => a.bandwidth >= b.bandwidth ? a : b,
    );
    return VariantChoice(
      uri: best.uri,
      height: best.height,
      bandwidth: best.bandwidth,
      label: _labelFor(best.height, best.name, best.bandwidth),
    );
  }

  final sized = variants.where((v) => v.height > 0).toList();
  // If no rendition declares a height, a request for a specific quality must
  // not silently turn into the biggest file: take the smallest stream instead
  // and say so. Auto/best still takes the highest bandwidth.
  if (sized.isEmpty) {
    final smallest = variants.reduce(
      (a, b) => a.bandwidth <= b.bandwidth ? a : b,
    );
    final best = target > 0 ? smallest : variants.reduce(
      (a, b) => a.bandwidth >= b.bandwidth ? a : b,
    );
    return VariantChoice(
      uri: best.uri,
      height: best.height,
      bandwidth: best.bandwidth,
      label: _labelFor(best.height, best.name, best.bandwidth),
      reason: target > 0
          ? '$requestedLabel not offered by this source; using the smallest stream (${_labelFor(best.height, best.name, best.bandwidth)})'
          : '',
    );
  }

  if (target <= 0) {
    final best = sized.reduce(
      (a, b) => a.bandwidth >= b.bandwidth ? a : b,
    );
    return VariantChoice(
      uri: best.uri,
      height: best.height,
      bandwidth: best.bandwidth,
      label: _labelFor(best.height, best.name, best.bandwidth),
    );
  }

  final atOrBelow = sized.where((v) => v.height <= target).toList()
    ..sort((a, b) => b.height.compareTo(a.height));
  if (atOrBelow.isNotEmpty) {
    final chosen = atOrBelow.first;
    final reason = chosen.height < target
        ? '$requestedLabel not offered by this source; using ${chosen.height}p'
        : '';
    return VariantChoice(
      uri: chosen.uri,
      height: chosen.height,
      bandwidth: chosen.bandwidth,
      label: '${chosen.height}p',
      reason: reason,
    );
  }

  final lowest = sized.reduce(
    (a, b) => a.height <= b.height ? a : b,
  );
  return VariantChoice(
    uri: lowest.uri,
    height: lowest.height,
    bandwidth: lowest.bandwidth,
    label: '${lowest.height}p',
    reason: '$requestedLabel not offered by this source; using ${lowest.height}p',
  );
}

String _labelFor(int height, String name, int bandwidth) {
  if (height > 0) return '${height}p';
  if (name.trim().isNotEmpty) return name.trim();
  if (bandwidth > 0) return '${(bandwidth / 1000).round()}kbps';
  return 'auto';
}
