import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/download_service.dart';

void main() {
  group('piece-level resume', () {
    test('skips the contiguous prefix of completed pieces', () {
      expect(hlsResumeIndex('[0,1,2,3]', 0, 10), 4);
      expect(hlsResumeIndex('[1,2]', 0, 10), 0);
      expect(hlsResumeIndex(null, 3, 10), 3);
      expect(hlsResumeIndex('not json', 3, 10), 3);
      // A stored state behind the row's fallback never moves backwards.
      expect(hlsResumeIndex('[0]', 5, 10), 5);
    });

    test('failure log keeps the last 20 piece lines plus the header', () {
      var log = 'run #1 · host cdn.example';
      for (var i = 0; i < 25; i++) {
        log = appendHlsFailureLog(
          log,
          'piece $i · cdn.example · HTTP 403 · video/mp2t · 0B · '
              'headers: Referer · 2026-12-08T00:00:00Z',
        );
      }
      final lines = log.split('\n');
      expect(lines.first, 'run #1 · host cdn.example');
      expect(lines.where((l) => l.startsWith('piece ')).length, 20);
      expect(lines.any((l) => l.startsWith('piece 24 ')), isTrue);
      expect(lines.any((l) => l.startsWith('piece 4 ')), isFalse);
    });
  });
}
