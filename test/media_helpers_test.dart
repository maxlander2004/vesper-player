import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/download_service.dart';
import 'package:vesper_player/core/media_helpers.dart';
import 'package:vesper_player/core/search/search_engine.dart';

void main() {
  group('image URLs', () {
    test('TMDB originals and large sizes become w300', () {
      expect(
        displayImageUrl('https://image.tmdb.org/t/p/original/abc.jpg'),
        'https://image.tmdb.org/t/p/w300/abc.jpg',
      );
      expect(
        displayImageUrl('https://image.tmdb.org/t/p/w1280/abc.jpg'),
        'https://image.tmdb.org/t/p/w300/abc.jpg',
      );
    });

    test('other hosts and empty values are safe', () {
      expect(displayImageUrl('https://cdn.example/p.jpg'),
          'https://cdn.example/p.jpg');
      expect(displayImageUrl(''), isNull);
      expect(displayImageUrl(null), isNull);
    });
  });

  group('module query cleaning', () {
    test('strips (YYYY) and bare years', () {
      expect(cleanModuleQuery('Avatar (2009)'), 'Avatar');
      expect(cleanModuleQuery('Avatar 2009'), 'Avatar');
      expect(cleanModuleQuery('2001 A Space Odyssey'), 'A Space Odyssey');
      expect(cleanModuleQuery('The   Matrix  1999'), 'The Matrix');
    });
  });

  group('short reasons', () {
    test('playback reasons stay short and plain', () {
      expect(shortPlaybackReason('HTTP 410 link expired'), 'link expired');
      expect(shortPlaybackReason('TimeoutException'), 'source did not answer');
      expect(shortPlaybackReason('Widevine DRM protected'),
          'video is locked (DRM)');
      expect(shortPlaybackReason('HTTP 401 proxy'), 'source refused the link');
    });

    test('download reasons never show a raw status code', () {
      expect(shortDownloadReason('HTTP 403 refused'), 'source refused the link');
      expect(shortDownloadReason('HTTP 200 is fine'), isNot(contains('200')));
      expect(shortDownloadReason('HTTP 404'), 'link expired');
      expect(shortDownloadReason('timeout'), 'source did not answer');
    });
  });

  group('resume and 200 response', () {
    test('200 to a Range request restarts from zero', () {
      expect(
        resumeBytePositionFromRangeResponse(
          statusCode: 200,
          contentRange: null,
          existingBytes: 4096,
        ),
        0,
      );
    });
  });

  group('live stall timeout', () {
    test('a live channel is stopped after 15 seconds', () {
      expect(kLiveStallTimeout, const Duration(seconds: 15));
    });
  });

  group('cold start source gate', () {
    test('waiters finish only after sources are loaded', () async {
      final gate = SourcesReadyGate();
      var done = false;
      final waiting = gate.wait().then((_) => done = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(done, isFalse);
      gate.markLoaded();
      await waiting;
      expect(done, isTrue);
      await gate.wait();
    });
  });

  group('parallel streaming search', () {
    test('first answer streams before the slow module', () async {
      final fast = Completer<String>();
      final slow = Completer<String>();
      final got = <String>[];
      final run = runParallelSearchTasks<String>(
        [() => fast.future, () => slow.future],
        onResult: got.add,
        onError: (_) {},
        timeout: const Duration(seconds: 2),
      );
      await Future<void>.delayed(Duration.zero);
      fast.complete('fast');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(got, ['fast']);
      slow.complete('slow');
      await run;
      expect(got, ['fast', 'slow']);
    });

    test('module over 8 s is dropped from the search', () async {
      final slow = Completer<String>();
      final errors = <Object>[];
      final got = <String>[];
      await runParallelSearchTasks<String>(
        [() => slow.future],
        onResult: got.add,
        onError: errors.add,
        timeout: const Duration(milliseconds: 30),
      );
      expect(got, isEmpty);
      expect(errors, hasLength(1));
      expect(kSearchTimeout, const Duration(seconds: 20));
    });
  });
}
