import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';

class _Fixture {
  _Fixture(this.server);

  final HttpServer server;

  String url(String path) => 'http://127.0.0.1:${server.port}$path';

  Future<void> close() => server.close(force: true);
}

Future<_Fixture> _serve(
  Future<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    try {
      await handler(request);
    } catch (_) {
      // A probe cancels mid-response; that is expected.
    }
  });
  return _Fixture(server);
}

const int _pieceBytes = 900 * 1024;
const int _pieceCount = 6;

Future<void> _respond(HttpRequest request) async {
  final path = request.uri.path;
  if (path == '/master.m3u8') {
    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
      ..write('#EXTM3U\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720\n'
          'media.m3u8\n');
    await request.response.close();
    return;
  }
  if (path == '/media.m3u8') {
    final body = StringBuffer('#EXTM3U\n#EXT-X-VERSION:3\n');
    for (var i = 0; i < _pieceCount; i++) {
      body.write('#EXTINF:4.0,\npiece$i.ts\n');
    }
    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
      ..write(body.toString());
    await request.response.close();
    return;
  }
  // A real piece: it states its full length in Content-Range.
  request.response
    ..statusCode = 206
    ..headers.contentType = ContentType('video', 'mp2t')
    ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-0/$_pieceBytes')
    ..headers.contentLength = 1
    ..add(const [0x47]);
  await request.response.close();
}

void main() {
  test('the picker measures real piece sizes, not the declared bandwidth',
      () async {
    final fixture = await _serve(_respond);
    addTearDown(fixture.close);

    final result = await estimateHlsSize(
      url: fixture.url('/master.m3u8'),
      headers: const {},
      quality: '720p',
    );

    // The peak bitrate (800 kbps for 24 s) would say about 2.4 MB. The pieces
    // really weigh 5.3 MB, and that is what the user must see.
    expect(result.bytes, _pieceBytes * _pieceCount);
    expect(result.isEstimate, isFalse);
    expect(result.reason, contains('Measured every piece'));
  });

  test('a host that hides piece sizes still yields an estimate, never zero',
      () async {
    final fixture = await _serve((request) async {
      if (request.uri.path.endsWith('.m3u8')) return _respond(request);
      request.response.statusCode = 403;
      await request.response.close();
    });
    addTearDown(fixture.close);

    final result = await estimateHlsSize(
      url: fixture.url('/master.m3u8'),
      headers: const {},
      quality: '720p',
    );

    // Nothing could be measured, so the declared bandwidth is the fallback.
    expect(result.bytes, greaterThan(0));
    expect(result.isEstimate, isTrue);
  });
}
