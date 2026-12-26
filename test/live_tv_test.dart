import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/core/db/app_database.dart';
import 'package:vesper_player/ui/live_tv_screen.dart';

import 'package:vesper_player/core/live_tv.dart';

void main() {
  test('channel mapping', () {
    final channels = [
      {'id': 'abc', 'name': 'News One', 'country': 'US', 'categories': ['news'], 'logo': 'l.png'},
    ];
    final streams = [
      {'channel': 'abc', 'url': 'http://x.m3u8'},
    ];
    final mapped = mapIptvChannels(channels, streams);
    expect(mapped.length, 1);
    expect(mapped.first.name, 'News One');
    expect(mapped.first.streamUrl, 'http://x.m3u8');
  });

  test('country and category filter', () {
    final channels = [
      const LiveChannel(id: '1', name: 'A', country: 'US', categories: ['News']),
      const LiveChannel(id: '2', name: 'B', country: 'FR', categories: ['Sports']),
    ];
    final filtered = filterLiveChannels(channels, country: 'US', category: 'News');
    expect(filtered.map((c) => c.id), ['1']);
  });

  test('search', () {
    final channels = [
      const LiveChannel(id: '1', name: 'Alpha News', country: 'US', categories: ['News']),
    ];
    final filtered = filterLiveChannels(channels, query: 'alpha');
    expect(filtered.length, 1);
  });

  test('cache round trip', () {
    final channels = [
      const LiveChannel(id: '1', name: 'A', country: 'US', categories: ['News']),
    ];
    final encoded = encodeLiveChannels(channels);
    final decoded = decodeLiveChannels(encoded);
    expect(decoded.length, 1);
    expect(decoded.first.name, 'A');
  });

  test('no duration means live', () {
    expect(isLiveDuration(null), isTrue);
    expect(isLiveDuration(0), isTrue);
    expect(isLiveDuration(1000), isFalse);
  });
  test('parses an m3u playlist', () {
    const text = '#EXTM3U\n'
        '#EXTINF:-1 tvg-id="abc" tvg-name="News One" tvg-logo="l.png" '
        'group-title="News" tvg-country="US",News One\n'
        'http://example.com/live.m3u8\n';
    final channels = parseM3uPlaylist(text);
    expect(channels.length, 1);
    expect(channels.first.name, 'News One');
    expect(channels.first.streamUrl, 'http://example.com/live.m3u8');
    expect(channels.first.country, 'US');
    expect(channels.first.categories, ['News']);
  });

  testWidgets('live tv shows empty state without sources', (tester) async {
    final state = AppState();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: const MaterialApp(home: Scaffold(body: LiveTvScreen())),
      ),
    );
    await tester.pump();
    expect(find.text('No live TV source yet'), findsOneWidget);
    expect(find.text('Add source'), findsOneWidget);
  });

  testWidgets('live tv is not empty when a live module is installed', (tester) async {
    final state = AppState();
    state.installed = <InstalledModule>[
      InstalledModule(
        moduleId: 'live_mod',
        name: 'Live Module',
        installPath: '',
        installedAt: DateTime.now(),
        contentType: 'live',
      ),
    ];
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: const MaterialApp(home: Scaffold(body: LiveTvScreen())),
      ),
    );
    await tester.pump();
    expect(find.text('No live TV source yet'), findsNothing);
  });


  test('github repo link resolves to raw playlist', () {
    expect(
      resolvePlaylistUrl('https://github.com/Free-TV/IPTV'),
      'https://raw.githubusercontent.com/Free-TV/IPTV/HEAD/playlist.m3u8',
    );
    expect(
      resolvePlaylistUrl('https://github.com/Free-TV/IPTV.git'),
      'https://raw.githubusercontent.com/Free-TV/IPTV/HEAD/playlist.m3u8',
    );
  });

  test('raw github playlist url is accepted unchanged', () {
    const url =
        'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8';
    expect(resolvePlaylistUrl(url), url);
  });

  test('html body is not a playlist', () {
    const body = '<!DOCTYPE html><html><meta name="x"></html>';
    expect(isM3uPlaylist(body), isFalse);
    expect(parseM3uPlaylist(body), isEmpty);
  });

  test('non-http channel entries are dropped', () {
    const text = '#EXTM3U\n'
        '#EXTINF:-1 group-title="News",Fake\n'
        '<meta name="x">\n'
        '#EXTINF:-1 group-title="News",Real\n'
        'http://example.com/live.m3u8\n';
    final channels = parseM3uPlaylist(text);
    expect(channels.length, 1);
    expect(channels.first.name, 'Real');
  });

  test('group-title grouping is preserved', () {
    const text = '#EXTM3U\n'
        '#EXTINF:-1 group-title="Albania",One\n'
        'http://a.m3u8\n'
        '#EXTINF:-1 group-title="Albania",Two\n'
        'http://b.m3u8\n';
    final channels = parseM3uPlaylist(text);
    expect(channels.length, 2);
    expect(channels.every((c) => c.categories.contains('Albania')), isTrue);
  });


  test('classifies live categories by keyword', () {
    expect(classifyLiveCategories('CNN International', '', 'CNN'), contains('News'));
    expect(classifyLiveCategories('Sky Sport 24', 'Italy', ''), contains('Sports'));
    expect(classifyLiveCategories('HBO Movies', '', ''), contains('Movies'));
    expect(classifyLiveCategories('MTV Hits', '', ''), contains('Music'));
    expect(classifyLiveCategories('Disney Junior', '', ''), contains('Kids'));
    expect(classifyLiveCategories('Discovery Science', '', ''), contains('Documentary'));
    expect(classifyLiveCategories('EWTN', '', ''), contains('Religious'));
    expect(classifyLiveCategories('Comedy Central', '', ''), contains('Entertainment'));
  });

  test('classifier is not fooled by short or partial words', () {
    expect(classifyLiveCategories('Extreme Sports', '', ''), contains('Sports'));
    expect(classifyLiveCategories('Xevious', '', ''), isNot(contains('Entertainment')));
  });

  test('filterLiveChannels returns channels for each category chip', () {
    final channels = <LiveChannel>[
      const LiveChannel(id: '1', name: 'CNN', country: 'US', categories: <String>['News']),
      const LiveChannel(id: '2', name: 'ESPN', country: 'US', categories: <String>['Sports']),
      const LiveChannel(id: '3', name: 'HBO', country: 'US', categories: <String>['Movies']),
      const LiveChannel(id: '4', name: 'MTV', country: 'US', categories: <String>['Music']),
      const LiveChannel(id: '5', name: 'Nick', country: 'US', categories: <String>['Kids']),
      const LiveChannel(id: '6', name: 'Discovery', country: 'US', categories: <String>['Documentary']),
      const LiveChannel(id: '7', name: 'EWTN', country: 'US', categories: <String>['Religious']),
      const LiveChannel(id: '8', name: 'Comedy Central', country: 'US', categories: <String>['Entertainment']),
    ];
    for (final category in liveCategories) {
      expect(filterLiveChannels(channels, category: category), isNotEmpty);
    }
  });

  test('All returns every channel and country filter still works', () {
    final channels = <LiveChannel>[
      const LiveChannel(id: '1', name: 'CNN', country: 'US', categories: <String>['News']),
      const LiveChannel(id: '2', name: 'BBC', country: 'UK', categories: <String>['News']),
    ];
    expect(filterLiveChannels(channels).length, 2);
    expect(filterLiveChannels(channels, country: 'UK').map((c) => c.id), ['2']);
  });

  test('country-grouped channel gets Sports category', () {
    const text = '#EXTM3U\n'
        '#EXTINF:-1 tvg-name="Sky Sport 24" group-title="Italy",Sky Sport 24\n'
        'http://example.com/live.m3u8\n';
    final channels = parseM3uPlaylist(text);
    expect(channels.length, 1);
    expect(channels.first.categories, contains('Sports'));
  });

  test('parses EXTVLCOPT headers', () {
    const text = '#EXTM3U\n'
        '#EXTINF:-1 http-user-agent="UA" http-referrer="REF" tvg-name="Ch",Ch\n'
        '#EXTVLCOPT:http-user-agent=VLCUA\n'
        '#EXTVLCOPT:http-referrer=https://ref.example\n'
        'http://example.com/live.m3u8\n';
    final channels = parseM3uPlaylist(text);
    expect(channels.length, 1);
    expect(channels.first.headers['User-Agent'], 'VLCUA');
    expect(channels.first.headers['Referer'], 'https://ref.example');
  });

  test('live first-frame timeout decision', () {
    // A slow start on mobile data must not mark the channel dead too early.
    expect(liveFirstFrameTimedOut(sawVideo: false, isLive: true, elapsedSeconds: 12), isFalse);
    expect(liveFirstFrameTimedOut(sawVideo: false, isLive: true, elapsedSeconds: 20), isFalse);
    expect(liveFirstFrameTimedOut(sawVideo: false, isLive: true, elapsedSeconds: 30), isTrue);
    expect(liveFirstFrameTimedOut(sawVideo: true, isLive: true, elapsedSeconds: 40), isFalse);
    expect(liveFirstFrameTimedOut(sawVideo: false, isLive: false, elapsedSeconds: 40), isFalse);
  });

  test('show more logic', () {
    expect(shouldShowMoreLiveChannels(300, 500), isTrue);
    expect(shouldShowMoreLiveChannels(500, 500), isFalse);
    expect(nextLiveVisibleChannelCount(300), 600);
  });
test('module channel section maps to Movies chip', () {
    final cats = classifyModuleLiveCategories(
      'Great Movie Channel',
      <String, dynamic>{'section': 'Movies'},
    );
    expect(cats, contains('Movies'));
  });

  test('module channel reads section from groupTitle', () {
    final cats = liveCategoriesForModuleChannel(
      'Some Channel',
      <String, dynamic>{'groupTitle': 'Sports'},
    );
    expect(cats, contains('Sports'));
  });

  test('module section extraction joins nested values', () {
    expect(
      moduleLiveSectionName(<String, dynamic>{
        'section': <String, dynamic>{'title': 'News'},
      }),
      contains('News'),
    );
  });
}
