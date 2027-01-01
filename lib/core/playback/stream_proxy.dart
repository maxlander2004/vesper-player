import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Rewrites every URL in an HLS playlist so the player asks the local proxy
/// for variants, keys, maps, subtitles and segments as well as the playlist.
///
/// [wrap] receives an absolute URL and returns the local URL that serves it.
/// Relative URLs are resolved against [baseUrl], which must be the final URL
/// of the playlist after any redirects.
String rewriteHlsPlaylist(
  String playlist,
  String baseUrl,
  String Function(String url) wrap,
) {
  final base = Uri.tryParse(baseUrl);
  if (base == null) return playlist;
  final out = <String>[];
  final uriAttribute = RegExp(r'URI="([^"]+)"');
  for (final raw in playlist.split('\n')) {
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      out.add('');
      continue;
    }
    if (trimmed.startsWith('#')) {
      out.add(trimmed.replaceAllMapped(uriAttribute, (m) {
        final ref = m.group(1) ?? '';
        if (ref.isEmpty) return m.group(0)!;
        final resolved = base.resolve(ref).toString();
        return 'URI="${wrap(resolved)}"';
      }));
    } else {
      final resolved = base.resolve(trimmed).toString();
      out.add(wrap(resolved));
    }
  }
  return out.join('\n');
}

class _ProxySession {
  _ProxySession(this.rootUrl, this.headers);

  final String rootUrl;
  final Map<String, String> headers;
}

/// A small loopback HTTP proxy for playback.
///
/// Some providers refuse a media request (playlist, key or segment) unless the
/// module's User-Agent, Origin, Referer and Accept headers are present on every
/// request. A player only knows how to send headers for the first URL. This
/// proxy sits on 127.0.0.1, adds the headers to every upstream request, and
/// rewrites HLS playlists so the next request also comes back through it.
class StreamProxy {
  StreamProxy({HttpClient? client})
      : _client = client ?? HttpClient() {
    _client.autoUncompress = false;
  }

  final HttpClient _client;
  HttpServer? _server;
  Future<void>? _starting;
  int _nextSession = 0;
  final Map<String, _ProxySession> _sessions = <String, _ProxySession>{};

  int get port => _server?.port ?? 0;

  Future<void> _ensureStarted() {
    if (_server != null) return Future<void>.value();
    final pending = _starting;
    if (pending != null) return pending;
    final start = () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        unawaited(_handle(request));
      });
      _server = server;
    }();
    _starting = start;
    return start.whenComplete(() {
      if (identical(_starting, start)) _starting = null;
    });
  }

  /// Starts the proxy when needed and returns a local URL that plays [url]
  /// with [headers] added to every upstream request.
  Future<String> wrap(
    String url,
    Map<String, String> headers, {
    bool isHls = false,
  }) async {
    await _ensureStarted();
    final sessionId = 's${++_nextSession}';
    _sessions[sessionId] = _ProxySession(url, Map<String, String>.from(headers));
    // The player picks its reader from the file name, so keep one on the link.
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    final name = isHls || path.endsWith('.m3u8')
        ? '/index.m3u8'
        : path.endsWith('.mpd')
            ? '/index.mpd'
            : '';
    final local = _proxyUrl(sessionId, url);
    return name.isEmpty ? local : local.replaceFirst('?u=', '$name?u=');
  }

  String _proxyUrl(String sessionId, String targetUrl) {
    final encoded = base64Url.encode(utf8.encode(targetUrl));
    return 'http://127.0.0.1:$port/p/$sessionId?u=$encoded';
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
        return;
      }
      final segments = request.uri.pathSegments;
      if (segments.length < 2 || segments[0] != 'p') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final sessionId = segments[1];
      final session = _sessions[sessionId];
      if (session == null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final encoded = request.uri.queryParameters['u'];
      var target = session.rootUrl;
      if (encoded != null && encoded.isNotEmpty) {
        target = utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
      }
      final uri = Uri.tryParse(target);
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        return;
      }
      await _forward(request, sessionId, session, uri);
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {
        // The player may have dropped the connection already.
      }
    }
  }

  Future<void> _forward(
    HttpRequest incoming,
    String sessionId,
    _ProxySession session,
    Uri uri,
  ) async {
    final upstream = await _client.openUrl(
      incoming.method == 'HEAD' ? 'HEAD' : 'GET',
      uri,
    );
    upstream.followRedirects = true;
    upstream.maxRedirects = 5;
    session.headers.forEach((key, value) {
      final lower = key.toLowerCase();
      if (lower == 'host' ||
          lower == 'content-length' ||
          lower == 'connection' ||
          lower == 'accept-encoding') {
        return;
      }
      if (value.isNotEmpty) upstream.headers.set(key, value, preserveHeaderCase: false);
    });
    // Ask for the raw bytes: a gzip playload would hide #EXTM3U and break the
    // playlist rewrite (and binary segments must stay byte-for-byte).
    upstream.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final range = incoming.headers.value(HttpHeaders.rangeHeader);
    if (range != null && range.isNotEmpty) {
      upstream.headers.set(HttpHeaders.rangeHeader, range);
    }
    final response = await upstream.close();

    final finalUrl = response.redirects.isEmpty
        ? uri
        : uri.resolveUri(response.redirects.last.location);
    final contentType = response.headers.contentType?.mimeType.toLowerCase() ?? '';
    final path = finalUrl.path.toLowerCase();
    var looksPlaylist = contentType.contains('mpegurl') ||
        path.endsWith('.m3u8') ||
        uri.path.toLowerCase().endsWith('.m3u8');

    final okStatus = response.statusCode >= 200 && response.statusCode < 300;

    incoming.response.statusCode = response.statusCode;
    final type = response.headers.contentType;

    // Look at the first few bytes only, then pass the rest along as it arrives.
    // A whole movie must never be collected in memory before the player sees it.
    final body = StreamIterator<List<int>>(response);
    try {
      final first = <int>[];
      if (incoming.method != 'HEAD') {
        while (first.length < 16 && await body.moveNext()) {
          first.addAll(body.current);
        }
      }
      Stream<List<int>> all() async* {
        if (first.isNotEmpty) yield first;
        while (await body.moveNext()) {
          yield body.current;
        }
      }

      final head = utf8.decode(first.take(16).toList(), allowMalformed: true);
      looksPlaylist = looksPlaylist || head.trimLeft().startsWith('#EXTM3U');

      if (looksPlaylist && okStatus && incoming.method != 'HEAD') {
        final bytes = await all().fold<List<int>>(
          <int>[],
          (collected, part) => collected..addAll(part),
        );
        final text = utf8.decode(bytes, allowMalformed: true);
        if (text.trimLeft().startsWith('#EXTM3U')) {
          final out = utf8.encode(rewriteHlsPlaylist(
            text,
            finalUrl.toString(),
            (target) => _proxyUrl(sessionId, target),
          ));
          incoming.response.headers.set(
            HttpHeaders.contentTypeHeader,
            'application/vnd.apple.mpegurl; charset=utf-8',
          );
          incoming.response.contentLength = out.length;
          incoming.response.add(out);
        } else {
          // Not a playlist after all: forward the bytes unchanged.
          if (type != null) {
            incoming.response.headers.set(
              HttpHeaders.contentTypeHeader,
              type.toString(),
            );
          }
          incoming.response.add(bytes);
        }
        await incoming.response.close();
        return;
      }

      if (type != null) {
        incoming.response.headers.set(
          HttpHeaders.contentTypeHeader,
          type.toString(),
        );
      }
      for (final name in const <String>[
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
        HttpHeaders.cacheControlHeader,
        HttpHeaders.etagHeader,
      ]) {
        final values = response.headers[name];
        if (values != null && values.isNotEmpty) {
          incoming.response.headers.set(name, values.join(', '));
        }
      }
      if (response.contentLength >= 0) {
        incoming.response.contentLength = response.contentLength;
      }
      if (incoming.method != 'HEAD') {
        await incoming.response.addStream(all());
      }
      await incoming.response.close();
    } finally {
      await body.cancel();
    }
  }

  /// Frees every session and closes the listening socket.
  Future<void> close() async {
    _sessions.clear();
    final server = _server;
    _server = null;
    if (server != null) await server.close(force: true);
    _client.close(force: true);
  }
}
