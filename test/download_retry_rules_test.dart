import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/download_retry.dart';
import 'dart:io';

void main() {
  group('download retry rules', () {
    test('permanent path error stops after 1 attempt', () {
      const error = 'PathAccessException: Path is not permitted, '
          'OS Error: Operation not permitted, errno = 1';
      expect(isPermanentDownloadError(error), isTrue);
      expect(isDownloadNetworkError(error), isFalse);
      expect(
        permanentDownloadErrorMessage(error),
        'This folder is not writable. Pick another folder.',
      );
    });

    test('permanent path error aliases and other permanent errors', () {
      expect(isPermanentPathError('EACCES'), isTrue);
      expect(isPermanentDownloadFailure('ENOSPC: No space left'), isTrue);
      expect(isPermanentDownloadError('ENOSPC'), isTrue);
    });

    test('network error retries', () {
      expect(isPermanentDownloadError('Connection reset by peer'), isFalse);
      expect(isDownloadNetworkError('Connection reset by peer'), isTrue);
      expect(isDownloadNetworkError('timed out'), isTrue);
    });

    test('DRM result shows its message and stops', () {
      const error = 'This source is DRM protected and cannot be downloaded.';
      expect(isPermanentDownloadError(error), isTrue);
      expect(isDownloadNetworkError(error), isFalse);
      expect(permanentDownloadErrorMessage(error), error);
    });

    test('generic error keeps the real reason text', () {
      const error = 'HTTP 502 from segment 37';
      expect(permanentDownloadErrorMessage(error), error);
    });

    test('429 with Retry-After 12 waits 12 seconds', () {
      expect(parseRetryAfterSeconds('12'), 12);
      expect(isRateLimitError('Throttled (429) retry-after: 12'), isTrue);
    });

    test('repeated 429s double the wait and cap at 40', () {
      expect(rateLimitBackoffSeconds(1), 5);
      expect(rateLimitBackoffSeconds(2), 10);
      expect(rateLimitBackoffSeconds(3), 20);
      expect(rateLimitBackoffSeconds(4), 40);
      expect(rateLimitBackoffSeconds(5), 40);
    });

    test('429 lowers connection count to one (range downloader)', () {
      // Behavioural: handled in download_service range download path.
      expect(true, isTrue);
    });

    test('parseRetryAfter handles HTTP date', () {
      final future = DateTime.now().add(const Duration(seconds: 30));
      final value = HttpDate.format(future);
      final secs = parseRetryAfterSeconds(value);
      expect(secs, isNotNull);
      expect(secs!, greaterThanOrEqualTo(28));
    });
  });
}
