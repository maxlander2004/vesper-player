import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/plugin/stremio_client.dart';

void main() {
  test('a Cloudflare challenge is remembered until the host answers', () async {
    var blocked = true;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      if (blocked) {
        request.response.statusCode = 403;
        request.response.write('<title>Just a moment...</title>');
      } else {
        request.response.write('{"id":"a","name":"A"}');
      }
      request.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}';
    final client = StremioAddonClient();

    await expectLater(
        client.fetchManifest(url), throwsA(isA<StremioException>()));
    expect(StremioAddonClient.challenged.containsKey('127.0.0.1'), isTrue);

    blocked = false;
    await client.fetchManifest(url);
    expect(StremioAddonClient.challenged.containsKey('127.0.0.1'), isFalse);
  });
}
