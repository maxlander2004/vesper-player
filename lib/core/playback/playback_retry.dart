/// Retry rules for playback, kept as pure functions so they can be tested
/// without a device.
library;

/// Backoff in seconds for a playback retry attempt (1-based).
int playbackRetryBackoffSeconds(int attempt) {
  if (attempt <= 1) return 2;
  return 5;
}

/// Maximum number of retries on the same URL before moving to the next server.
const int playbackMaxSameUrlRetries = 2;

/// Whether a playback error message looks like a network problem that is worth
/// retrying on the same URL.
bool isPlaybackNetworkError(String message) {
  final l = message.toLowerCase();
  return l.contains('-110') ||
      l.contains('timed out') ||
      l.contains('timeout') ||
      l.contains('connection reset') ||
      l.contains('input/output error') ||
      l.contains('tcp:') ||
      l.contains('server returned 5') ||
      l.contains('0xffffff92');
}

/// Whether the player should retry the same URL for this attempt.
bool shouldRetrySameUrl(String message, int attempt) {
  if (attempt >= playbackMaxSameUrlRetries) return false;
  return isPlaybackNetworkError(message);
}
