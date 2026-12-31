import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/download_retry.dart';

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
  });
}
