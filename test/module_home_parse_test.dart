import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/module/webview_runtime.dart';
import 'package:vesper_player/core/plugin/plugin.dart';

void main() {
  test('collect maps section titles onto items', () {
    final items = <MediaItem>[];
    ModuleWebViewRuntime().collect(
      [
        {
          'title': 'Movies',
          'items': [
            {'title': 'A', 'url': '/a'},
          ],
        },
      ],
      items,
    );
    expect(items.length, 1);
    expect(items.first.title, 'A');
    expect(items.first.payload['section'], 'Movies');
    expect(items.first.payload['sectionTitle'], 'Movies');
  });

  test('collect does not drop an item that carries an empty data list', () {
    final items = <MediaItem>[];
    ModuleWebViewRuntime().collect(
      [
        {'title': 'Movie X', 'url': '/x', 'data': <dynamic>[]},
      ],
      items,
    );
    expect(items.length, 1);
    expect(items.first.title, 'Movie X');
  });

  test('collect does not misread an item as a section container', () {
    final items = <MediaItem>[];
    ModuleWebViewRuntime().collect(
      [
        {
          'title': 'Movie Y',
          'url': '/y',
          'items': [
            {'title': 'nested', 'url': '/n'},
          ],
        },
      ],
      items,
    );
    // The item itself must survive; nested list must not replace it.
    expect(items.any((m) => m.title == 'Movie Y'), isTrue);
  });

  test('collect handles a flat search payload', () {
    final items = <MediaItem>[];
    ModuleWebViewRuntime().collect(
      {
        'results': [
          {'title': 'Result 1', 'url': '/r1'},
        ],
      },
      items,
    );
    expect(items.length, 1);
    expect(items.first.title, 'Result 1');
  });

  test('looksEmptyFeed recognises genuinely empty feeds', () {
    final rt = ModuleWebViewRuntime();
    expect(rt.looksEmptyFeed(null), isTrue);
    expect(rt.looksEmptyFeed(<dynamic>[]), isTrue);
    expect(rt.looksEmptyFeed(<String, dynamic>{}), isTrue);
    expect(
      rt.looksEmptyFeed(<String, dynamic>{'items': <dynamic>[]}),
      isTrue,
    );
  });

  test('looksEmptyFeed rejects a non-empty payload with no items', () {
    final rt = ModuleWebViewRuntime();
    expect(
      rt.looksEmptyFeed(<String, dynamic>{
        'items': <dynamic>[
          {'title': 'A', 'url': '/a'},
        ],
      }),
      isFalse,
    );
    expect(
      rt.looksEmptyFeed(<String, dynamic>{'title': 'Home', 'url': '/h'}),
      isFalse,
    );
  });

  test('parseHomePayload leaves an empty feed empty', () {
    final sections = <HomeSection>[];
    ModuleWebViewRuntime().parseHomePayload(<dynamic>[], sections);
    expect(sections, isEmpty);
  });

  test('parseHomePayload parses a real sectioned feed', () {
    final sections = <HomeSection>[];
    ModuleWebViewRuntime().parseHomePayload(
      [
        {
          'title': 'Popular',
          'items': [
            {'title': 'A', 'url': '/a'},
          ],
        },
      ],
      sections,
    );
    expect(sections.length, 1);
    expect(sections.first.title, 'Popular');
    expect(sections.first.items.length, 1);
  });

  test('module live payload groups items by their category into named rows', () {
    final sections = <HomeSection>[];
    parseModuleLivePayload(
      <String, dynamic>{
        'Home': <dynamic>[
          <String, dynamic>{'title': 'BBC News UK HD', 'url': '/bbc', 'category': 'News'},
          <String, dynamic>{'title': 'Channel 4', 'url': '/c4', 'category': 'News'},
          <String, dynamic>{'title': 'Top Gear', 'url': '/tg', 'category': 'Movies'},
        ],
      },
      sections,
    );
    expect(sections.length, 2);
    expect(sections.map((s) => s.title).toList(), containsAll(<String>['News', 'Movies']));
    expect(
      sections.firstWhere((s) => s.title == 'News').items.length,
      2,
    );
  });

  test('module live payload keeps an item with no category in a Home row', () {
    final sections = <HomeSection>[];
    parseModuleLivePayload(
      <String, dynamic>{
        'items': <dynamic>[
          <String, dynamic>{'title': 'Mystery Channel', 'url': '/m'},
        ],
      },
      sections,
    );
    expect(sections, hasLength(1));
    expect(sections.first.title, 'Home');
    expect(sections.first.items, hasLength(1));
    expect(sections.first.items.first.title, 'Mystery Channel');
  });

  test('module live payload preserves explicit live sections', () {
    final sections = <HomeSection>[];
    parseModuleLivePayload(
      <String, dynamic>{
        'sections': <dynamic>[
          <String, dynamic>{
            'title': 'News',
            'items': <dynamic>[
              <String, dynamic>{'title': 'BBC News UK HD', 'url': '/bbc'},
            ],
          },
          <String, dynamic>{
            'title': 'Sports',
            'items': <dynamic>[
              <String, dynamic>{'title': 'Match', 'url': '/m'},
            ],
          },
        ],
      },
      sections,
    );
    expect(sections.map((s) => s.title).toList(), <String>['News', 'Sports']);
  });

  test('a Home row contains only titles the module returned', () {
    final payload = <String, dynamic>{
      'sections': <dynamic>[
        <String, dynamic>{
          'title': 'Trending',
          'items': <dynamic>[
            <String, dynamic>{'title': 'Alpha', 'url': '/a'},
            <String, dynamic>{'title': 'Beta', 'url': '/b'},
          ],
        },
      ],
    };
    final returned = <String>{'Alpha', 'Beta'};
    final sections = <HomeSection>[];
    ModuleWebViewRuntime().parseHomePayload(payload, sections);
    for (final section in sections) {
      for (final item in section.items) {
        expect(returned.contains(item.title), isTrue,
            reason: 'row leaked a title the module did not return: ${item.title}');
      }
    }
    // The forced TMDB genre rows must not be invented by the client.
    expect(
      sections.any((s) => const <String>{
            'Top 10 Movies Today',
            'Best 2026 Movies',
            'Horror',
            'Sci-Fi',
            'Adventure',
            'Action',
          }.contains(s.title)),
      isFalse,
    );
  });

  test('a module without home rows shows no rows', () {
    final sections = <HomeSection>[];
    ModuleWebViewRuntime().parseHomePayload(<dynamic>[], sections);
    expect(sections, isEmpty);

    final sections2 = <HomeSection>[];
    ModuleWebViewRuntime().parseHomePayload(null, sections2);
    expect(sections2, isEmpty);
  });

  test('contentFromMedia still works', () {
    const item = MediaItem(
      id: 'x',
      title: 'X',
      payload: <String, dynamic>{'type': 'movie'},
    );
    final c = contentFromMedia(item);
    expect(c.title, 'X');
  });
}
