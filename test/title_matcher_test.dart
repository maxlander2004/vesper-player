import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/title_matcher.dart';
import 'package:vesper_player/core/models.dart';

void main() {
  group('title identity', () {
    test('animated 2026 film never resolves to a live-action or 2005 series', () {
      final film = const TitleIdentity(
        title: 'Avatar: Aang: The Last Airbender',
        year: 2026,
        type: 'movie',
        isAnimation: true,
      );
      final liveAction = const TitleIdentity(
        title: 'Avatar: The Last Airbender',
        year: 2024,
        type: 'series',
        isAnimation: false,
      );
      final oldSeries = const TitleIdentity(
        title: 'Avatar: The Last Airbender',
        year: 2005,
        type: 'series',
        isAnimation: true,
      );
      expect(sameTitle(film, liveAction), isFalse);
      expect(sameTitle(film, oldSeries), isFalse);
    });

    test('Up never resolves to Step Up', () {
      expect(titlesSame('Up', 'Step Up', yearA: 2009, yearB: 2009), isFalse);
    });

    test('same-name remakes are separated by year', () {
      expect(titlesSame('Dune', 'Dune', yearA: 1984, yearB: 2021), isFalse);
      expect(titlesSame('Dune', 'Dune', yearA: 2021, yearB: 2021), isTrue);
    });

    test('year suffix is stripped and checked', () {
      expect(titlesSame('Avatar (2009)', 'Avatar', yearA: 2009, yearB: 2009), isTrue);
      expect(titlesSame('Avatar (2009)', 'Avatar', yearA: 2009, yearB: 2010), isTrue);
      expect(titlesSame('Avatar (2009)', 'Avatar', yearA: 2009, yearB: 2024), isFalse);
    });

    test('Arabic and Japanese titles match only themselves', () {
      expect(titlesSame('ون بيس', 'ون بيس'), isTrue);
      expect(titlesSame('ون بيس', 'One Piece'), isFalse);
      expect(titlesSame('進撃の巨人', '進撃の巨人'), isTrue);
      expect(titlesSame('進撃の巨人', 'Attack on Titan'), isFalse);
    });

    test('containment is not a match', () {
      expect(titlesSame('Avatar', 'Avatar: The Last Airbender'), isFalse);
      expect(titlesSame('The Matrix', 'Matrix'), isFalse);
    });

    test('empty title never matches', () {
      expect(titlesSame('', ''), isFalse);
      expect(titlesSame('!!!', '???'), isFalse);
    });

    test('TMDB ID wins when both sides have one', () {
      final a = const TitleIdentity(title: 'One Piece', tmdbId: '1');
      final b = const TitleIdentity(title: 'One Piece', tmdbId: '2');
      expect(sameTitle(a, b), isFalse);
    });

    test('episode must match season and number', () {
      const e1 = Episode(id: 'x', title: 'Ep 3', season: 1, number: 3);
      const e3 = Episode(id: 'y', title: 'Ep 3', season: 2, number: 3);
      expect(sameEpisode(e1, 2, 3), isFalse);
      expect(sameEpisode(e3, 2, 3), isTrue);
      expect(sameEpisode(e3, 1, 3), isFalse);
      expect(sameEpisode(e3, 2, 4), isFalse);
    });
  });
}
