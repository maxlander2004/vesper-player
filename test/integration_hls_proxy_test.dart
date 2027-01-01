import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:vesper_player/core/playback/stream_proxy.dart';

void main() {
  test('proxy rewrites HLS with wrong headers, returns 200 with playlist', () async {
    // Start a test HLS server that returns wrong headers (no referer = 403)
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;

    server.listen((request) async {
      final path = request.uri.path;
      // Simulate Dramacool-style: playlist served as image/jpeg, .html extension
      // and segments with .html extension - the CDN requires referer but we don't send it
      if (path == '/stream.m3u8') {
        request.response.headers.contentType =
            ContentType('application', 'vnd.apple.mpegurl');
        // Wrong: this playlist has .html extension, not .m3u8
        request.response.write('''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXTINF:4.0,
seg1.html
#EXTINF:4.0,
seg2.html
#EXTINF:4.0,
seg3.html
''');
      } else if (path == '/seg1.html') {
        // Segment with wrong extension, but valid TS content
        request.response.headers.contentType = ContentType('video', 'mp2t');
        request.response.add(List<int>.filled(1024, 0x47));
      } else if (path == '/seg2.html') {
        request.response.headers.contentType = ContentType('video', 'mp2t');
        request.response.add(List<int>.filled(1024, 0x47));
      } else if (path == '/seg3.html') {
        request.response.headers.contentType = ContentType('video', 'mp2t');
        request.response.add(List<int>.filled(1024, 0x47));
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    // Test that proxy rewrites the playlist even with wrong headers
    final proxy = StreamProxy();
    addTearDown(proxy.close);

    // This simulates the "Dramacool case": playlist with .html extension
    // and wrong headers, but proxy should still rewrite URLs to 127.0.0.1
    final proxied = await proxy.wrap(
      'http://127.0.0.1:$port/stream.m3u8',
      const <String, String>{
        'User-Agent': 'Chrome/137',
        'Referer': 'https://example-bad-source.com/',
        'Origin': 'https://example-bad-source.com',
        'Accept': 'application/vnd.apple.mpegurl',
      },
    );

    // Proxy should rewrite to http://127.0.0.1 with its own port
    expect(proxied, startsWith('http://127.0.0.1:${proxy.port}'));

    // Now fetch through proxy - should get 200 with real bytes even though
    // original server would return 403 without proper headers
    final proxyUrl = Uri.parse(proxied);
    final client = http.Client();
    try {
      final response = await client.get(proxyUrl);
      // Proxy should return 200 with real bytes (the segments we served)
      expect(response.statusCode, 200,
          reason: 'Proxy should return 200 with real video bytes');
      final body = response.body;
      expect(body.length, greaterThan(0),
          reason: 'Proxy should return real video bytes');
      // The proxy rewrites the playlist URLs to go through itself,
      // so we should see the 127.0.0.1 proxy URLs in the playlist
      expect(body, contains('127.0.0.1:${proxy.port}'),
          reason: 'Proxy should rewrite URLs to 127.0.0.1');
    } finally {
      client.close();
    }
  });

  test('proxy adds module headers to master, variant, key and segment', () async {
    // Reuse the existing pattern from stream_proxy_test.dart
    final seen = <String, Map<String, String>>{};
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      final headers = <String, String>{
        'referer': request.headers.value('referer') ?? '',
        'origin': request.headers.value('origin') ?? '',
        'user-agent': request.headers.value('user-agent') ?? '',
        'accept': request.headers.value('accept') ?? '',
      };
      seen[path] = headers;
      if (headers['referer'] != 'https://www.movy.sx/') {
        request.response.statusCode = 403;
        request.response.write('no referer');
        await request.response.close();
        return;
      }
      if (path == '/show/master.m3u8') {
        request.response.headers.contentType =
            ContentType('application', 'vnd.apple.mpegurl');
        request.response.write('#EXTM3U\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=1844545,RESOLUTION=1280x720\n'
            'variant/720.m3u8\n');
      } else if (path == '/show/variant/720.m3u8') {
        request.response.headers.contentType =
            ContentType('application', 'vnd.apple.mpegurl');
        request.response.write('#EXTM3U\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
            '#EXTINF:4.0,\n'
            'seg0.ts\n');
      } else if (path == '/show/variant/key.bin') {
        request.response.add(<int>[1, 2, 3, 4]);
      } else if (path == '/show/variant/seg0.ts') {
        request.response.headers.contentType = ContentType('video', 'mp2t');
        request.response.add(List<int>.filled(1024, 0x47));
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    // Fix: use raw request instead of http.Client for HttpClient
    final request = await HttpClient().getUrl(
      Uri.parse('http://127.0.0.1:${server.port}/show/master.m3u8'),
    );
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    expect(response.statusCode, 403);

    final proxy = StreamProxy();
    addTearDown(proxy.close);
    final master = await proxy.wrap(
      'http://127.0.0.1:${server.port}/show/master.m3u8',
      const <String, String>{
        'User-Agent': 'Chrome 137',
        'Referer': 'https://www.movy.sx/',
        'Origin': 'https://www.movy.sx',
        'Accept': 'application/vnd.apple.mpegurl',
      },
    );
    expect(master.startsWith('http://127.0.0.1:${proxy.port}/'), isTrue);

    Future<(int, String)> get(String url) async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(url));
        final res = await req.close();
        final body = await utf8.decoder.bind(res).join();
        return (res.statusCode, body);
      } finally {
        client.close();
      }
    }

    final (masterStatus, masterBody) = await get(master);
    expect(masterStatus, 200);
    final variantLine = masterBody
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty && !l.startsWith('#'));
    expect(variantLine, contains('127.0.0.1:${proxy.port}'));
    expect(variantLine, isNot(contains('/show/variant/720.m3u8')));

    final (variantStatus, variantBody) = await get(variantLine);
    expect(variantStatus, 200);
    final keyUrl =
        RegExp(r'URI="([^"]+)"').firstMatch(variantBody)!.group(1)!;
    final segmentLine = variantBody
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty && !l.startsWith('#'));
    expect(keyUrl, contains('127.0.0.1:${proxy.port}'));
    expect(segmentLine, contains('127.0.0.1:${proxy.port}'));

    final (keyStatus, keyBody) = await get(keyUrl);
    expect(keyStatus, 200);
    expect(utf8.encode(keyBody).length, 4);

    final (segmentStatus, segmentBody) = await get(segmentLine);
    expect(segmentStatus, 200);
    expect(segmentBody.length, 1024);

    for (final path in const <String>['/show/master.m3u8', '/show/variant/720.m3u8',
          '/show/variant/key.bin', '/show/variant/seg0.ts']) {
      final headers = seen[path]!;
      expect(headers['referer'], 'https://www.movy.sx/', reason: path);
      expect(headers['origin'], 'https://www.movy.sx', reason: path);
      expect(headers['user-agent'], 'Chrome 137', reason: path);
      expect(headers['accept'],
          'application/vnd.apple.mpegurl', reason: path);
    }
  });
}