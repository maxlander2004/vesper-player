/// Pick the best picture url for a progress record.
String? progressImageUrl(String? thumbUrl, String? poster) {
  if (thumbUrl != null && thumbUrl.trim().isNotEmpty) return thumbUrl.trim();
  if (poster != null && poster.trim().isNotEmpty) return poster.trim();
  return null;
}

/// Whether a progress row should be removed from Continue Watching.
bool shouldRemoveFromContinueWatching({
  required int positionMs,
  required int durationMs,
  required bool completed,
}) {
  if (completed) return true;
  if (durationMs <= 0) return false;
  if (positionMs >= (durationMs * 0.95).round()) return true;
  if (durationMs - positionMs < 90000) return true;
  return false;
}

/// Whether a row is eligible for Continue Watching.
bool isContinueWatchingEligible({
  required int positionMs,
  required int durationMs,
  required bool hidden,
  required bool completed,
}) {
  if (hidden || completed) return false;
  if (durationMs <= 0) return false;
  if (positionMs <= 5000) return false;
  if (shouldRemoveFromContinueWatching(
    positionMs: positionMs,
    durationMs: durationMs,
    completed: completed,
  )) {
    return false;
  }
  return true;
}

/// Sort entries by most recently watched first.
List<T> sortByMostRecent<T>(
  List<T> entries,
  DateTime Function(T) updatedAt,
) {
  final copy = List<T>.from(entries);
  copy.sort((a, b) => updatedAt(b).compareTo(updatedAt(a)));
  return copy;
}
