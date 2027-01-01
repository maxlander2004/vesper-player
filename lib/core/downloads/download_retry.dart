/// Retry rules for downloads, kept as pure functions so they can be tested
/// without a device.
library;

import 'dart:io';

/// Errors that must never be retried: permission, space, path and DRM.
bool isPermanentDownloadError(Object? error) {
  final text = (error ?? '').toString().toLowerCase();
  if (text.contains('pathaccessexception') ||
      text.contains('operation not permitted') ||
      text.contains('permission denied') ||
      text.contains('eacces') ||
      text.contains('enospc') ||
      text.contains('no space left') ||
      text.contains('read-only file system') ||
      text.contains('this folder is not writable') ||
      text.contains('drm protected') ||
      text.contains('protected stream') ||
      text.contains('video is locked (drm)') ||
      text.contains('protected') ||
      text.contains('html') ||
      text.contains('json') ||
      text.contains('not a video') ||
      text.contains('not media') ||
      text.contains('empty response') ||
      text.contains('server refused') ||
      text.contains('link expired') ||
      text.contains('http 4')) {
    return true;
  }
  return false;
}

/// Convenience alias used by callers that speak of path errors.
bool isPermanentPathError(Object? error) => isPermanentDownloadError(error);

/// Convenience alias used by callers that speak of download failures.
bool isPermanentDownloadFailure(Object? error) => isPermanentDownloadError(error);

/// Whether an error is a network problem worth retrying.
bool isDownloadNetworkError(Object? error) {
  final text = (error ?? '').toString().toLowerCase();
  return text.contains('timeout') ||
      text.contains('timed out') ||
      text.contains('connection') ||
      text.contains('network') ||
      text.contains('socket') ||
      text.contains('reset by peer') ||
      text.contains('no address associated') ||
      text.contains('failed host lookup');
}

/// Plain user-facing message for a permanent download error.
String permanentDownloadErrorMessage(Object? error) {
  final text = (error ?? '').toString().toLowerCase();
  if (text.contains('drm') || text.contains('protected')) {
    return 'This source is DRM protected and cannot be downloaded.';
  }
  if (text.contains('enospc') || text.contains('no space left')) {
    return 'Not enough space on this device.';
  }
  if (text.contains('pathaccess') ||
      text.contains('operation not permitted') ||
      text.contains('permission denied') ||
      text.contains('eacces') ||
      text.contains('read-only file system') ||
      text.contains('not writable')) {
    return 'This folder is not writable. Pick another folder.';
  }
  final raw = (error ?? '').toString().trim();
  if (raw.isEmpty) return 'Download failed.';
  return raw.length <= 180 ? raw : '${raw.substring(0, 180)}...';
}

/// True when the error is a 429 rate limit.
bool isRateLimitError(Object? error) {
  final text = (error ?? '').toString().toLowerCase();
  return text.contains('429') ||
      text.contains('throttled') ||
      text.contains('rate limit') ||
      text.contains('too many requests');
}

/// Parse a Retry-After header value into seconds.
int? parseRetryAfterSeconds(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  final secs = int.tryParse(trimmed);
  if (secs != null) return secs;
  try {
    final date = HttpDate.parse(trimmed);
    final diff = date.difference(DateTime.now()).inSeconds;
    return diff > 0 ? diff : 0;
  } catch (_) {
    return null;
  }
}

/// Backoff seconds for repeated 429s without a Retry-After header.
int rateLimitBackoffSeconds(int attempt) {
  const seq = [5, 10, 20, 40];
  return seq[(attempt - 1).clamp(0, seq.length - 1)];
}
