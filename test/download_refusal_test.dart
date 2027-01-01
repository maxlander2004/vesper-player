import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/media_helpers.dart';

void main() {
  test('refuses movie source for series episode', () {
    final info = const DownloadMatchInfo(
      detailTitle: 'Continuum',
      detailType: 'series',
      sourceTitle: 'Continuum',
      sourceType: 'movie',
    );
    expect(
      downloadRefusalReason(info, seriesEpisode: true),
      'No working download from this source: wrong type (movie for an episode)',
    );
  });

  test('refuses mismatched title', () {
    final info = const DownloadMatchInfo(
      detailTitle: 'Continuum',
      detailType: 'series',
      sourceTitle: 'Avatar',
      sourceType: 'series',
    );
    expect(
      downloadRefusalReason(info, seriesEpisode: true),
      'No working download from this source: wrong title',
    );
  });

  test('refuses junk size for episode', () {
    final info = const DownloadMatchInfo(
      detailTitle: 'Continuum',
      detailType: 'series',
      sourceTitle: 'Continuum',
      sourceType: 'series',
    );
    expect(
      downloadRefusalReason(info, sizeBytes: 3 * 1024 * 1024, seriesEpisode: true),
      'No working download from this source: file too small',
    );
  });

  test('accepts valid source', () {
    final info = const DownloadMatchInfo(
      detailTitle: 'Continuum',
      detailType: 'series',
      sourceTitle: 'Continuum',
      sourceType: 'series',
    );
    expect(
      downloadRefusalReason(info, sizeBytes: 30 * 1024 * 1024, seriesEpisode: true),
      isNull,
    );
  });

  test('isJunkDownloadSize thresholds', () {
    expect(isJunkDownloadSize(20 * 1024 * 1024 - 1, isMovie: true), isTrue);
    expect(isJunkDownloadSize(30 * 1024 * 1024, isMovie: true), isFalse);
    expect(isJunkDownloadSize(15 * 1024 * 1024, isMovie: false), isTrue);
    expect(isJunkDownloadSize(20 * 1024 * 1024, isMovie: false), isFalse);
  });

  test('refuseDownloadSource alias', () {
    final info = const DownloadMatchInfo(
      detailTitle: 'A',
      detailType: 'series',
      sourceTitle: 'A',
      sourceType: 'movie',
    );
    expect(refuseDownloadSource(info, seriesEpisode: true), isNotNull);
  });
}
