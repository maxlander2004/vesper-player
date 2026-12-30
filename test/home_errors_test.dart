import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/home_errors.dart';
import 'package:vesper_player/core/module/webview_runtime.dart';
import 'package:vesper_player/core/plugin/home_cache.dart';
import 'package:vesper_player/core/plugin/plugin.dart';

void main() {
  group('shortHomeReason', () {
    test('maps timeout and no answer to too slow', () {
      expect(shortHomeReason('request timed out'), 'The server is too slow');
      expect(shortHomeReason('TMDB answered HTTP 0'), 'The server is too slow');
      expect(
        shortHomeReason('The module did not answer within 75 seconds.'),
        'The server is too slow',
      );
    });

    test('maps 403 and blocked to provider busy', () {
      expect(shortHomeReason('blocked', status: 403), 'Provider is busy, try again.');
      expect(shortHomeReason('HTTP 403'), 'Provider is busy, try again.');
      expect(shortHomeReason('rate limited'), 'Provider is busy, try again.');
    });

    test('maps missing metadata to no Home data', () {
      expect(shortHomeReason('Metadata is unavailable.'),
          'This provider has no Home data');
      expect(shortHomeReason('no home sections'), 'This provider has no Home data');
    });

    test('maps a bad response to bad answer', () {
      expect(shortHomeReason('returned invalid JSON'),
          'Bad answer from provider');
      expect(shortHomeReason('response could not be read'),
          'Bad answer from provider');
    });
  });

  test('a failed section keeps its reason, url and status next to good rows', () {
    final sections = <HomeSection>[];
    parseModuleHomePayload(<String, dynamic>{
      'sections': <dynamic>[
        <String, dynamic>{
          'id': 'trending',
          'title': 'Trending',
          'url': 'https://api.example/trending',
          'status': 200,
          'items': <dynamic>[
            <String, dynamic>{'title': 'Good Movie', 'url': '/movie/1'},
          ],
        },
        <String, dynamic>{
          'id': 'movies',
          'title': 'Popular Movies',
          'url': 'https://api.example/movies',
          'status': 403,
          'error': 'TMDB answered HTTP 403',
          'items': <dynamic>[],
        },
      ],
    }, sections);

    expect(sections, hasLength(2));
    expect(sections[0].failed, isFalse);
    expect(sections[0].items.single.title, 'Good Movie');
    expect(sections[0].url, 'https://api.example/trending');
    expect(sections[0].status, 200);
    expect(sections[1].failed, isTrue);
    expect(sections[1].error, 'Provider is busy, try again.');
    expect(sections[1].url, 'https://api.example/movies');
    expect(sections[1].status, 403);
  });

  test('a home of only failed sections is not empty', () {
    final sections = <HomeSection>[];
    parseModuleHomePayload(<String, dynamic>{
      'sections': <dynamic>[
        <String, dynamic>{
          'title': 'Trending',
          'error': 'Metadata is unavailable.',
          'url': 'https://api.example/trending',
          'items': <dynamic>[],
        },
      ],
    }, sections);
    expect(sections, hasLength(1));
    expect(sections.single.failed, isTrue);
    expect(sections.single.error, 'This provider has no Home data');
  });

  test('HomeCache keeps a failed row so the reason survives a restart', () {
    final sections = <HomeSection>[
      const HomeSection(
        title: 'Popular Movies',
        items: <ContentItem>[],
        error: 'The server is too slow',
        url: 'https://api.example/movies',
        status: 0,
      ),
    ];
    final decoded = HomeCache.decode(
      jsonEncode(HomeCache.encode(HomeCache.bound(sections))),
    )!;
    expect(decoded.single.failed, isTrue);
    expect(decoded.single.error, 'The server is too slow');
    expect(decoded.single.url, 'https://api.example/movies');
  });
}
