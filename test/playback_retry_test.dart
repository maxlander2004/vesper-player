import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/playback/playback_retry.dart';

void main() {
  group('retry rules', () {
    test('network errors are retryable', () {
      expect(isPlaybackNetworkError('connection reset by peer'), isTrue);
      expect(isPlaybackNetworkError('timed out'), isTrue);
      expect(isPlaybackNetworkError('0xffffff92'), isTrue);
    });

    test('non-network errors are not retryable', () {
      expect(isPlaybackNetworkError('404 not found'), isFalse);
    });

    test('same URL retried at most twice', () {
      expect(shouldRetrySameUrl('timed out', 0), isTrue);
      expect(shouldRetrySameUrl('timed out', 1), isTrue);
      expect(shouldRetrySameUrl('timed out', 2), isFalse);
    });

    test('backoff is 2s then 5s', () {
      expect(playbackRetryBackoffSeconds(1), 2);
      expect(playbackRetryBackoffSeconds(2), 5);
    });
  });
}
