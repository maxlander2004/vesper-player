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
      // The sampler cancels mid-response; that is expected.
    }
  });
  return _Fixture(server);
}

Future<void> _media(
  HttpRequest request, {
  int pieces = 10,
  double seconds = 4,
}) async {
  final body = StringBuffer('#EXTM3U\n#EXT-X-VERSION:3\n');
  for (var i = 0; i < pieces; i++) {
    body.write('#EXTINF:$seconds,\npiece$i.ts\n');
  }
  request.response
    ..statusCode = 200
    ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
    ..write(body.toString());
  await request.response.close();
}

String _playlist(int pieces) => '#EXTM3U\n${[
      for (var i = 0; i < pieces; i++) '#EXTINF:4,\npiece$i.ts'
    ].join('\n')}';

void main() {
  group('size without BANDWIDTH', () {
    test('measures pieces that honour Range and multiplies by count', () async {
      const pieceBytes = 1024 * 1024;
      final fixture = await _serve((request) async {
        if (request.uri.path == '/media.m3u8') {
          return _media(request);
        }
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (range == null) {
          request.response.statusCode = 200;
          request.response.headers.contentType = ContentType('video', 'mp2t');
          request.response.add(List<int>.filled(1024, 0x47));
        } else {
          request.response.statusCode = 206;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-65535/$pieceBytes',
          );
          request.response.headers.contentLength = 65536;
          request.response.add(List<int>.filled(65536, 0x47));
        }
        await request.response.close();
      });
      addTearDown(fixture.close);

      final result = await estimateHlsSizeFromSegments(
        mediaText: _playlist(10),
        mediaUrl: fixture.url('/media.m3u8'),
        headers: const {},
      );

      expect(result.bytes, pieceBytes * 10);
      expect(result.isEstimate, isTrue);
      expect(result.reason, contains('pieces sampled'));
    });

    test('measures the real piece when the host ignores Range', () async {
      const pieceBytes = 200 * 1024;
      final fixture = await _serve((request) async {
        if (request.uri.path == '/media.m3u8') {
          return _media(request);
        }
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType('video', 'mp2t');
        request.response.add(List<int>.filled(pieceBytes, 0x47));
        await request.response.close();
      });
      addTearDown(fixture.close);

      final result = await estimateHlsSizeFromSegments(
        mediaText: _playlist(10),
        mediaUrl: fixture.url('/media.m3u8'),
        headers: const {},
      );

      expect(result.bytes, pieceBytes * 10);
    });

    test('a master with no BANDWIDTH is measured exactly', () async {
      const pieceBytes = 512 * 1024;
      final fixture = await _serve((request) async {
        if (request.uri.path == '/master.m3u8') {
          request.response
            ..statusCode = 200
            ..headers.contentType =
                ContentType('application', 'vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXT-X-STREAM-INF:RESOLUTION=854x480\n'
                'media.m3u8\n');
          await request.response.close();
          return;
        }
        if (request.uri.path == '/media.m3u8') {
          return _media(request);
        }
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (range == null) {
          request.response.statusCode = 200;
          request.response.headers.contentType = ContentType('video', 'mp2t');
          request.response.add(List<int>.filled(1024, 0x47));
        } else {
          request.response.statusCode = 206;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-65535/$pieceBytes',
          );
          request.response.headers.contentLength = 65536;
          request.response.add(List<int>.filled(65536, 0x47));
        }
        await request.response.close();
      });
      addTearDown(fixture.close);

      final result = await estimateHlsSize(
        url: fixture.url('/master.m3u8'),
        headers: const {},
        quality: '480',
      );

      expect(result.bytes, pieceBytes * 10);
      expect(result.isEstimate, isFalse);
      expect(result.reason, contains('Measured every piece'));
    });

    test('sampling failure names the reason instead of a bare unknown', () async {
      final fixture = await _serve((request) async {
        if (request.uri.path == '/media.m3u8') {
          return _media(request, pieces: 2);
        }
        request.response.statusCode = 403;
        request.response.headers.contentType = ContentType('text', 'html');
        request.response.write('<html>403</html>');
        await request.response.close();
      });
      addTearDown(fixture.close);

      final result = await estimateHlsSizeFromSegments(
        mediaText: _playlist(2),
        mediaUrl: fixture.url('/media.m3u8'),
        headers: const {},
      );

      expect(result.bytes, 0);
      expect(result.reason, contains('sampling failed'));
      expect(result.reason, contains('403'));
    });
  });
}
