import 'dart:async';

import 'package:dio/dio.dart';

/// Result of probing a downloadable URL for its total size.
class ProbeResult {
  const ProbeResult({
    required this.total,
    required this.isEstimate,
    required this.source,
    required this.debugLog,
  });

  /// Total size in bytes, or 0 when unknown.
  final int total;

  /// Whether [total] is an estimate (e.g. HLS).
  final bool isEstimate;

  /// Where the total came from: HEAD / Range / response / HLS estimate / label / none.
  final String source;

  final String debugLog;
}

/// Parses the total from a Content-Range header such as
/// `bytes 0-0/1500000000`. Returns null when missing or `*`.
int? parseContentRangeTotal(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (!trimmed.contains('/')) return null;
  final tail = trimmed.split('/').last.trim();
  if (tail == '*' || tail.isEmpty) return null;
  return int.tryParse(tail);
}

/// Parses a human-readable size label such as "1.4 GB" or "720 MB" into bytes.
int? parseSizeLabel(String? text) {
  if (text == null || text.trim().isEmpty) return null;
  final regex = RegExp(r'([0-9]+(?:\.[0-9]+)?)\s*(B|KB|MB|GB|TB)',
      caseSensitive: false);
  final match = regex.firstMatch(text);
  if (match == null) return null;
  final value = double.tryParse(match.group(1)!);
  if (value == null || value <= 0) return null;
  final unit = match.group(2)!.toUpperCase();
  const factors = <String, double>{
    'B': 1,
    'KB': 1024,
    'MB': 1024 * 1024,
    'GB': 1024 * 1024 * 1024,
    'TB': 1024 * 1024 * 1024 * 1024,
  };
  final factor = factors[unit];
  if (factor == null) return null;
  return (value * factor).round();
}

/// Headers used for *playback* (media_kit/mpv). Separate from downloads:
/// Referer is never defaulted to the stream URL itself.
Map<String, String> playbackHeaders(Map<String, String> pluginHeaders, String url) {
  final result = Map<String, String>.from(pluginHeaders);
  // Plugin-supplied Referer/Origin presence, captured before we add defaults.
  final pluginHadReferer = pluginHeaders.keys
      .any((k) => k.toLowerCase() == 'referer');
  final pluginHadOrigin = pluginHeaders.keys
      .any((k) => k.toLowerCase() == 'origin');

  result.putIfAbsent(
    'User-Agent',
    () => 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
  );

  if (!pluginHadReferer &&
      !result.keys.any((k) => k.toLowerCase() == 'referer')) {
    final uri = Uri.tryParse(url);
    if (uri != null && uri.host.isNotEmpty) {
      result['Referer'] = '${uri.scheme}://${uri.host}/';
    }
  }

  // Only send Origin when the plugin supplied it or a Referer exists.
  final refererExists = result.keys.any((k) => k.toLowerCase() == 'referer');
  if (pluginHadOrigin || refererExists) {
    if (!result.keys.any((k) => k.toLowerCase() == 'origin')) {
      String? origin;
      if (pluginHadReferer) {
        final ref = pluginHeaders.entries
            .firstWhere((e) => e.key.toLowerCase() == 'referer')
            .value;
        final ru = Uri.tryParse(ref);
        if (ru != null && ru.host.isNotEmpty) {
          origin = '${ru.scheme}://${ru.host}';
        }
      }
      origin ??= (Uri.tryParse(url)?.host.isNotEmpty == true)
          ? '${Uri.parse(url).scheme}://${Uri.parse(url).host}'
          : null;
      if (origin != null) result['Origin'] = origin;
    }
  }
  // If plugin did not supply Origin and no Referer existed originally, ensure
  // we did not synthesize an Origin from a defaulted Referer.
  if (!pluginHadOrigin && !pluginHadReferer) {
    result.removeWhere((k, _) => k.toLowerCase() == 'origin');
  }
  return result;
}

/// Merges plugin headers with the standard Referer/Origin/User-Agent defaults.
Map<String, String> mergedDownloadHeaders(Map<String, String> pluginHeaders, String url) {
  final result = Map<String, String>.from(pluginHeaders);
  final uri = Uri.tryParse(url);
  // Never default Referer to the URL being requested (it may be a segment's
  // own URL). Default only to the origin, and only when the plugin did not
  // supply one.
  if (uri != null && uri.host.isNotEmpty) {
    result.putIfAbsent('Referer', () => '${uri.scheme}://${uri.host}/');
    result.putIfAbsent('Origin', () => '${uri.scheme}://${uri.host}');
  }
  result.putIfAbsent(
    'User-Agent',
    () => 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
  );
  return result;
}

String _decodeHtmlEntities(String value) => value
    .replaceAll('&amp;', '&')
    .replaceAll('&#38;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>');

/// Finds a playable media URL inside an HTML page.
///
/// Some hosts answer a download with their player/embed page instead of the
/// file. That page usually still names the real stream in a player config, a
/// `<source>`/`<video>` tag, a bare `.m3u8`/`.mp4` URL, or a JS redirect.
/// Returns null when the page really is just an error page.
String? extractMediaUrlFromHtml(String html) {
  if (html.trim().isEmpty) return null;
  // JSON escapes slashes; match against the unescaped form.
  final text = html.replaceAll(r'\/', '/');
  final patterns = <RegExp>[
    RegExp(
      r'''(?:file|src|url|source|videoUrl|playUrl|hls)\s*[:=]\s*["']([^"']+\.(?:m3u8|mp4)[^"']*)["']''',
      caseSensitive: false,
    ),
    RegExp(r'''<source[^>]+src=["']([^"']+)["']''', caseSensitive: false),
    RegExp(r'''<video[^>]+src=["']([^"']+)["']''', caseSensitive: false),
    RegExp(r'''(https?://[^"'\s<>]+?\.m3u8[^"'\s<>]*)'''),
    RegExp(r'''(https?://[^"'\s<>]+?\.mp4[^"'\s<>]*)'''),
    RegExp(
      r'''(?:location\.href|location\.replace\s*\(|location\s*=)\s*["']([^"']+)["']''',
      caseSensitive: false,
    ),
  ];
  for (final pattern in patterns) {
    final match = pattern.firstMatch(text);
    if (match == null) continue;
    var value = _decodeHtmlEntities(match.group(1)!.trim());
    if (value.isEmpty) continue;
    if (value.startsWith('//')) value = 'https:$value';
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return value;
    }
  }
  return null;
}

String _resolve(String base, String reference) {
  if (reference.startsWith('http://') || reference.startsWith('https://')) {
    return reference;
  }
  return Uri.parse(base).resolve(reference).toString();
}

/// One rendition listed in an HLS master playlist.
class HlsVariant {
  const HlsVariant({
    required this.bandwidth,
    required this.height,
    required this.uri,
  });

  final int bandwidth;
  final int height;
  final String uri;

  /// Human label for the rendition, e.g. `720p`.
  String get qualityLabel {
    if (height > 0) return '${height}p';
    if (bandwidth > 0) return '${(bandwidth / 1000).round()}kbps';
    return 'auto';
  }
}

List<HlsVariant> parseHlsVariants(String master) {
  final lines = master.split('\n');
  final variants = <HlsVariant>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
    final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
    final resMatch = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(line);
    final bandwidth = int.tryParse(bwMatch?.group(1) ?? '') ?? 0;
    final height = int.tryParse(resMatch?.group(2) ?? '') ?? 0;
    for (var j = i + 1; j < lines.length; j++) {
      final candidate = lines[j].trim();
      if (candidate.isEmpty || candidate.startsWith('#')) continue;
      variants.add(HlsVariant(
        bandwidth: bandwidth,
        height: height,
        uri: candidate,
      ));
      break;
    }
  }
  return variants;
}

/// Pick the rendition closest to [quality] without going above it whenever a
/// rendition at or below the target exists. This makes a 320p request really
/// download 320p (or the next lower rendition), never a 720p stream.
HlsVariant? pickHlsVariant(String master, String quality) {
  final variants = parseHlsVariants(master);
  if (variants.isEmpty) return null;
  final q = quality.toLowerCase();
  if (q == 'best' || q == 'auto' || q.isEmpty) {
    variants.sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
    return variants.first;
  }
  // Use the leading number so a label like "720p · 320 requested" still maps
  // to a real rendition height.
  final target = int.tryParse(RegExp(r'\d+').firstMatch(q)?.group(0) ?? '') ?? 0;
  if (target <= 0) {
    variants.sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
    return variants.first;
  }
  final sized = variants.where((v) => v.height > 0).toList();
  if (sized.isEmpty) {
    variants.sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
    return variants.first;
  }
  final atOrBelow = sized.where((v) => v.height <= target).toList()
    ..sort((a, b) => b.height.compareTo(a.height));
  if (atOrBelow.isNotEmpty) return atOrBelow.first;
  // Nothing at or below the target: take the smallest rendition available so
  // the download is as close to the request as the stream allows.
  sized.sort((a, b) => a.height.compareTo(b.height));
  return sized.first;
}

String? _pickVariant(String master, String quality) =>
    pickHlsVariant(master, quality)?.uri;

/// Pure computation of an HLS size estimate from already-fetched playlist text.
int? estimateHlsSizeFromText({
  required String masterText,
  String? variantText,
  String quality = 'auto',
}) {
  var text = masterText;
  int? bandwidth;
  if (text.contains('#EXT-X-STREAM-INF')) {
    final variantUri = _pickVariant(text, quality);
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
      String? uri;
      for (var j = i + 1; j < lines.length; j++) {
        final cand = lines[j].trim();
        if (cand.isEmpty || cand.startsWith('#')) continue;
        uri = cand;
        break;
      }
      if (variantUri != null && uri != variantUri) continue;
      final m = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
      bandwidth = int.tryParse(m?.group(1) ?? '');
      if (bandwidth != null) break;
    }
    if (variantText != null) {
      text = variantText;
    }
  }

  final durations = <double>[];
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (t.startsWith('#EXTINF')) {
      final m = RegExp(r'#EXTINF:([0-9.]+)').firstMatch(t);
      durations.add(double.tryParse(m?.group(1) ?? '') ?? 0);
    }
  }
  final totalDuration = durations.fold<double>(0, (a, b) => a + b);
  if (bandwidth != null && bandwidth > 0 && totalDuration > 0) {
    return (bandwidth / 8 * totalDuration).round();
  }
  return null;
}

/// Result of an HLS size estimate, including why it failed.
class HlsSizeResult {
  const HlsSizeResult({
    required this.bytes,
    required this.isEstimate,
    required this.reason,
  });

  final int bytes;
  final bool isEstimate;
  final String reason;
}

/// Estimates an HLS stream's total size from its playlist.
Future<HlsSizeResult> estimateHlsSize({
  required String url,
  required Map<String, String> headers,
  String quality = 'auto',
  Dio? dio,
}) async {
  final d = dio ??
      Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        headers: const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
        },
        followRedirects: true,
      ));
  try {
    final merged = mergedDownloadHeaders(headers, url);
    final response = await d.get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        headers: merged,
        validateStatus: (s) => s != null && (s == 200 || s == 206),
      ),
    );
    var text = response.data ?? '';
    var playlistUrl = response.realUri?.toString() ?? url;

    String? variantText;
    if (text.contains('#EXT-X-STREAM-INF')) {
      final variantUri = _pickVariant(text, quality);
      final variantUrl = variantUri == null ? null : _resolve(playlistUrl, variantUri);
      if (variantUrl != null) {
        final variantResponse = await d.get<String>(
          variantUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: mergedDownloadHeaders(headers, variantUrl),
            validateStatus: (s) => s != null && (s == 200 || s == 206),
          ),
        );
        playlistUrl = variantResponse.realUri?.toString() ?? variantUrl;
        variantText = variantResponse.data ?? '';
      }
    } else {
      variantText = null;
    }

    final masterForParse = text;
    final variantForParse = variantText;
    final bytes = estimateHlsSizeFromText(
      masterText: masterForParse,
      variantText: variantForParse,
      quality: quality,
    );
    return HlsSizeResult(
      bytes: bytes ?? 0,
      isEstimate: true,
      reason: bytes != null && bytes > 0
          ? 'HLS estimate'
          : 'Size unavailable - no BANDWIDTH',
    );
  } on Object catch (e) {
    return HlsSizeResult(
      bytes: 0,
      isEstimate: true,
      reason: 'Size unavailable - $e',
    );
  }
}

/// Probes a URL for its total size.
Future<ProbeResult> probeSize({
  required String url,
  required Map<String, String> headers,
  required bool isHls,
  String? label,
  String quality = 'auto',
  Dio? dio,
}) async {
  final d = dio ??
      Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        headers: const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
        },
        followRedirects: true,
      ));
  final lines = <String>[];
  lines.add('URL type: ${isHls ? 'HLS' : 'direct'}');

  int total = 0;
  bool isEstimate = false;
  String source = 'none';

  if (isHls) {
    lines.add('HEAD: skipped (HLS)');
    lines.add('Range probe: skipped (HLS)');
    final hlsResult = await estimateHlsSize(url: url, headers: headers, quality: quality, dio: d);
    if (hlsResult.bytes > 0) {
      total = hlsResult.bytes;
      isEstimate = hlsResult.isEstimate;
      source = 'HLS estimate';
      lines.add('HLS estimate: $total (${hlsResult.reason})');
    } else {
      lines.add('HLS estimate: none (${hlsResult.reason})');
    }
  } else {
    final merged = mergedDownloadHeaders(headers, url);

    // 1. HEAD
    int? headStatus;
    int? headLen;
    try {
      final response = await d.head(
        url,
        options: Options(
          headers: merged,
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      headStatus = response.statusCode;
      headLen = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      lines.add('HEAD status: ${headStatus ?? 'unknown'}, Content-Length: ${headLen ?? 'none'}');
      if (headLen != null && headLen > 0) {
        total = headLen;
        source = 'HEAD';
      }
    } on Object catch (e) {
      lines.add('HEAD: error $e');
    }

    // 2. Range GET
    if (total <= 0) {
      try {
        final response = await d.get<ResponseBody>(
          url,
          options: Options(
            responseType: ResponseType.stream,
            headers: {...merged, 'Range': 'bytes=0-0'},
            validateStatus: (status) =>
                status != null && (status == 200 || status == 201 || status == 206),
          ),
        );
        final contentRange = response.headers.value('content-range');
        final parsed = parseContentRangeTotal(contentRange);
        lines.add(
          'Range probe: status ${response.statusCode ?? 'unknown'}, '
          'Content-Range: ${contentRange ?? 'none'}, parsed total: ${parsed ?? 'none'}',
        );
        if (parsed != null && parsed > 0) {
          total = parsed;
          source = 'Range';
        } else {
          final length = int.tryParse(
            response.headers.value(Headers.contentLengthHeader) ?? '',
          );
          if (length != null && length > 0 && response.statusCode == 200) {
            total = length;
            source = 'Range';
          }
        }
        await response.data?.stream.drain();
      } on Object catch (e) {
        lines.add('Range probe: error $e');
      }
    }
  }

  // 5. Label fallback.
  if (total <= 0 && label != null) {
    final parsed = parseSizeLabel(label);
    if (parsed != null && parsed > 0) {
      total = parsed;
      source = 'label';
      lines.add('Label fallback: $total');
    } else {
      lines.add('Label fallback: none');
    }
  } else if (label != null && total > 0) {
    lines.add('Label fallback: not needed');
  }

  lines.add('Final total used: ${total > 0 ? total : 'unknown'} ($source)');
  return ProbeResult(
    total: total,
    isEstimate: isEstimate,
    source: source,
    debugLog: lines.join('\n'),
  );
}
