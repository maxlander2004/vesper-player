import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/subtitle_helpers.dart';
import 'package:vesper_player/core/models.dart';

void main() {
  const moduleSubtitles = <Object>[
    {
      'url': 'https://cdn.example/anime/naruto-01.en.vtt',
      'language': 'en',
      'label': 'English',
      'format': 'vtt',
    },
    'https://cdn.example/anime/naruto-01.ja.srt',
  ];

  test('module subtitle objects survive the StreamSource round trip', () {
    final source = StreamSource.fromJson(<String, dynamic>{
      'url': 'https://cdn.example/anime/naruto-01.m3u8',
      'type': 'hls',
      'subtitles': moduleSubtitles,
    });

    expect(source.subtitles, hasLength(2));
    expect(
      source.subtitles.first.url,
      'https://cdn.example/anime/naruto-01.en.vtt',
    );
    expect(source.subtitles.first.language, 'en');
    expect(source.subtitles.first.label, 'English');
    expect(
      source.subtitles.last.url,
      'https://cdn.example/anime/naruto-01.ja.srt',
    );

    final again = StreamSource.fromJson(
      jsonDecode(jsonEncode(source.toJson())) as Map<String, dynamic>,
    );
    expect(again.subtitles, hasLength(2));
    expect(
      again.subtitles.first.url,
      'https://cdn.example/anime/naruto-01.en.vtt',
    );
    expect(again.subtitles.first.label, 'English');
  });

  test('a subtitle object never becomes its string form', () {
    final refs = subtitleRefsFromRaw(moduleSubtitles);
    expect(refs.first.url, startsWith('https://'));
    expect(refs.first.url, isNot(contains('{')));
    expect(refs.first.url, isNot(contains('language')));
  });

  test('a plain string still means a URL', () {
    final refs = subtitleRefsFromRaw(<Object>[
      'https://cdn.example/a.en.srt',
      <String, dynamic>{'url': ''},
    ]);
    expect(refs, hasLength(1));
    expect(refs.single.url, 'https://cdn.example/a.en.srt');
  });

  test('normalize keeps language, label and format for objects', () {
    final json = normalizeSubtitlesJson(moduleSubtitles)!;
    final tracks = parseSubtitlesJson(json);
    expect(tracks, hasLength(2));
    expect(tracks.first['url'], 'https://cdn.example/anime/naruto-01.en.vtt');
    expect(tracks.first['language'], 'en');
    expect(tracks.first['label'], 'English');
    expect(tracks.first['format'], 'vtt');
    expect(tracks.last['language'], 'ja');
  });

  test('legacy bare-URL string values still load', () {
    final stored = jsonEncode(<Object>[
      'https://old.example/ep1.en.srt',
      <String, dynamic>{
        'url': 'https://old.example/ep1.es.srt',
        'language': 'es',
        'label': 'Spanish',
        'format': 'srt',
      },
    ]);
    final tracks = parseSubtitlesJson(stored);
    expect(tracks, hasLength(2));
    expect(tracks.first['url'], 'https://old.example/ep1.en.srt');

    final refs = parseSubtitleRefs(stored);
    expect(refs.first.url, 'https://old.example/ep1.en.srt');
    expect(refs.last.language, 'es');
    expect(refs.last.label, 'Spanish');
  });

  test('failure text is short and names the status', () {
    expect(shortSubtitleFailure('Link expired (404).'), '404');
    expect(shortSubtitleFailure('DownloadException: Server refused (403).'),
        '403');
    expect(
      shortSubtitleFailure('SocketException: timed out'),
      contains('timed out'),
    );
  });
}
