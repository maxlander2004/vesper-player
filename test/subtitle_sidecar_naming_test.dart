import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/download_service.dart';

void main() {
  test('one English subtitle gets a plain name with no number', () {
    expect(
      DownloadService.subtitleFileName('Dragon Ball - Episode 1', 'en', 1, 'srt'),
      'Dragon Ball - Episode 1.en.srt',
    );
  });

  test('two English subtitles get a readable qualifier, not a number', () {
    expect(
      DownloadService.subtitleFileName('Dragon Ball - Episode 1', 'en', 1, 'srt'),
      'Dragon Ball - Episode 1.en.srt',
    );
    expect(
      DownloadService.subtitleFileName('Dragon Ball - Episode 1', 'en', 2, 'srt'),
      'Dragon Ball - Episode 1.en (source 2).srt',
    );
  });

  test('missing language uses und', () {
    expect(
      DownloadService.subtitleFileName('Dragon Ball - Episode 1', '', 1, 'ass'),
      'Dragon Ball - Episode 1.und.ass',
    );
  });

  test('special characters in the title are preserved in the name', () {
    const stem = "Show: Season 1/Ep 2's Finale";
    expect(
      DownloadService.subtitleFileName(stem, 'EN', 1, 'vtt'),
      "$stem.en.vtt",
    );
  });
}