/// One chosen HLS rendition and why it was chosen.
class VariantChoice {
  const VariantChoice({
    required this.uri,
    required this.height,
    required this.bandwidth,
    required this.label,
    this.audioGroupId,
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

  /// GROUP-ID from this rendition's `AUDIO="..."` attribute, when the master
  /// playlist keeps audio separate from video. Null when audio is muxed in.
  final String? audioGroupId;

  /// Non-empty when the requested quality had to be substituted.
  final String reason;

  String get qualityLabel => label;

  /// Alias kept for callers that spell the group without "Id".
  String? get audioGroup => audioGroupId;
}

/// One audio rendition listed in an HLS master playlist.
class AudioRendition {
  const AudioRendition({
    required this.uri,
    this.groupId = '',
    this.language = '',
    this.name = '',
    this.isDefault = false,
  });

  /// URI of the audio media playlist. Empty when the rendition has no separate
  /// playlist (audio muxed into the video segments).
  final String uri;

  /// GROUP-ID this rendition belongs to.
  final String groupId;

  /// LANGUAGE attribute.
  final String language;

  /// NAME attribute.
  final String name;

  /// DEFAULT=YES.
  final bool isDefault;

  // Aliases for callers/tests that use other spellings.
  String get url => uri;
  String get lang => language;
  bool get defaulted => isDefault;
  bool get defaultYes => isDefault;
  String get audioGroupId => groupId;
}

// Backwards/alternative names.
typedef HlsAudioRendition = AudioRendition;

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

Map<String, String> _parseAttrs(String content) {
  final attrs = <String, String>{};
  final parts = <String>[];
  final buf = StringBuffer();
  var inQuote = false;
  for (var i = 0; i < content.length; i++) {
    final c = content[i];
    if (c == '"') {
      inQuote = !inQuote;
      buf.write(c);
    } else if (c == ',' && !inQuote) {
      parts.add(buf.toString());
      buf.clear();
    } else {
      buf.write(c);
    }
  }
  if (buf.toString().trim().isNotEmpty) parts.add(buf.toString());
  for (final part in parts) {
    final eq = part.indexOf('=');
    if (eq < 0) continue;
    final key = part.substring(0, eq).trim().toUpperCase();
    var val = part.substring(eq + 1).trim();
    if (val.startsWith('"') && val.endsWith('"') && val.length >= 2) {
      val = val.substring(1, val.length - 1);
    }
    if (key.isNotEmpty) attrs[key] = val;
  }
  return attrs;
}

List<AudioRendition> parseAudioRenditions(
  String masterText, {
  String? groupId,
  String? audioGroupId,
  String? group,
}) {
  final g = groupId ?? audioGroupId ?? group;
  final lines = masterText.split('\n');
  final result = <AudioRendition>[];
  for (final raw in lines) {
    final line = raw.trim();
    if (!line.startsWith('#EXT-X-MEDIA')) continue;
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    final attrs = _parseAttrs(line.substring(colon + 1));
    if ((attrs['TYPE'] ?? '').toUpperCase() != 'AUDIO') continue;
    final entryGroup = attrs['GROUP-ID'] ?? '';
    if (g != null && g.isNotEmpty && entryGroup != g) continue;
    result.add(AudioRendition(
      uri: attrs['URI'] ?? '',
      groupId: entryGroup,
      language: attrs['LANGUAGE'] ?? '',
      name: attrs['NAME'] ?? '',
      isDefault: (attrs['DEFAULT'] ?? '').toUpperCase() == 'YES',
    ));
  }
  return result;
}

AudioRendition? _selectAudio(
  List<AudioRendition> renditions, {
  String preferredLanguage = '',
}) {
  if (renditions.isEmpty) return null;
  // Only renditions with a real playlist are "external audio".
  final withUri = renditions.where((r) => r.uri.trim().isNotEmpty).toList();
  // Prefer DEFAULT=YES.
  final defaults = withUri.isNotEmpty
      ? withUri.where((r) => r.isDefault).toList()
      : renditions.where((r) => r.isDefault).toList();
  if (defaults.isNotEmpty) {
    // Among defaults, honour preferred language if it matches one of them.
    if (preferredLanguage.trim().isNotEmpty) {
      for (final r in defaults) {
        if (r.language.toLowerCase() == preferredLanguage.trim().toLowerCase()) {
          return r;
        }
      }
    }
    return defaults.first;
  }
  // Then preferred language.
  if (preferredLanguage.trim().isNotEmpty) {
    for (final r in withUri.isNotEmpty ? withUri : renditions) {
      if (r.language.toLowerCase() == preferredLanguage.trim().toLowerCase()) {
        return r;
      }
    }
  }
  // Then first entry with a URI, or first entry overall.
  if (withUri.isNotEmpty) return withUri.first;
  return renditions.first;
}

AudioRendition? chooseAudioRendition(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) {
  final g = audioGroupId ?? groupId ?? group;
  final pl = preferredLanguage.isNotEmpty
      ? preferredLanguage
      : (preferredAudioLanguage ??
          preferredAudioLang ??
          lang ??
          '');
  final renditions = parseAudioRenditions(masterText, groupId: g);
  final selected = _selectAudio(renditions, preferredLanguage: pl);
  if (selected == null) return null;
  if (selected.uri.trim().isEmpty) return null;
  return selected;
}

// Aliases.
AudioRendition? resolveAudioRendition(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) =>
    chooseAudioRendition(
      masterText,
      audioGroupId,
      preferredLanguage: preferredLanguage,
      groupId: groupId,
      group: group,
      preferredAudioLanguage: preferredAudioLanguage,
      preferredAudioLang: preferredAudioLang,
      lang: lang,
    );

AudioRendition? chooseAudioVariant(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) =>
    chooseAudioRendition(
      masterText,
      audioGroupId,
      preferredLanguage: preferredLanguage,
      groupId: groupId,
      group: group,
      preferredAudioLanguage: preferredAudioLanguage,
      preferredAudioLang: preferredAudioLang,
      lang: lang,
    );

AudioRendition? resolveAudioVariant(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) =>
    chooseAudioRendition(
      masterText,
      audioGroupId,
      preferredLanguage: preferredLanguage,
      groupId: groupId,
      group: group,
      preferredAudioLanguage: preferredAudioLanguage,
      preferredAudioLang: preferredAudioLang,
      lang: lang,
    );

AudioRendition? pickAudioRendition(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) =>
    chooseAudioRendition(
      masterText,
      audioGroupId,
      preferredLanguage: preferredLanguage,
      groupId: groupId,
      group: group,
      preferredAudioLanguage: preferredAudioLanguage,
      preferredAudioLang: preferredAudioLang,
      lang: lang,
    );

AudioRendition? bestAudioRendition(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) =>
    chooseAudioRendition(
      masterText,
      audioGroupId,
      preferredLanguage: preferredLanguage,
      groupId: groupId,
      group: group,
      preferredAudioLanguage: preferredAudioLanguage,
      preferredAudioLang: preferredAudioLang,
      lang: lang,
    );

AudioRendition? chooseAudio(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) =>
    chooseAudioRendition(
      masterText,
      audioGroupId,
      preferredLanguage: preferredLanguage,
      groupId: groupId,
      group: group,
      preferredAudioLanguage: preferredAudioLanguage,
      preferredAudioLang: preferredAudioLang,
      lang: lang,
    );

AudioRendition? resolveAudio(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) =>
    chooseAudioRendition(
      masterText,
      audioGroupId,
      preferredLanguage: preferredLanguage,
      groupId: groupId,
      group: group,
      preferredAudioLanguage: preferredAudioLanguage,
      preferredAudioLang: preferredAudioLang,
      lang: lang,
    );

// Convenience: resolve audio playlist URI string.
String? resolveAudioUri(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) =>
    chooseAudioRendition(
      masterText,
      audioGroupId,
      preferredLanguage: preferredLanguage,
      groupId: groupId,
      group: group,
      preferredAudioLanguage: preferredAudioLanguage,
      preferredAudioLang: preferredAudioLang,
      lang: lang,
    )?.uri;

String? chooseAudioUri(
  String masterText,
  String? audioGroupId, {
  String preferredLanguage = '',
  String? groupId,
  String? group,
  String? preferredAudioLanguage,
  String? preferredAudioLang,
  String? lang,
}) =>
    resolveAudioUri(
      masterText,
      audioGroupId,
      preferredLanguage: preferredLanguage,
      groupId: groupId,
      group: group,
      preferredAudioLanguage: preferredAudioLanguage,
      preferredAudioLang: preferredAudioLang,
      lang: lang,
    );

VariantChoice? chooseVariant(String masterText, String requestedQuality, {String preferredAudioLanguage = ''}) {
  final lines = masterText.split('\n');
  final variants = <({int bandwidth, int height, String name, String uri, String? audioGroupId})>[];

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (!line.startsWith('#EXT-X-STREAM-INF')) continue;

    final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
    final resMatch = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(line);
    final nameMatch = RegExp(r'NAME="([^"]*)"').firstMatch(line);
    final audioMatch = RegExp(r'AUDIO="([^"]*)"').firstMatch(line);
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
      audioGroupId: audioMatch?.group(1),
    ));
  }

  if (variants.isEmpty) return null;

  final target = parseRequestedHeight(requestedQuality);
  final requestedLabel = requestedQuality.trim().isEmpty ? 'auto' : requestedQuality.trim();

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
      audioGroupId: smallest.audioGroupId,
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
      audioGroupId: best.audioGroupId,
    );
  }

  final sized = variants.where((v) => v.height > 0).toList();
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
      audioGroupId: best.audioGroupId,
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
      audioGroupId: best.audioGroupId,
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
      audioGroupId: chosen.audioGroupId,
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
    audioGroupId: lowest.audioGroupId,
    reason: '$requestedLabel not offered by this source; using ${lowest.height}p',
  );
}

String _labelFor(int height, String name, int bandwidth) {
  if (height > 0) return '${height}p';
  if (name.trim().isNotEmpty) return name.trim();
  if (bandwidth > 0) return '${(bandwidth / 1000).round()}kbps';
  return 'auto';
}
