import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/playback/player_tracks.dart';

void main() {
  group('player track rows', () {
    test('empty list yields no rows', () {
      final lists = PlayerTrackBuilder.build(const []);
      expect(lists.subtitles, isEmpty);
      expect(lists.audio, isEmpty);
    });

    test('one audio only', () {
      final tracks = [
        const PlayerTrack(
          id: 'a1',
          kind: PlayerTrackKind.audio,
          language: 'en',
          title: 'English',
          channels: '2',
        ),
      ];
      final rows = PlayerTrackBuilder.audioRows(tracks, selectedId: 'a1');
      expect(rows, hasLength(1));
      expect(rows.first.id, 'a1');
      expect(rows.first.selected, isTrue);
      expect(rows.first.label, 'en - English (2)');
    });

    test('two languages', () {
      final tracks = [
        const PlayerTrack(
          id: 's1',
          kind: PlayerTrackKind.subtitle,
          language: 'en',
          title: 'English',
        ),
        const PlayerTrack(
          id: 's2',
          kind: PlayerTrackKind.subtitle,
          language: 'ja',
          title: 'Japanese',
        ),
      ];
      final rows = PlayerTrackBuilder.subtitleRows(tracks, selectedId: 's2');
      expect(rows, hasLength(2));
      expect(rows[0].selected, isFalse);
      expect(rows[1].selected, isTrue);
    });

    test('selected id missing marks nothing', () {
      final tracks = [
        const PlayerTrack(
          id: 'a1',
          kind: PlayerTrackKind.audio,
          language: 'en',
        ),
      ];
      final rows = PlayerTrackBuilder.audioRows(tracks, selectedId: 'missing');
      expect(rows, hasLength(1));
      expect(rows.first.selected, isFalse);
      expect(PlayerTrackBuilder.selectedTrackId(tracks, 'missing'), isNull);
    });
  });
}
