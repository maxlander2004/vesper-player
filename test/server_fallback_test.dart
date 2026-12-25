import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/models.dart';

StreamSource src(String name, String url) => StreamSource(
      url: url,
      type: 'mp4',
      serverName: name,
    );

void main() {
  group('server fallback order', () {
    test('picks the first unfailed server that is not the current one', () {
      final sources = [
        src('s1', 'u1'),
        src('s2', 'u2'),
        src('s3', 'u3'),
      ];
      expect(nextServerIndex(sources, 0, <String>{}), 1);
    });

    test('skips failed servers', () {
      final sources = [
        src('s1', 'u1'),
        src('s2', 'u2'),
        src('s3', 'u3'),
      ];
      final failed = {streamSourceKey(sources[1])};
      expect(nextServerIndex(sources, 0, failed), 2);
    });

    test('returns null when every other server has failed', () {
      final sources = [
        src('s1', 'u1'),
        src('s2', 'u2'),
      ];
      final failed = {streamSourceKey(sources[1])};
      expect(nextServerIndex(sources, 0, failed), isNull);
    });

    test('does not return the current server', () {
      final sources = [src('s1', 'u1')];
      expect(nextServerIndex(sources, 0, <String>{}), isNull);
    });
  });
}
