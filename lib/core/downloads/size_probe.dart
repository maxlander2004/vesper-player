import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'header_ladder.dart';
import 'hls_variant_choice.dart';
import 'size_memory.dart';
import '../format.dart';
import '../log.dart';

/// True when a manifest or probe text indicates a DRM-protected stream.
bool isDrmManifest(String text) {
  final lower = text.toLowerCase();
  if (lower.contains('ext-x-key') &&
      (lower.contains('sample-aes') ||
          lower.contains('widevine') ||
          lower.contains('playready') ||
          lower.contains('com.widevine') ||
          lower.contains('com.microsoft.playready'))) {
    return true;
  }
  if (lower.contains('contentprotection')) return true;
  if (lower.contains('"drm"') && lower.contains('true')) return true;
  if (lower.contains('licenseurl') || lower.contains('license_url')) return true;
  if (lower.contains('keyid') || lower.contains('key_id')) return true;
  return false;
}

/// Result of probing a downloadable URL for its total size.
class ProbeResult {
  const ProbeResult({
    required this.total,
    required this.isEstimate,
    required this.source,
    required this.debugLog,
    this.status = 'ok',
    this.reason = '',
    this.profileIndex,
    this.elapsedMs = 0,
    this.finalUrl,
    this.host = '',
    this.headers,
    this.drm = false,
  });

  /// Total size in bytes, or 0 when unknown.
  final int total;

  /// Whether [total] is an estimate (e.g. HLS).
  final bool isEstimate;

  /// Where the total came from: HEAD / Range / GET / HLS estimate / label / none.
  final String source;

  final String debugLog;

  /// `ok`, `blocked`, `timeout`, `unreachable`, `html`, `protected`, `unknown`.
  final String status;

  /// Short user-facing reason when [status] is not `ok`.
  final String reason;

  /// Index of the header profile that produced [status].
  final int? profileIndex;

  final int elapsedMs;

  /// URL after redirects.
  final String? finalUrl;

  final String host;

  /// Header profile that produced an ok result, so the downloader can use the
  /// same Referer/Origin/UA that the probe proved works.
  final Map<String, String>? headers;

  /// Whether the source is DRM-protected and cannot be downloaded.
  final bool drm;

  /// Whether the server answered with something that can be downloaded.
  bool get ok => status == 'ok';

  /// Whether a total size is known (a zero total is "size unknown", still ok).
  bool get hasSize => total > 0;

  /// Consistent label for this probe: exact size, `~` for an estimate, or
  /// "Size unknown". "About" and "~" mean the same thing everywhere.
  String get sizeLabel => hasSize
      ? '${isEstimate ? '~' : ''}${formatBytes(total)}'
      : 'Size unknown';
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

  final uri = Uri.tryParse(url);
  result.putIfAbsent(
    'User-Agent',
    () => 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
  );

  // When the module did not supply a Referer, use the stream host as the
  // Referer. Many CDNs answer 403 without it. A plugin-supplied Referer is
  // never overwritten.
  if (!pluginHadReferer && uri != null && uri.host.isNotEmpty) {
    result.putIfAbsent('Referer', () => '${uri.scheme}://${uri.host}/');
  }
  if (!pluginHadOrigin && uri != null && uri.host.isNotEmpty) {
    result.putIfAbsent('Origin', () => '${uri.scheme}://${uri.host}');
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
    // Root-relative paths are resolved against the page by every caller.
    if (value.startsWith('/')) return value;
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
    this.audioGroupId,
  });

  final int bandwidth;
  final int height;
  final String uri;
  final String? audioGroupId;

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
    final audioMatch = RegExp(r'AUDIO="([^"]*)"').firstMatch(line);
    final bandwidth = int.tryParse(bwMatch?.group(1) ?? '') ?? 0;
    final height = int.tryParse(resMatch?.group(2) ?? '') ?? 0;
    for (var j = i + 1; j < lines.length; j++) {
      final candidate = lines[j].trim();
      if (candidate.isEmpty || candidate.startsWith('#')) continue;
      variants.add(HlsVariant(
        bandwidth: bandwidth,
        height: height,
        uri: candidate,
        audioGroupId: audioMatch?.group(1),
      ));
      break;
    }
  }
  return variants;
}

String? _pickVariant(String master, String quality) =>
    chooseVariant(master, quality)?.uri;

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

/// Counts the media segments and sums their durations in a media playlist.
({List<String> segments, List<double> durations, double duration})
    _parseMediaPlaylist(
  String text,
  String baseUrl,
) {
  final segments = <String>[];
  final durations = <double>[];
  var duration = 0.0;
  var pending = 0.0;
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTINF')) {
      final m = RegExp(r'#EXTINF:([0-9.]+)').firstMatch(line);
      pending = double.tryParse(m?.group(1) ?? '') ?? 0;
      duration += pending;
      continue;
    }
    if (line.startsWith('#')) continue;
    segments.add(_resolve(baseUrl, line));
    durations.add(pending);
    pending = 0;
  }
  return (segments: segments, durations: durations, duration: duration);
}

/// One sampled piece: bytes counted, the exact piece size when the host said
/// it, and why sampling failed otherwise.
class _SegmentSample {
  const _SegmentSample({
    this.bytes = 0,
    this.pieceBytes = 0,
    this.duration = 0,
    this.error = '',
  });

  final int bytes;
  final int pieceBytes;
  final double duration;
  final String error;
}

/// Measures one piece with `Range: bytes=0-65535`.
///
/// A 206 with Content-Range (or a 200 with Content-Length) gives the exact
/// piece size. When the host ignores Range and streams chunked, the piece body
/// is read up to a hard cap so its real size is still measured.
Future<_SegmentSample> _sampleSegment(
  Dio dio,
  String url,
  Map<String, String> headers,
  double duration,
) async {
  const rangeCap = 64 * 1024;
  const hardCap = 4 * 1024 * 1024;
  final merged = mergedDownloadHeaders(headers, url);
  try {
    final response = await dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        headers: {...merged, 'Range': 'bytes=0-${rangeCap - 1}'},
        validateStatus: (s) => s != null,
      ),
    );
    final status = response.statusCode ?? 0;
    final contentType = response.headers.value('content-type') ?? '';
    final total =
        parseContentRangeTotal(response.headers.value('content-range'));
    final length = int.tryParse(
      response.headers.value(Headers.contentLengthHeader) ?? '',
    );
    final ct = contentType.toLowerCase();
    if (status >= 400) {
      await _cancelProbeBody(response.data);
      return _SegmentSample(duration: duration, error: 'HTTP $status');
    }
    if (ct.contains('text/html') || ct.contains('json')) {
      await _cancelProbeBody(response.data);
      return _SegmentSample(
        duration: duration,
        error: 'HTML/JSON page instead of a piece',
      );
    }
    if (total != null && total > 0) {
      await _cancelProbeBody(response.data);
      return _SegmentSample(
        bytes: total,
        pieceBytes: total,
        duration: duration,
      );
    }
    if (status == 200 && length != null && length > 0) {
      await _cancelProbeBody(response.data);
      return _SegmentSample(
        bytes: length,
        pieceBytes: length,
        duration: duration,
      );
    }
    final body = response.data;
    if (body == null) {
      return _SegmentSample(duration: duration, error: 'Empty response body');
    }
    var read = 0;
    await for (final chunk in body.stream) {
      read += chunk.length;
      if (read >= hardCap) break;
    }
    if (read == 0) {
      return _SegmentSample(duration: duration, error: 'Piece sent no bytes');
    }
    // Under the hard cap the whole piece arrived, so this is its real size.
    return _SegmentSample(
      bytes: read,
      pieceBytes: read < hardCap ? read : 0,
      duration: duration,
    );
  } on Object catch (error) {
    return _SegmentSample(duration: duration, error: '$error');
  }
}

Future<void> _cancelProbeBody(ResponseBody? body) async {
  if (body == null) return;
  try {
    await body.stream.listen(null).cancel();
  } catch (e, s) {
    AppLog.caught('cancel a probe body', e, s);
  }
}

/// One piece listed in an HLS media playlist, with what the playlist says
/// about its size.
class _MediaPiece {
  const _MediaPiece({
    required this.url,
    required this.duration,
    this.byteRangeLength,
    this.bitrateKbps = 0,
  });

  final String url;
  final double duration;

  /// Exact length when the playlist carries `#EXT-X-BYTERANGE`.
  final int? byteRangeLength;

  /// Per-piece bitrate when the playlist carries `#EXT-X-BITRATE`.
  final int bitrateKbps;
}

List<_MediaPiece> _parseMediaPieces(String text, String baseUrl) {
  final pieces = <_MediaPiece>[];
  var duration = 0.0;
  var byteRangeLength = 0;
  var bitrate = 0;
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTINF')) {
      final m = RegExp(r'#EXTINF:([0-9.]+)').firstMatch(line);
      duration = double.tryParse(m?.group(1) ?? '') ?? 0;
      continue;
    }
    if (line.startsWith('#EXT-X-BYTERANGE')) {
      final value = line.substring('#EXT-X-BYTERANGE:'.length).trim();
      byteRangeLength = int.tryParse(value.split('@').first.trim()) ?? 0;
      continue;
    }
    if (line.startsWith('#EXT-X-BITRATE')) {
      final value = line.substring('#EXT-X-BITRATE:'.length).trim();
      bitrate = int.tryParse(value) ?? 0;
      continue;
    }
    if (line.startsWith('#')) continue;
    pieces.add(_MediaPiece(
      url: _resolve(baseUrl, line),
      duration: duration,
      byteRangeLength: byteRangeLength > 0 ? byteRangeLength : null,
      bitrateKbps: bitrate,
    ));
    duration = 0;
    byteRangeLength = 0;
    bitrate = 0;
  }
  return pieces;
}

/// Reads one piece's total size without downloading it: a one-byte Range
/// request first (it states the full length in Content-Range), then HEAD.
/// Returns 0 when the host hides the size.
Future<int> _measurePiece(
  Dio dio,
  String url,
  Map<String, String> headers,
) async {
  final merged = mergedDownloadHeaders(headers, url);
  try {
    final response = await dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        headers: {...merged, 'Range': 'bytes=0-0'},
        validateStatus: (s) => s != null,
      ),
    );
    final status = response.statusCode ?? 0;
    final total = parseContentRangeTotal(response.headers.value('content-range'));
    final length = int.tryParse(
      response.headers.value(Headers.contentLengthHeader) ?? '',
    );
    await _cancelProbeBody(response.data);
    if (total != null && total > 0) return total;
    if (status == 200 && length != null && length > 0) return length;
  } on Object catch (e, s) {
    AppLog.caught('Range a piece for its size', e, s);
  }
  try {
    final head = await dio.head<void>(
      url,
      options: Options(headers: merged, validateStatus: (s) => s != null),
    );
    final length = int.tryParse(
      head.headers.value(Headers.contentLengthHeader) ?? '',
    );
    if ((head.statusCode ?? 0) < 400 && length != null && length > 0) {
      return length;
    }
  } on Object catch (e, s) {
    AppLog.caught('HEAD a piece for its size', e, s);
  }
  return 0;
}

/// Measures the real size of an HLS media playlist before anything downloads.
///
/// Every piece is asked for its length (HEAD, then a one-byte Range) with
/// small concurrency and a deadline. When every piece answers, the total is
/// exact and is reported as such, so the picker can say "final" instead of
/// "~" and the number the user approves is the number the download writes.
/// When the deadline stops the walk early, the measured part is scaled to the
/// playlist's full duration and the result stays an estimate.
Future<HlsSizeResult> measureHlsMediaSize({
  required String mediaText,
  required String mediaUrl,
  required Map<String, String> headers,
  Dio? dio,
  Duration budget = const Duration(seconds: 4),
  int maxProbes = 120,
  int concurrency = 4,
}) async {
  final pieces = _parseMediaPieces(mediaText, mediaUrl);
  if (pieces.isEmpty) {
    return const HlsSizeResult(
      bytes: 0,
      isEstimate: true,
      reason: 'Size unavailable - no media segments to measure',
    );
  }
  final totalDuration =
      pieces.fold<double>(0, (sum, p) => sum + p.duration);
  final sizes = <int, int>{};
  final toProbe = <int>[];
  for (var i = 0; i < pieces.length; i++) {
    final declared = pieces[i].byteRangeLength;
    if (declared != null && declared > 0) {
      sizes[i] = declared;
    } else {
      toProbe.add(i);
    }
  }

  // Long playlists: walk an even spread over the whole file, not just the
  // opening pieces, so an intro card or a recap cannot skew the answer.
  var targets = toProbe;
  if (toProbe.length > maxProbes) {
    final step = toProbe.length / maxProbes;
    targets = <int>[
      for (var k = 0; k < maxProbes; k++) toProbe[(k * step).floor()],
    ];
  }

  if (targets.isNotEmpty) {
    final d = dio ??
        Dio(BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
          followRedirects: true,
        ));
    final deadline = DateTime.now().add(budget);
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        if (DateTime.now().isAfter(deadline)) return;
        if (cursor >= targets.length) return;
        final index = targets[cursor++];
        final bytes = await _measurePiece(d, pieces[index].url, headers);
        if (bytes > 0) sizes[index] = bytes;
      }
    }

    final workers = <Future<void>>[];
    final count = targets.length < concurrency ? targets.length : concurrency;
    for (var w = 0; w < count; w++) {
      workers.add(worker());
    }
    await Future.wait(workers);
  }

  final measuredBytes = sizes.entries.fold<int>(0, (sum, e) => sum + e.value);
  if (sizes.length == pieces.length) {
    return HlsSizeResult(
      bytes: measuredBytes,
      isEstimate: false,
      reason: 'Measured every piece (${pieces.length})',
    );
  }
  if (sizes.isNotEmpty) {
    final measuredDuration = sizes.keys.fold<double>(
      0,
      (sum, index) => sum + pieces[index].duration,
    );
    int bytes;
    if (measuredDuration > 0 && totalDuration > 0) {
      bytes = (measuredBytes / measuredDuration * totalDuration).round();
    } else {
      bytes = (measuredBytes / sizes.length * pieces.length).round();
    }
    return HlsSizeResult(
      bytes: bytes,
      isEstimate: true,
      reason: 'Measured ${sizes.length} of ${pieces.length} pieces',
    );
  }
  // No host gave a length: fall back to the bitrates the playlist declares.
  final bitrateBytes = pieces.fold<double>(
    0,
    (sum, p) => sum + (p.bitrateKbps > 0 ? p.bitrateKbps * 1000 / 8 * p.duration : 0),
  );
  if (bitrateBytes > 0) {
    return HlsSizeResult(
      bytes: bitrateBytes.round(),
      isEstimate: true,
      reason: 'Estimated from the declared bitrates',
    );
  }
  return const HlsSizeResult(
    bytes: 0,
    isEstimate: true,
    reason: 'Size unavailable - the host did not report piece sizes',
  );
}

/// Fallback for an HLS media playlist that has no BANDWIDTH: measure the first
/// few segments and extrapolate across the whole playlist. Only used when the
/// playlist did not declare a bandwidth, so the existing estimate branch is
/// untouched.
Future<HlsSizeResult> estimateHlsSizeFromSegments({
  required String mediaText,
  required String mediaUrl,
  required Map<String, String> headers,
  Dio? dio,
  int sampleCount = 3,
}) async {
  final d = dio ??
      Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        followRedirects: true,
      ));
  final parsed = _parseMediaPlaylist(mediaText, mediaUrl);
  final segments = parsed.segments;
  if (segments.isEmpty) {
    return const HlsSizeResult(
      bytes: 0,
      isEstimate: true,
      reason: 'Size unavailable - no media segments to measure',
    );
  }
  final samples = <_SegmentSample>[];
  for (var i = 0; i < segments.length && samples.length < sampleCount; i++) {
    samples.add(await _sampleSegment(
      d,
      segments[i],
      headers,
      i < parsed.durations.length ? parsed.durations[i] : 0,
    ));
  }
  final measured = samples.where((s) => s.bytes > 0).toList();
  if (measured.isEmpty) {
    final reason = samples
        .map((s) => s.error)
        .firstWhere((e) => e.isNotEmpty, orElse: () => 'no piece answered');
    return HlsSizeResult(
      bytes: 0,
      isEstimate: true,
      reason: 'Size unavailable - sampling failed: $reason',
    );
  }
  final exact = measured.where((s) => s.pieceBytes > 0).toList();
  if (exact.isNotEmpty) {
    final average =
        exact.fold<int>(0, (a, s) => a + s.pieceBytes) / exact.length;
    final estimate = (average * segments.length).round();
    final method = exact.length == 1
        ? 'HLS estimate (1 of ${segments.length} pieces sampled)'
        : 'HLS estimate (${exact.length} of ${segments.length} pieces sampled,'
            ' ~${(average / (1024 * 1024)).toStringAsFixed(2)} MB each)';
    return HlsSizeResult(
      bytes: estimate,
      isEstimate: true,
      reason: method,
    );
  }
  // Every sample hit the cap: extrapolate from the bytes read per second of
  // playlist time instead of pretending each piece is the cap.
  final sampledSeconds =
      measured.fold<double>(0, (a, s) => a + s.duration);
  final sampledBytes = measured.fold<int>(0, (a, s) => a + s.bytes);
  if (sampledSeconds <= 0 || parsed.duration <= 0) {
    return const HlsSizeResult(
      bytes: 0,
      isEstimate: true,
      reason: 'Size unavailable - pieces too large to sample',
    );
  }
  final estimate =
      (sampledBytes / sampledSeconds * parsed.duration).round();
  return HlsSizeResult(
    bytes: estimate,
    isEstimate: true,
    reason: 'HLS estimate (${measured.length} of ${segments.length} pieces '
        'sampled, ~${(sampledBytes / sampledSeconds * 8 / 1000).toStringAsFixed(0)} kbps)',
  );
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
    var playlistUrl = response.realUri.toString();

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
        playlistUrl = variantResponse.realUri.toString();
        variantText = variantResponse.data ?? '';
      }
    } else {
      variantText = null;
    }

    // Measure the real piece sizes: the same walk the picker uses, so this
    // helper and the picker can never disagree about what a stream weighs.
    final measured = await measureHlsMediaSize(
      mediaText: variantText ?? text,
      mediaUrl: playlistUrl,
      headers: headers,
      dio: d,
    );
    if (measured.bytes > 0) return measured;
    final guess = estimateHlsSizeFromText(
      masterText: text,
      variantText: variantText,
      quality: quality,
    );
    if (guess != null && guess > 0) {
      return HlsSizeResult(
        bytes: guess,
        isEstimate: true,
        reason: 'HLS estimate from the declared BANDWIDTH',
      );
    }
    return const HlsSizeResult(
      bytes: 0,
      isEstimate: true,
      reason: 'Size unavailable - the host did not report piece sizes',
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
///
/// Kept as a thin compatibility wrapper: every caller (picker, queue, download
/// runner) goes through [SourceInfoService] so one URL is probed at most once.
Future<ProbeResult> probeSize({
  required String url,
  required Map<String, String> headers,
  required bool isHls,
  String? label,
  String quality = 'auto',
  Dio? dio,
  String pluginId = '',
  String? pageUrl,
  String pluginBaseUrl = '',
  String? itemId,
  String? episodeId,
  String audio = '',
}) =>
    SourceInfoService.instance.info(SourceProbeRequest(
      url: url,
      headers: headers,
      isHls: isHls,
      label: label,
      quality: quality,
      pluginId: pluginId,
      pageUrl: pageUrl,
      pluginBaseUrl: pluginBaseUrl,
      itemId: itemId,
      episodeId: episodeId,
      audio: audio,
    ));

/// One source to probe. The picker, the queue and the download runner all build
/// this same request, so the service can coalesce and cache their probes.
class SourceProbeRequest {
  const SourceProbeRequest({
    required this.url,
    this.headers = const {},
    this.isHls = false,
    this.label,
    this.quality = 'auto',
    this.pluginId = '',
    this.pageUrl,
    this.pluginBaseUrl = '',
    this.itemId,
    this.episodeId,
    this.audio = '',
  });

  final String url;
  final Map<String, String> headers;
  final bool isHls;
  final String? label;
  final String quality;
  final String pluginId;
  final String? pageUrl;
  final String pluginBaseUrl;
  final String? itemId;
  final String? episodeId;
  final String audio;
}

class _CachedProbe {
  const _CachedProbe(this.result, this.at);
  final ProbeResult result;
  final DateTime at;
}

/// One probe strategy's answer. Either a validated media response with a size
/// (or an honestly unknown size), or a classified failure with a reason.
class _ProbeAttempt {
  _ProbeAttempt({
    required this.status,
    required this.reason,
    required this.source,
    this.total = 0,
    this.isEstimate = false,
    this.profileIndex,
    this.finalUrl,
    this.statusCode = 0,
    this.retryAfter,
    this.notes = const [],
    this.winningHeaders,
    this.drm = false,
  });

  final String status;
  final String reason;
  final String source;
  final int total;
  final bool isEstimate;
  final int? profileIndex;
  final String? finalUrl;
  final int statusCode;
  final Duration? retryAfter;
  final List<String> notes;
  final Map<String, String>? winningHeaders;
  final bool drm;

  bool get ok => status == 'ok';

  ProbeResult toProbe({required String host, required int elapsedMs}) =>
      ProbeResult(
        total: total,
        isEstimate: isEstimate,
        source: source,
        debugLog: [
          ...notes,
          'Result: $status${reason.isEmpty ? '' : ' - $reason'}',
          'Total: ${total > 0 ? total : 'unknown'} ($source)',
          'Header profile: ${profileIndex ?? 'n/a'}, took ${elapsedMs}ms',
          if (finalUrl != null && finalUrl != host) 'Final URL: $finalUrl',
        ].join('\n'),
        status: status,
        reason: reason,
        profileIndex: profileIndex,
        elapsedMs: elapsedMs,
        finalUrl: finalUrl,
        host: host,
        headers: winningHeaders,
        drm: drm || status == 'protected',
      );
}

/// The single entry point for source information.
///
/// Probes are cached for ten minutes, coalesced while in flight, and limited to
/// six at a time (three per host). Every probe has a hard deadline, so rows can
/// never spin forever, and every failure carries a reason instead of "unknown".
class SourceInfoService {
  SourceInfoService._();

  static final SourceInfoService instance = SourceInfoService._();

  static const Duration cacheTtl = Duration(minutes: 10);
  static const Duration deadline = Duration(seconds: 20);
  static const int maxConcurrentProbes = 6;
  static const int maxPerHost = 3;
  static const Duration _connectTimeout = Duration(seconds: 6);
  static const Duration _receiveTimeout = Duration(seconds: 6);

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: _connectTimeout,
    sendTimeout: _connectTimeout,
    receiveTimeout: _receiveTimeout,
    followRedirects: true,
    maxRedirects: 5,
    validateStatus: (status) => true,
  ));

  final Map<String, _CachedProbe> _cache = <String, _CachedProbe>{};
  final Map<String, Future<ProbeResult>> _inflight = <String, Future<ProbeResult>>{};
  int _active = 0;
  final Map<String, int> _activeByHost = <String, int>{};
  final List<Completer<void>> _waiters = <Completer<void>>[];

  /// Number of real network probes started, for tests and diagnostics.
  int networkProbeCount = 0;

  /// Test-only results, so widget tests can size a source without a network.
  final Map<String, ProbeResult> _debugResults = <String, ProbeResult>{};

  @visibleForTesting
  void debugSetResult(String url, String quality, ProbeResult result) {
    _debugResults['$url|$quality'] = result;
  }

  Future<ProbeResult> info(SourceProbeRequest request, {bool refresh = false}) {
    final override = _debugResults['${request.url}|${request.quality}'];
    if (override != null) return Future<ProbeResult>.value(override);
    final key = refresh
        ? '${_key(request)}#${DateTime.now().microsecondsSinceEpoch}'
        : _key(request);
    final cached = _cache[key];
    if (cached != null && DateTime.now().difference(cached.at) < cacheTtl) {
      return Future<ProbeResult>.value(cached.result);
    }
    // A size measured by a finished download is exact and costs no request.
    // Key by identity, not URL, so an episode can never borrow another
    // episode's remembered size. When no identity is available (old queued
    // rows) fall back to the URL and mark the result as older below.
    final hasIdentity = (request.itemId ?? request.pageUrl)?.trim().isNotEmpty ?? false;
    final remembered = hasIdentity
        ? SizeMemory.lookup(
            request.pluginId,
            request.itemId ?? request.pageUrl,
            request.episodeId,
            request.quality,
            request.audio.isEmpty ? 'original' : request.audio,
          )
        : SizeMemory.lookup(request.url, request.quality);
    if (remembered != null && remembered > 0) {
      final older = !hasIdentity;
      final result = ProbeResult(
        total: remembered,
        isEstimate: false,
        source: older ? 'remembered (older)' : 'remembered',
        debugLog: older
            ? 'Remembered (older) size from a finished download: $remembered bytes'
            : 'Remembered size from a finished download: $remembered bytes',
        status: 'ok',
        reason: '',
        host: _hostOf(request.url),
      );
      _cache[key] = _CachedProbe(result, DateTime.now());
      return Future<ProbeResult>.value(result);
    }
    final running = _inflight[key];
    if (running != null) return running;
    final future = _run(request, key);
    _inflight[key] = future;
    future.whenComplete(() {
      _inflight.remove(key);
    });
    return future;
  }

  /// Drops both cached and in-flight state, used by the diagnostics screen.
  void clearCache() {
    _cache.clear();
    _inflight.clear();
    _debugResults.clear();
  }

  Future<ProbeResult> _run(SourceProbeRequest request, String key) async {
    final host = _hostOf(request.url);
    final started = DateTime.now();
    await _acquire(host);
    networkProbeCount++;
    try {
      final attempt = await _probeWithRetry(request, started);
      var result = attempt.toProbe(
        host: host,
        elapsedMs: DateTime.now().difference(started).inMilliseconds,
      );
      // Do NOT trust a size parsed out of the module's label/quality/server
      // name: those are frequently stale or refer to a different variant and
      // produced wildly wrong (multi-GB) sizes. Only a measured Content-Length
      // / Content-Range / HLS estimate / remembered download size is reported.
      if (result.ok || result.hasSize) {
        _cache[key] = _CachedProbe(result, DateTime.now());
      } else {
        _cache.remove(key);
      }
      return result;
    } on Object catch (error) {
      final failed = ProbeResult(
        total: 0,
        isEstimate: false,
        source: 'none',
        debugLog: 'Probe failed: $error',
        status: 'unreachable',
        reason: 'Probe failed',
        elapsedMs: DateTime.now().difference(started).inMilliseconds,
        host: host,
      );
      _cache.remove(key);
      return failed;
    } finally {
      _release(host);
    }
  }

  Future<_ProbeAttempt> _probeWithRetry(
    SourceProbeRequest request,
    DateTime started,
  ) async {
    final attempt = await _probeOnce(request, started);
    if (!_retryable(attempt)) return attempt;
    // One retry, always inside the same 8s probe deadline so a picker row can
    // never spin longer than one probe.
    final elapsed = DateTime.now().difference(started);
    final remaining = deadline - elapsed;
    if (remaining <= const Duration(milliseconds: 900)) return attempt;
    var wait = attempt.retryAfter != null &&
            attempt.retryAfter! > const Duration(milliseconds: 800)
        ? attempt.retryAfter!
        : const Duration(milliseconds: 800);
    if (wait > remaining) wait = remaining;
    await Future<void>.delayed(wait);
    if (DateTime.now().difference(started) >= deadline) return attempt;
    final second = await _probeOnce(request, started);
    return second.ok || !attempt.ok ? second : attempt;
  }

  bool _retryable(_ProbeAttempt attempt) =>
      attempt.status == 'unreachable' || attempt.status == 'rateLimited';

  Future<_ProbeAttempt> _probeOnce(
    SourceProbeRequest request,
    DateTime started,
  ) async {
    final host = _hostOf(request.url);
    final profiles = HeaderLadder.buildProfiles(
      pluginHeaders: request.headers,
      pageUrl: request.pageUrl,
      requestUrl: request.url,
      pluginBaseUrl: request.pluginBaseUrl,
    );
    if (profiles.isEmpty) profiles.add(Map<String, String>.from(request.headers));

    final cachedIndex = request.pluginId.isEmpty
        ? null
        : HeaderLadder.cachedIndex(request.pluginId, host);
    final first = (cachedIndex != null &&
            cachedIndex >= 0 &&
            cachedIndex < profiles.length)
        ? cachedIndex
        : 0;

    final firstResult = await _attemptWithDeadline(
        request, profiles[first], first, started);
    if (firstResult.ok) {
      if (request.pluginId.isNotEmpty) {
        unawaited(HeaderLadder.recordWin(request.pluginId, host, first));
      }
      return firstResult;
    }

    // Only a refusal is worth walking the ladder for; a timeout on one profile
    // would just burn the same server's deadline three more times.
    if (firstResult.status == 'blocked') {
      final others = <int>[
        for (var i = 0; i < profiles.length; i++)
          if (i != first) i,
      ].take(3).toList();
      final results = await Future.wait(others.map(
        (index) => _attemptWithDeadline(request, profiles[index], index, started),
      ));
      for (var i = 0; i < results.length; i++) {
        if (results[i].ok) {
          if (request.pluginId.isNotEmpty) {
            unawaited(HeaderLadder.recordWin(request.pluginId, host, others[i]));
          }
          return results[i];
        }
      }
    }
    return firstResult;
  }

  Future<_ProbeAttempt> _attemptWithDeadline(
    SourceProbeRequest request,
    Map<String, String> headers,
    int profileIndex,
    DateTime started,
  ) async {
    final attemptStart = DateTime.now();
    final remaining = deadline - DateTime.now().difference(started);
    if (remaining <= Duration.zero) {
      return _ProbeAttempt(
        status: 'timeout',
        reason: 'Timed out',
        source: 'none',
        profileIndex: profileIndex,
        notes: ['Probe deadline reached'],
      );
    }
    _ProbeAttempt attempt;
    try {
      attempt = await _attemptProfile(request, headers, profileIndex, started)
          .timeout(remaining, onTimeout: () => _ProbeAttempt(
                status: 'timeout',
                reason: 'Timed out',
                source: 'none',
                profileIndex: profileIndex,
                notes: ['Probe exceeded ${deadline.inSeconds}s'],
              ));
    } on Object catch (error) {
      attempt = _fromError(error, profileIndex);
    }
    final elapsed = DateTime.now().difference(attemptStart).inMilliseconds;
    return _ProbeAttempt(
      status: attempt.status,
      reason: attempt.reason,
      source: attempt.source,
      total: attempt.total,
      isEstimate: attempt.isEstimate,
      profileIndex: profileIndex,
      finalUrl: attempt.finalUrl,
      statusCode: attempt.statusCode,
      retryAfter: attempt.retryAfter,
      notes: [...attempt.notes, 'Took ${elapsed}ms'],
      winningHeaders: attempt.ok ? headers : null,
    );
  }

  Future<_ProbeAttempt> _attemptProfile(
    SourceProbeRequest request,
    Map<String, String> headers,
    int profileIndex,
    DateTime started,
  ) async {
    if (request.isHls) {
      return _probeHls(request, headers, profileIndex);
    }
    final merged = _withUserAgent(headers);
    final uri = Uri.tryParse(request.url);
    if (uri == null || !uri.hasScheme) {
      return _ProbeAttempt(
        status: 'unreachable',
        reason: 'Invalid URL',
        source: 'none',
        profileIndex: profileIndex,
      );
    }
    final first = await _firstGood(<Future<_ProbeAttempt?>>[
      _tryHead(uri, merged, profileIndex),
      _tryRange(uri, merged, profileIndex),
      _tryGet(uri, merged, profileIndex),
    ]);
    return first ??
        _ProbeAttempt(
          status: 'unknown',
          reason: 'No usable response',
          source: 'none',
          profileIndex: profileIndex,
        );
  }

  /// Returns the first media-validated attempt, or the first failure if every
  /// strategy failed. Never waits for a hanging HEAD once a GET succeeded.
  Future<_ProbeAttempt?> _firstGood(List<Future<_ProbeAttempt?>> futures) {
    final completer = Completer<_ProbeAttempt?>();
    _ProbeAttempt? best;
    _ProbeAttempt? failure;
    final tracked = futures.map((future) async {
      _ProbeAttempt? attempt;
      try {
        attempt = await future;
      } on Object {
        attempt = null;
      }
      if (attempt == null) return;
      if (attempt.ok) {
        best ??= attempt;
        if (attempt.total > 0 && !completer.isCompleted) {
          completer.complete(attempt);
        }
      } else {
        failure ??= attempt;
      }
    }).toList();
    Future.wait(tracked).then((_) {
      if (!completer.isCompleted) completer.complete(best ?? failure);
    });
    return completer.future;
  }

  Future<_ProbeAttempt?> _tryHead(
    Uri uri,
    Map<String, String> headers,
    int profileIndex,
  ) async {
    try {
      final response = await _dio.head<void>(
        uri.toString(),
        options: Options(headers: headers),
      );
      final failure = _statusFailure(response.statusCode, profileIndex,
          response.headers.value('retry-after'));
      if (failure != null) return failure;
      final length = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      final contentType = response.headers.value('content-type') ?? '';
      if (_looksHtml(contentType, null)) {
        return _ProbeAttempt(
          status: 'html',
          reason: 'Not a video (HTML page)',
          source: 'HEAD',
          profileIndex: profileIndex,
          statusCode: response.statusCode ?? 0,
        );
      }
      if (length != null && length > 0) {
        return _ProbeAttempt(
          status: 'ok',
          reason: '',
          source: 'HEAD',
          total: length,
          profileIndex: profileIndex,
          finalUrl: response.realUri.toString(),
          statusCode: response.statusCode ?? 0,
          notes: ['HEAD ${response.statusCode}: Content-Length $length'],
        );
      }
      return null;
    } on Object catch (error) {
      return _fromError(error, profileIndex);
    }
  }

  Future<_ProbeAttempt?> _tryRange(
    Uri uri,
    Map<String, String> headers,
    int profileIndex,
  ) async {
    try {
      final response = await _dio.get<ResponseBody>(
        uri.toString(),
        options: Options(
          responseType: ResponseType.stream,
          headers: {...headers, 'Range': 'bytes=0-0'},
        ),
      );
      final status = response.statusCode ?? 0;
      final failure = _statusFailure(
          status, profileIndex, response.headers.value('retry-after'));
      if (failure != null) {
        await _cancelBody(response.data);
        return failure;
      }
      if (status != 200 && status != 206) {
        await _cancelBody(response.data);
        return null;
      }
      final total = parseContentRangeTotal(response.headers.value('content-range'));
      final length = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      final contentType = response.headers.value('content-type') ?? '';
      final prefix = await _readPrefix(response.data?.stream, 512);
      if (_looksHtml(contentType, prefix)) {
        return _ProbeAttempt(
          status: 'html',
          reason: 'Not a video (HTML page)',
          source: 'Range',
          profileIndex: profileIndex,
          statusCode: status,
        );
      }
      if (total != null && total > 0) {
        return _ProbeAttempt(
          status: 'ok',
          reason: '',
          source: 'Range',
          total: total,
          profileIndex: profileIndex,
          finalUrl: response.realUri.toString(),
          statusCode: status,
          notes: ['Range $status: Content-Range total $total'],
        );
      }
      // Range ignored but a full 200 with a length still tells us the size.
      if (status == 200 && length != null && length > 0) {
        return _ProbeAttempt(
          status: 'ok',
          reason: '',
          source: 'Range',
          total: length,
          profileIndex: profileIndex,
          finalUrl: response.realUri.toString(),
          statusCode: status,
          notes: ['Range ignored; 200 Content-Length $length'],
        );
      }
      return _ProbeAttempt(
        status: 'ok',
        reason: 'Size unknown',
        source: 'Range',
        total: 0,
        profileIndex: profileIndex,
        finalUrl: response.realUri.toString(),
        statusCode: status,
        notes: ['Range $status without a total'],
      );
    } on Object catch (error) {
      return _fromError(error, profileIndex);
    }
  }

  Future<_ProbeAttempt?> _tryGet(
    Uri uri,
    Map<String, String> headers,
    int profileIndex,
  ) async {
    try {
      final response = await _dio.get<ResponseBody>(
        uri.toString(),
        options: Options(responseType: ResponseType.stream, headers: headers),
      );
      final status = response.statusCode ?? 0;
      final failure = _statusFailure(
          status, profileIndex, response.headers.value('retry-after'));
      if (failure != null) {
        await _cancelBody(response.data);
        return failure;
      }
      if (status != 200 && status != 206) {
        await _cancelBody(response.data);
        return null;
      }
      final length = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      final contentType = response.headers.value('content-type') ?? '';
      final prefix = await _readPrefix(response.data?.stream, 512);
      if (_looksHtml(contentType, prefix)) {
        return _ProbeAttempt(
          status: 'html',
          reason: 'Not a video (HTML page)',
          source: 'GET',
          profileIndex: profileIndex,
          statusCode: status,
        );
      }
      return _ProbeAttempt(
        status: 'ok',
        reason: totalReason(length),
        source: 'GET',
        total: length != null && length > 0 ? length : 0,
        isEstimate: false,
        profileIndex: profileIndex,
        finalUrl: response.realUri.toString(),
        statusCode: status,
        notes: [
          'GET $status: Content-Length ${length ?? 'chunked'}, '
              'Content-Type ${contentType.isEmpty ? 'none' : contentType}',
        ],
      );
    } on Object catch (error) {
      return _fromError(error, profileIndex);
    }
  }

  Future<_ProbeAttempt> _probeHls(
    SourceProbeRequest request,
    Map<String, String> headers,
    int profileIndex,
  ) async {
    try {
      final merged = _withUserAgent(headers);
      final response = await _dio.get<String>(
        request.url,
        options: Options(responseType: ResponseType.plain, headers: merged),
      );
      final status = response.statusCode ?? 0;
      final failure = _statusFailure(
          status, profileIndex, response.headers.value('retry-after'));
      if (failure != null) return failure;
      var text = response.data ?? '';
      var effectiveUrl = response.realUri.toString();
      // Some plugins return their player page; the playlist is named inside.
      // Follow it here so the picker measures what the downloader will fetch.
      if (!text.contains('#EXTM3U') &&
          (_looksHtml(response.headers.value('content-type') ?? '', null) ||
              text.trimLeft().startsWith('<'))) {
        final media = extractMediaUrlFromHtml(text);
        if (media != null) {
          final followUrl = _resolve(effectiveUrl, media);
          try {
            final followed = await _dio.get<String>(
              followUrl,
              options: Options(
                responseType: ResponseType.plain,
                headers: _withUserAgent(headers),
              ),
            );
            final followedText = followed.data ?? '';
            if ((followed.statusCode ?? 0) < 400 &&
                followedText.contains('#EXTM3U')) {
              text = followedText;
              effectiveUrl = followed.realUri.toString();
            }
          } on Object {
            // Fall through to the HTML answer below.
          }
        }
      }
      if (!text.contains('#EXTM3U')) {
        if (_looksHtml(response.headers.value('content-type') ?? '', null) ||
            text.trimLeft().startsWith('<')) {
          return _ProbeAttempt(
            status: 'html',
            reason: 'Not a video (HTML page)',
            source: 'HLS estimate',
            profileIndex: profileIndex,
            statusCode: status,
          );
        }
        final reason = status >= 400
            ? 'Server returned HTTP $status'
            : 'Not an HLS playlist';
        return _ProbeAttempt(
          status: 'unknown',
          reason: reason,
          source: 'HLS estimate',
          profileIndex: profileIndex,
          statusCode: status,
        );
      }
      if (RegExp(r'#EXT-X-KEY:METHOD=(?!NONE)', caseSensitive: false).hasMatch(text) ||
          isDrmManifest(text)) {
        return _ProbeAttempt(
          status: 'protected',
          reason: 'This source is DRM protected and cannot be downloaded.',
          source: 'HLS estimate',
          profileIndex: profileIndex,
          statusCode: status,
          drm: true,
        );
      }
      var playlistUrl = effectiveUrl;
      String? variantText;
      if (text.contains('#EXT-X-STREAM-INF')) {
        final variant = chooseVariant(text, request.quality);
        if (variant != null) {
          final resolvedUri = _resolve(playlistUrl, variant.uri);
          final variantResponse = await _dio.get<String>(
            resolvedUri,
            options: Options(
              responseType: ResponseType.plain,
              headers: _withUserAgent(headers),
            ),
          );
          final variantStatus = variantResponse.statusCode ?? 0;
          if (variantStatus >= 400) {
            return _statusFailure(
                  variantStatus,
                  profileIndex,
                  variantResponse.headers.value('retry-after'),
                ) ??
                _ProbeAttempt(
                  status: 'unreachable',
                  reason: 'Variant unavailable ($variantStatus)',
                  source: 'HLS estimate',
                  profileIndex: profileIndex,
                  statusCode: variantStatus,
                );
          }
          playlistUrl = variantResponse.realUri.toString();
          variantText = variantResponse.data ?? '';
          if (isDrmManifest(variantText)) {
            return _ProbeAttempt(
              status: 'protected',
              reason: 'This source is DRM protected and cannot be downloaded.',
              source: 'HLS estimate',
              profileIndex: profileIndex,
              statusCode: variantStatus,
              drm: true,
            );
          }
        }
      }
      // Measure the real piece sizes first. Then the number the picker shows
      // is the number the download writes, instead of a peak-bitrate guess
      // that grows after the user has already agreed to it.
      final measured = await measureHlsMediaSize(
        mediaText: variantText ?? text,
        mediaUrl: playlistUrl,
        headers: headers,
        dio: _dio,
      );
      var bytes = measured.bytes;
      final exact = bytes > 0 && !measured.isEstimate;
      var methodNote = measured.reason;
      var sizeReason = bytes > 0 ? '' : measured.reason;
      if (bytes <= 0) {
        final guess = estimateHlsSizeFromText(
          masterText: text,
          variantText: variantText,
          quality: request.quality,
        );
        if (guess != null && guess > 0) {
          bytes = guess;
          methodNote = 'HLS estimate from the declared BANDWIDTH: $guess bytes';
          sizeReason = '';
        }
      }
      return _ProbeAttempt(
        status: 'ok',
        reason: sizeReason,
        source: exact ? 'HLS measured' : 'HLS estimate',
        total: bytes,
        isEstimate: !exact,
        profileIndex: profileIndex,
        finalUrl: playlistUrl,
        statusCode: status,
        notes: [methodNote],
      );
    } on Object catch (error) {
      return _fromError(error, profileIndex);
    }
  }

  _ProbeAttempt? _statusFailure(int? status, int profileIndex, String? retryAfter) {
    if (status == null) return null;
    if (status == 401 || status == 403) {
      return _ProbeAttempt(
        status: 'blocked',
        reason: 'Blocked ($status)',
        source: 'none',
        profileIndex: profileIndex,
        statusCode: status,
      );
    }
    if (status == 429) {
      return _ProbeAttempt(
        status: 'rateLimited',
        reason: 'Rate limited (429)',
        source: 'none',
        profileIndex: profileIndex,
        statusCode: status,
        retryAfter: _parseRetryAfter(retryAfter),
      );
    }
    if (status >= 500) {
      return _ProbeAttempt(
        status: 'unreachable',
        reason: 'Server error ($status)',
        source: 'none',
        profileIndex: profileIndex,
        statusCode: status,
      );
    }
    return null;
  }

  _ProbeAttempt _fromError(Object error, int profileIndex) {
    var status = 'unreachable';
    var reason = 'Connection failed';
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          status = 'timeout';
          reason = 'Timed out';
          break;
        case DioExceptionType.connectionError:
          status = 'unreachable';
          reason = 'Connection failed';
          break;
        default:
          final nested = error.error?.toString().toLowerCase() ?? '';
          if (nested.contains('timeout')) {
            status = 'timeout';
            reason = 'Timed out';
          }
      }
    } else {
      final text = error.toString().toLowerCase();
      if (text.contains('timeout')) {
        status = 'timeout';
        reason = 'Timed out';
      }
    }
    return _ProbeAttempt(
      status: status,
      reason: reason,
      source: 'none',
      profileIndex: profileIndex,
      notes: ['Error: $error'],
    );
  }

  static String _key(SourceProbeRequest request) {
    final signature = (request.headers.entries.toList()
          ..sort((a, b) => a.key.compareTo(b.key)))
        .map((e) => '${e.key}:${e.value}')
        .join('|');
    return '${request.pluginId}|${_hostOf(request.url)}|${request.url}|${request.quality}|$signature';
  }

  static String _hostOf(String url) => Uri.tryParse(url)?.host ?? '';

  static Map<String, String> _withUserAgent(Map<String, String> headers) {
    final result = Map<String, String>.from(headers);
    result.putIfAbsent(
      'User-Agent',
      () => 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
    );
    return result;
  }

  static bool _looksHtml(String contentType, List<int>? prefix) {
    // A content-type label alone is not evidence of an HTML page: CDNs serve
    // real media under text/html or image/jpeg. Trust the bytes first.
    if (prefix != null && prefix.isNotEmpty) {
      if (looksLikeMediaBytes(prefix)) return false;
      final head = String.fromCharCodes(prefix.take(64)).trimLeft().toLowerCase();
      if (head.startsWith('#extm3u')) return false;
      if (head.startsWith('<!doctype') ||
          head.startsWith('<html') ||
          head.startsWith('<head') ||
          head.startsWith('<body')) {
        return true;
      }
      if (head.startsWith('{') || head.startsWith('[')) return true;
    }
    final ct = contentType.toLowerCase();
    if (ct.contains('text/html') || ct.contains('application/json')) {
      // Only treat as HTML when the bytes do not prove otherwise.
      if (prefix != null && prefix.isNotEmpty && looksLikeMediaBytes(prefix)) {
        return false;
      }
      if (prefix == null || prefix.isEmpty) return true;
    }
    return false;
  }

  static String totalReason(int? length) =>
      length != null && length > 0 ? '' : 'Size unknown';

  static Duration? _parseRetryAfter(String? value) {
    if (value == null) return null;
    final seconds = int.tryParse(value.trim());
    if (seconds != null && seconds >= 0) return Duration(seconds: seconds);
    return null;
  }

  static Future<void> _cancelBody(ResponseBody? body) async {
    if (body == null) return;
    try {
      await body.stream.listen(null).cancel();
    } catch (e, s) {
      AppLog.caught('cancel a probe body', e, s);
    }
  }

  /// Reads at most [max] bytes from a response body and cancels it, so a probe
  /// never downloads the file it is measuring.
  static Future<List<int>> _readPrefix(Stream<List<int>>? stream, int max) async {
    if (stream == null) return const <int>[];
    final out = <int>[];
    final done = Completer<void>();
    late StreamSubscription<List<int>> sub;
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    sub = stream.listen(
      (chunk) {
        out.addAll(chunk);
        if (out.length >= max) {
          unawaited(sub.cancel());
          finish();
        }
      },
      onDone: finish,
      onError: (Object _) => finish(),
      cancelOnError: true,
    );
    try {
      await done.future.timeout(const Duration(seconds: 2));
    } on Object {
      await sub.cancel();
    }
    try {
      await sub.cancel();
    } catch (e, s) {
      AppLog.caught('cancel a probe stream', e, s);
    }
    if (out.length > max) return out.sublist(0, max);
    return out;
  }

  Future<void> _acquire(String host) async {
    while (true) {
      if (_active < maxConcurrentProbes &&
          (_activeByHost[host] ?? 0) < maxPerHost) {
        _active++;
        _activeByHost[host] = (_activeByHost[host] ?? 0) + 1;
        return;
      }
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    }
  }

  void _release(String host) {
    _active = _active > 0 ? _active - 1 : 0;
    final current = (_activeByHost[host] ?? 0) - 1;
    if (current <= 0) {
      _activeByHost.remove(host);
    } else {
      _activeByHost[host] = current;
    }
    if (_waiters.isNotEmpty) {
      final waiter = _waiters.removeAt(0);
      if (!waiter.isCompleted) waiter.complete();
    }
  }
}

/// Formats a probe result the same way everywhere: exact size, `~` for an
/// estimate, or "Size unknown".
String formatProbeSize(ProbeResult probe) => probe.sizeLabel;

/// True when [data] looks like an HTML or JSON error page rather than media.
bool looksLikeHtmlBytes(List<int> data) {
  if (data.isEmpty) return false;
  var i = 0;
  while (i < data.length &&
      (data[i] == 0x20 ||
          data[i] == 0x09 ||
          data[i] == 0x0a ||
          data[i] == 0x0d)) {
    i++;
  }
  if (i >= data.length) return false;
  if (data[i] == 0x7b || data[i] == 0x5b) return true; // { or [
  final head = String.fromCharCodes(data.skip(i).take(64)).toLowerCase();
  if (head.startsWith('<!doctype') ||
      head.startsWith('<html') ||
      head.startsWith('<head') ||
      head.startsWith('<body')) {
    return true;
  }
  final sample = String.fromCharCodes(data.take(512)).toLowerCase();
  if (sample.contains('<html') || sample.contains('<!doctype')) return true;
  return false;
}

/// True when [data] is clearly media: MPEG-TS, fMP4, ID3/audio, or a playlist.
bool looksLikeMediaBytes(List<int> data) {
  if (data.isEmpty) return false;
  if (data[0] == 0x47) return true; // MPEG-TS sync
  if (data.length >= 3 &&
      data[0] == 0x49 &&
      data[1] == 0x44 &&
      data[2] == 0x33) {
    return true; // ID3
  }
  if (data.length >= 2 && data[0] == 0xFF && (data[1] & 0xE0) == 0xE0) {
    return true; // MPEG audio sync
  }
  // fMP4: ftyp or moof box within the first 64 bytes.
  final limit = data.length < 64 ? data.length - 3 : 61;
  for (var i = 0; i <= limit; i++) {
    if (data[i] == 0x66 &&
        i + 3 < data.length &&
        data[i + 1] == 0x74 &&
        data[i + 2] == 0x79 &&
        data[i + 3] == 0x70) {
      return true; // ftyp
    }
    if (data[i] == 0x6d &&
        i + 3 < data.length &&
        data[i + 1] == 0x6f &&
        data[i + 2] == 0x6f &&
        data[i + 3] == 0x66) {
      return true; // moof
    }
  }
  final text = String.fromCharCodes(data.take(8)).trimLeft();
  if (text.startsWith('#EXTM3U')) return true;
  return false;
}
