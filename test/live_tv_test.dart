import 'package:flutter_test/flutter_test.dart';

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
}
