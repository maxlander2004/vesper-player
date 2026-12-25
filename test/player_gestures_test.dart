import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/playback/player_gestures.dart';

void main() {
  group('double tap', () {
    test('left third seeks back 10s', () {
      final r = PlayerGestureDecisions.doubleTap(10, 300);
      expect(r.action, PlayerDoubleTapAction.seekBack);
      expect(r.seconds, 10);
    });
    test('right third seeks forward 10s', () {
      final r = PlayerGestureDecisions.doubleTap(290, 300);
      expect(r.action, PlayerDoubleTapAction.seekForward);
      expect(r.seconds, 10);
    });
    test('middle toggles play', () {
      final r = PlayerGestureDecisions.doubleTap(150, 300);
      expect(r.action, PlayerDoubleTapAction.togglePlay);
    });
  });

  group('stacked seek', () {
    test('accumulates', () {
      expect(PlayerGestureDecisions.stackedSeekSeconds(2, 1), 20);
      expect(PlayerGestureDecisions.stackedSeekSeconds(3, -1), -30);
    });
  });

  group('drag direction', () {
    test('small movement is none', () {
      expect(PlayerGestureDecisions.dragAction(2, 2, true),
          PlayerDragAction.none);
    });
    test('horizontal movement is seek', () {
      expect(PlayerGestureDecisions.dragAction(50, 5, true),
          PlayerDragAction.seek);
    });
    test('vertical on left is brightness', () {
      expect(PlayerGestureDecisions.dragAction(5, 50, true),
          PlayerDragAction.brightness);
    });
    test('vertical on right is volume', () {
      expect(PlayerGestureDecisions.dragAction(5, 50, false),
          PlayerDragAction.volume);
    });
  });

  group('seek preview target', () {
    test('computes target from drag', () {
      final t = PlayerGestureDecisions.seekPreviewTarget(
        base: const Duration(seconds: 30),
        dx: 150,
        width: 300,
        duration: const Duration(seconds: 120),
      );
      // dx/width*120 = 60s
      expect(t, const Duration(seconds: 90));
    });
    test('clamps to duration', () {
      final t = PlayerGestureDecisions.seekPreviewTarget(
        base: const Duration(seconds: 100),
        dx: 300,
        width: 300,
        duration: const Duration(seconds: 120),
      );
      expect(t, const Duration(seconds: 120));
    });
    test('clamps below zero', () {
      final t = PlayerGestureDecisions.seekPreviewTarget(
        base: const Duration(seconds: 5),
        dx: -300,
        width: 300,
        duration: const Duration(seconds: 120),
      );
      expect(t, Duration.zero);
    });
  });

  group('next episode', () {
    test('starts when autoplay and completed and next exists', () {
      expect(
        PlayerGestureDecisions.shouldStartNextEpisode(
          autoplayNext: true,
          isLive: false,
          currentIndex: 0,
          episodeCount: 3,
          completed: true,
        ),
        isTrue,
      );
    });
    test('does not start when live', () {
      expect(
        PlayerGestureDecisions.shouldStartNextEpisode(
          autoplayNext: true,
          isLive: true,
          currentIndex: 0,
          episodeCount: 3,
          completed: true,
        ),
        isFalse,
      );
    });
    test('does not start when autoplay off', () {
      expect(
        PlayerGestureDecisions.shouldStartNextEpisode(
          autoplayNext: false,
          isLive: false,
          currentIndex: 0,
          episodeCount: 3,
          completed: true,
        ),
        isFalse,
      );
    });
    test('does not start on last episode', () {
      expect(
        PlayerGestureDecisions.shouldStartNextEpisode(
          autoplayNext: true,
          isLive: false,
          currentIndex: 2,
          episodeCount: 3,
          completed: true,
        ),
        isFalse,
      );
    });
    test('does not start when not completed', () {
      expect(
        PlayerGestureDecisions.shouldStartNextEpisode(
          autoplayNext: true,
          isLive: false,
          currentIndex: 0,
          episodeCount: 3,
          completed: false,
        ),
        isFalse,
      );
    });
    test('nextEpisodeIndex returns next or null', () {
      expect(PlayerGestureDecisions.nextEpisodeIndex(0, 3), 1);
      expect(PlayerGestureDecisions.nextEpisodeIndex(2, 3), isNull);
    });
  });
}
