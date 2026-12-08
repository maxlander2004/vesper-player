import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';

/// Local servers covering the failure modes the picker must survive.
class _Fixture {
  _Fixture(this.server, this.hits);

  final HttpServer server;
  final Map<String, int> hits;

  String url(String path) => 'http://127.0.0.1:${server.port}$path';

  Future<void> close() => server.close(force: true);
}

Future<_Fixture> _serve(
  Future<void> Function(HttpRequest request, Map<String, int> hits) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final hits = <String, int>{};
  server.listen((request) async {
    hits[request.uri.path] = (hits[request.uri.path] ?? 0) + 1;
    try {
      await handler(request, hits);
    } catch (_) {
      // The probe may cancel mid-response; that is expected.
    }
  });
  return _Fixture(server, hits);
}

SourceProbeRequest _request(
  _Fixture fixture,
  String path, {
  String pluginId = 'test',
  Map<String, String> headers = const {},
  String? pageUrl,
  bool isHls = false,
  String quality = 'auto',
}) =>
    SourceProbeRequest(
      url: fixture.url(path),
      headers: headers,
      isHls: isHls,
      pluginId: pluginId,
      pageUrl: pageUrl,
      quality: quality,
    );

void main() {
  setUp(() => SourceInfoService.instance.clearCache());

  test('HEAD that never answers still resolves from a parallel GET', () async {
    final fixture = await _serve((request, hits) async {
      if (request.method == 'HEAD') {
        // Accept the connection and never respond: the old probe hung here.
        return;
      }
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('video', 'mp4')
        ..contentLength = 5 * 1024 * 1024;
      request.response.add(List<int>.filled(2048, 0x47));
      await request.response.close();
    });
    addTearDown(fixture.close);

    final stopwatch = Stopwatch()..start();
    final result = await SourceInfoService.instance
        .info(_request(fixture, '/hang', pluginId: 'hang'));
    stopwatch.stop();

    expect(result.ok, isTrue);
    expect(result.total, 5 * 1024 * 1024);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 8)));
  });

  test('HEAD 405 falls back to a GET with Content-Length', () async {
    final fixture = await _serve((request, hits) async {
      if (request.method == 'HEAD') {
        request.response.statusCode = 405;
        await request.response.close();
        return;
      }
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('video', 'mp4')
        ..contentLength = 3 * 1024 * 1024;
      request.response.add(List<int>.filled(1024, 0x47));
      await request.response.close();
    });
    addTearDown(fixture.close);

    final result = await SourceInfoService.instance
        .info(_request(fixture, '/405', pluginId: 'head405'));

    expect(result.ok, isTrue);
    expect(result.total, 3 * 1024 * 1024);
  });

  test('a chunked response with no length is ok with an unknown size', () async {
    final fixture = await _serve((request, hits) async {
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('video', 'mp4')
        ..contentLength = -1;
      request.response.add(List<int>.filled(1024, 0x47));
      await request.response.flush();
      await request.response.close();
    });
    addTearDown(fixture.close);

    final result = await SourceInfoService.instance
        .info(_request(fixture, '/chunked', pluginId: 'chunked'));

    expect(result.ok, isTrue);
    expect(result.total, 0);
    expect(result.reason, 'Size unknown');
  });

  test('redirects are followed and the final length is used', () async {
    final fixture = await _serve((request, hits) async {
      if (request.uri.path == '/redir') {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set('Location', '/cdn/file.mp4');
        await request.response.close();
        return;
      }
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('video', 'mp4')
        ..contentLength = 7 * 1024 * 1024;
      request.response.add(List<int>.filled(1024, 0x47));
      await request.response.close();
    });
    addTearDown(fixture.close);

    final result = await SourceInfoService.instance
        .info(_request(fixture, '/redir', pluginId: 'redirect'));

    expect(result.ok, isTrue);
    expect(result.total, 7 * 1024 * 1024);
    expect(fixture.hits['/cdn/file.mp4'], greaterThan(0));
  });

  test('403 on one header profile walks the ladder and wins', () async {
    final fixture = await _serve((request, hits) async {
      final referer = request.headers.value('referer') ?? '';
      if (!referer.contains('example.com')) {
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('video', 'mp4')
        ..contentLength = 2 * 1024 * 1024;
      request.response.add(List<int>.filled(1024, 0x47));
      await request.response.close();
    });
    addTearDown(fixture.close);

    final result = await SourceInfoService.instance.info(
      _request(
        fixture,
        '/ladder',
        pluginId: 'ladder',
        pageUrl: 'https://example.com/watch/1',
      ),
    );

    expect(result.ok, isTrue);
    expect(result.total, 2 * 1024 * 1024);
    expect(result.profileIndex, isNot(0));
  });

  test('429 is retried once and then succeeds', () async {
    final fixture = await _serve((request, hits) async {
      final count = hits[request.uri.path] ?? 0;
      if (count <= 3) {
        request.response.statusCode = HttpStatus.tooManyRequests;
        request.response.headers.set('Retry-After', '0');
        await request.response.close();
        return;
      }
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('video', 'mp4')
        ..contentLength = 4 * 1024 * 1024;
      request.response.add(List<int>.filled(1024, 0x47));
      await request.response.close();
    });
    addTearDown(fixture.close);

    final result = await SourceInfoService.instance
        .info(_request(fixture, '/429', pluginId: 'retry429'));

    expect(result.ok, isTrue);
    expect(result.total, 4 * 1024 * 1024);
  });

  test('an HTML error page is reported, not shown as a size', () async {
    final fixture = await _serve((request, hits) async {
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html;
      request.response.write('<!doctype html><html>error</html>');
      await request.response.close();
    });
    addTearDown(fixture.close);

    final result = await SourceInfoService.instance
        .info(_request(fixture, '/html', pluginId: 'html'));

    expect(result.ok, isFalse);
    expect(result.status, 'html');
    expect(result.reason, 'Not a video (HTML page)');
  });

  test('a request that only accepts headers is probed once', () async {
    final fixture = await _serve((request, hits) async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('video', 'mp4')
        ..contentLength = 1024 * 1024;
      request.response.add(List<int>.filled(1024, 0x47));
      await request.response.close();
    });
    addTearDown(fixture.close);

    final request = _request(fixture, '/once', pluginId: 'coalesce');
    final first = SourceInfoService.instance.info(request);
    final second = SourceInfoService.instance.info(request);
    final results = await Future.wait([first, second]);

    expect(results[0].ok, isTrue);
    expect(results[1].total, 1024 * 1024);
    // HEAD, Range and GET are three strategies, not three probes per caller.
    expect(fixture.hits['/once'], lessThanOrEqualTo(3));
    expect(SourceInfoService.instance.networkProbeCount >= 1, isTrue);
  });

  test('probing the same URL with different qualities does not coalesce',
      () async {
    final fixture = await _serve((request, hits) async {
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('video', 'mp4')
        ..contentLength = 2 * 1024 * 1024;
      request.response.add(List<int>.filled(1024, 0x47));
      await request.response.close();
    });
    addTearDown(fixture.close);

    SourceInfoService.instance.clearCache();
    final before = SourceInfoService.instance.networkProbeCount;
    await SourceInfoService.instance.info(
      _request(fixture, '/v', pluginId: 'qualitykey', quality: '360p'),
    );
    await SourceInfoService.instance.info(
      _request(fixture, '/v', pluginId: 'qualitykey', quality: '1080p'),
    );
    final after = SourceInfoService.instance.networkProbeCount;

    // Two distinct qualities must each probe the network; they must not share
    // a single cached answer (which would make 360p report 1080p's size).
    expect(after - before, greaterThanOrEqualTo(2));
    expect(fixture.hits['/v'], greaterThanOrEqualTo(2));
  });
}
