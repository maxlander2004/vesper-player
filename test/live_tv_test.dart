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
}
