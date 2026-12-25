import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/subtitles/online_subtitles.dart';

void main() {
  group('MySubs request building', () {
    test('title search URI', () {
      final uri = OnlineSubtitleService.buildMySubsTitleSearchUri('Breaking Bad');
      expect(uri.host, 'mysubs.org');
      expect(uri.path, '/api/v1/search');
      expect(uri.queryParameters['q'], 'Breaking Bad');
    });

    test('subtitles URI includes language, season and episode', () {
      final uri = OnlineSubtitleService.buildMySubsSubtitlesUri(
        slug: 'breaking-bad-2008',
        language: 'en',
        season: 2,
        episode: 5,
      );
      expect(uri.path, '/api/v1/titles/breaking-bad-2008/subtitles');
      expect(uri.queryParameters['lang'], 'en');
      expect(uri.queryParameters['season'], '2');
      expect(uri.queryParameters['episode'], '5');
    });
  });

  group('MySubs parsing', () {
    test('parses subtitle list', () {
      const body = '''
      {
        "data": [
          {
            "id": 48213,
            "language": {"code": "en", "name": "English"},
            "title": {"slug": "breaking-bad-2008"},
            "file": {"name": "x.srt", "format": "srt"},
            "votes": {"up": 12, "down": 1},
            "download_count": 4120,
            "uploader": "someone",
            "urls": {"srt": "https://mysubs.org/s/48213.srt"}
          }
        ]
      }
      ''';
      final results = OnlineSubtitleService.parseMySubsSubtitles(body);
      expect(results, hasLength(1));
      expect(results.first.source, 'MySubs');
      expect(results.first.language, 'en');
      expect(results.first.format, 'srt');
      expect(results.first.downloads, 4120);
      expect(results.first.downloadUrl, 'https://mysubs.org/s/48213.srt');
    });

    test('picks matching title by year', () {
      final titles = OnlineSubtitleService.parseMySubsTitleSearch('''
      {"data": [
        {"slug": "breaking-bad-2008", "name": "Breaking Bad", "year": 2008},
        {"slug": "breaking-bad-2020", "name": "Breaking Bad", "year": 2020}
      ]}
      ''');
      final picked = OnlineSubtitleService.pickMySubsTitle(titles, 'Breaking Bad', 2020);
      expect(picked?['slug'], 'breaking-bad-2020');
    });
  });

  group('LibreSubs request building and parsing', () {
    test('builds search URI', () {
      final uri = OnlineSubtitleService.buildLibreSubsSearchUri(
        id: 'tt0903747',
        language: 'en',
        season: 1,
        episode: 1,
      );
      expect(uri.host, 'subs.afterstream.org');
      expect(uri.queryParameters['id'], 'tt0903747');
      expect(uri.queryParameters['language'], 'en');
      expect(uri.queryParameters['season'], '1');
      expect(uri.queryParameters['episode'], '1');
    });

    test('parses results', () {
      const body = '''
      [
        {"id": "1", "url": "https://subs.afterstream.org/c/1?format=srt",
         "format": "srt", "language": "en", "media": "Breaking Bad Pilot", "source": "opensubtitles"}
      ]
      ''';
      final results = OnlineSubtitleService.parseLibreSubs(body);
      expect(results, hasLength(1));
      expect(results.first.source, 'LibreSubs');
      expect(results.first.format, 'srt');
      expect(results.first.downloadUrl, 'https://subs.afterstream.org/c/1?format=srt');
    });
  });

  group('language default', () {
    test('uses phone then app then English', () {
      expect(
        OnlineSubtitleService.defaultLanguageCode(
          phoneLanguage: 'fr-FR',
          appLanguage: 'en',
        ),
        'fr',
      );
      expect(
        OnlineSubtitleService.defaultLanguageCode(appLanguage: 'de'),
        'de',
      );
      expect(OnlineSubtitleService.defaultLanguageCode(), 'en');
    });
  });

  group('subtitle cleanup', () {
    test('removes empty and unsupported files', () async {
      final dir = await Directory.systemTemp.createTemp('subs');
      await File('${dir.path}/good.srt').writeAsString('1\\n00:00:00,000 --> 00:00:01,000\\nhi');
      await File('${dir.path}/empty.srt').writeAsString('');
      await File('${dir.path}/bad.txt').writeAsString('nope');
      OnlineSubtitleService.cleanupSubtitleDirectory(dir);
      final names = dir.listSync().map((e) => e.path.split('/').last).toSet();
      expect(names, contains('good.srt'));
      expect(names, isNot(contains('empty.srt')));
      expect(names, isNot(contains('bad.txt')));
      await dir.delete(recursive: true);
    });
  });
}
