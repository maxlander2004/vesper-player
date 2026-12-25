import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/continue_watching_card_data.dart';
import 'package:vesper_player/core/continue_watching_rules.dart';

void main() {
  group('continue watching card data', () {
    test('episode label and time left', () {
      final data = continueWatchingCardData(
        title: 'Show',
        subtitle: 'Pilot',
        season: 2,
        episodeNumber: 5,
        positionMs: 600000,
        durationMs: 1800000,
        thumbUrl: 'http://img/thumb.jpg',
      );
      expect(data.episodeLabel, 'S2 E05 · Pilot');
      expect(data.percent, closeTo(0.333, 0.01));
      expect(data.timeLeft, '20 min left');
      expect(data.imageUrl, 'http://img/thumb.jpg');
    });

    test('image priority', () {
      expect(progressImageUrl('thumb', 'poster'), 'thumb');
      expect(progressImageUrl(null, 'poster'), 'poster');
      expect(progressImageUrl('', ''), isNull);
    });
  });

  group('continue watching rules', () {
    test('95 percent removal', () {
      expect(
        shouldRemoveFromContinueWatching(positionMs: 960000, durationMs: 1000000, completed: false),
        isTrue,
      );
      expect(
        isContinueWatchingEligible(positionMs: 100000, durationMs: 1000000, hidden: false, completed: false),
        isTrue,
      );
    });

    test('ordering', () {
      final now = DateTime.now();
      final items = [
        (title: 'a', updated: now.subtract(const Duration(minutes: 5))),
        (title: 'b', updated: now),
      ];
      final sorted = sortByMostRecent(items, (e) => e.updated);
      expect(sorted.map((e) => e.title).toList(), ['b', 'a']);
    });

    test('empty state', () {
      expect(isContinueWatchingEligible(positionMs: 0, durationMs: 1000, hidden: false, completed: false), isFalse);
    });
  });
}
