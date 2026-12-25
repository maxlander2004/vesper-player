/// Gesture decisions for the player, kept as pure functions so they can be
/// tested without a device or any Android code.
library;

import 'dart:core';

/// What a double tap on the video area does.
enum PlayerDoubleTapAction { seekBack, seekForward, togglePlay }

class PlayerDoubleTapResult {
  const PlayerDoubleTapResult(this.action, [this.seconds = 0]);
  final PlayerDoubleTapAction action;

  /// Seconds to seek when [action] is a seek.
  final int seconds;
}

/// What a drag on the video area does.
enum PlayerDragAction { none, seek, brightness, volume }

/// Pure decisions used by the player gestures. No Flutter or platform code.
class PlayerGestureDecisions {
  const PlayerGestureDecisions._();

  /// Seconds skipped by one double-tap seek.
  static const int seekSeconds = 10;

  /// Seconds shown in the next-episode countdown before auto-start.
  static const int nextEpisodeCountdownSeconds = 5;

  /// Decide what a double tap does from its horizontal position.
  static PlayerDoubleTapResult doubleTap(double x, double width) {
    if (width <= 0) {
      return const PlayerDoubleTapResult(PlayerDoubleTapAction.togglePlay);
    }
    final leftZone = width * 0.4;
    final rightStart = width * 0.6;
    if (x < leftZone) {
      return const PlayerDoubleTapResult(
        PlayerDoubleTapAction.seekBack,
        seekSeconds,
      );
    }
    if (x > rightStart) {
      return const PlayerDoubleTapResult(
        PlayerDoubleTapAction.seekForward,
        seekSeconds,
      );
    }
    return const PlayerDoubleTapResult(PlayerDoubleTapAction.togglePlay);
  }

  /// Total seek amount for stacked double taps.
  static int stackedSeekSeconds(int tapCount, int direction) {
    if (tapCount < 1) return 0;
    return tapCount * seekSeconds * (direction >= 0 ? 1 : -1);
  }

  /// Decide whether a drag is a seek, a brightness change or a volume change.
  static PlayerDragAction dragAction(
    double totalDx,
    double totalDy,
    bool startedOnLeft, {
    double threshold = 12,
  }) {
    if (totalDx.abs() < threshold && totalDy.abs() < threshold) {
      return PlayerDragAction.none;
    }
    if (totalDx.abs() > totalDy.abs()) {
      return PlayerDragAction.seek;
    }
    return startedOnLeft
        ? PlayerDragAction.brightness
        : PlayerDragAction.volume;
  }

  /// Target time for a horizontal seek drag preview, clamped to the duration.
  static Duration seekPreviewTarget({
    required Duration base,
    required double dx,
    required double width,
    required Duration duration,
  }) {
    if (width <= 0) return base;
    final deltaSeconds = (dx / width * 120).round();
    var targetMs = base.inMilliseconds + deltaSeconds * 1000;
    if (targetMs < 0) targetMs = 0;
    if (duration.inMilliseconds > 0 &&
        targetMs > duration.inMilliseconds) {
      targetMs = duration.inMilliseconds;
    }
    return Duration(milliseconds: targetMs);
  }

  /// Index of the next episode, or null when there is none.
  static int? nextEpisodeIndex(int currentIndex, int episodeCount) {
    final next = currentIndex + 1;
    if (next < 0 || next >= episodeCount) return null;
    return next;
  }

  /// Whether the next episode should start on its own.
  static bool shouldStartNextEpisode({
    required bool autoplayNext,
    required bool isLive,
    required int currentIndex,
    required int episodeCount,
    required bool completed,
  }) {
    if (isLive) return false;
    if (!autoplayNext) return false;
    if (!completed) return false;
    return nextEpisodeIndex(currentIndex, episodeCount) != null;
  }
}
