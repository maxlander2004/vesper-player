import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/playback/stream_proxy.dart';

void main() {
  test('rewrites relative variants, keys and segments to the proxy', () {
    const base = 'https://sun1.example.test/show/master.m3u8';
    const playlist = '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1844545,RESOLUTION=1280x720\n'
        'variant/720.m3u8\n';
    final out = rewriteHlsPlaylist(playlist, base, (url) => 'P:$url');
    expect(out, contains('P:https://sun1.example.test/show/variant/720.m3u8'));
    expect(out, isNot(contains('\nvariant/720.m3u8')));

    const variant = '#EXTM3U\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
        '#EXTINF:4.0,\n'
        'seg0.ts\n';
    final out2 = rewriteHlsPlaylist(
      variant,
      'https://sun1.example.test/show/variant/720.m3u8',
      (url) => 'P:$url',
    );
    expect(
      out2,
      contains('URI="P:https://sun1.example.test/show/variant/key.bin"'),
    );
    expect(out2, contains('P:https://sun1.example.test/show/variant/seg0.ts'));
  });

  test('proxy adds module headers to master, variant, key and segment', () async {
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
            '#EXT-X-TARGETDURATION:4\n'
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

    final raw = HttpClient();
    addTearDown(raw.close);
    final direct = await raw.getUrl(
      Uri.parse('http://127.0.0.1:${server.port}/show/master.m3u8'),
    );
    final directResponse = await direct.close();
    await directResponse.drain<void>();
    expect(directResponse.statusCode, 403);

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

    for (final path in const <String>[
      '/show/master.m3u8',
      '/show/variant/720.m3u8',
      '/show/variant/key.bin',
      '/show/variant/seg0.ts',
    ]) {
      final headers = seen[path]!;
      expect(headers['referer'], 'https://www.movy.sx/', reason: path);
      expect(headers['origin'], 'https://www.movy.sx', reason: path);
      expect(headers['user-agent'], 'Chrome 137', reason: path);
      expect(
        headers['accept'],
        'application/vnd.apple.mpegurl',
        reason: path,
      );
    }
  });
}
