import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';

void main() {
  setUp(() => SourceInfoService.instance.clearCache());

  test('an HTML player page is followed to the playlist inside it', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final path = request.uri.path;
      if (path == '/page') {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.html
          ..write('<html><script>player.setup({file:"/playlist.m3u8"});'
              '</script></html>');
      } else if (path == '/playlist.m3u8') {
        request.response
          ..statusCode = 200
          ..headers.contentType =
              ContentType('application', 'vnd.apple.mpegurl')
          ..write('#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=854x480\n'
              'v.m3u8\n');
      } else {
        request.response
          ..statusCode = 200
          ..headers.contentType =
              ContentType('application', 'vnd.apple.mpegurl')
          ..write('#EXTM3U\n#EXTINF:10,\npiece.ts\n');
      }
      await request.response.close();
    });

    expect(
      extractMediaUrlFromHtml(
        '<html><script>player.setup({file:"/playlist.m3u8"});'
        '</script></html>',
      ),
      '/playlist.m3u8',
    );

    final result = await SourceInfoService.instance.info(SourceProbeRequest(
      url: 'http://127.0.0.1:${server.port}/page',
      isHls: true,
      quality: '480',
      pluginId: 'html-test',
    ));

    expect(result.ok, isTrue,
        reason: '${result.status} | ${result.reason} | ${result.debugLog}');
    expect(result.total, 1250000); // 1 Mbps * 10 s
    expect(result.isEstimate, isTrue);
  });
}
