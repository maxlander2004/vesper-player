import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/plugin/home_cache.dart';
import 'package:vesper_player/core/plugin/plugin.dart';

HomeSection section(int index, int items) => HomeSection(
      title: 'Row $index',
      items: [
        for (var i = 0; i < items; i++)
          ContentItem(
            id: 'item-$index-$i',
            title: 'Title $index $i',
            type: i.isEven ? 'movie' : 'series',
            poster: 'https://cdn.example/$index/$i.jpg',
            genres: const ['Drama'],
            rating: 7.5,
            year: 2026,
          ),
      ],
    );

void main() {
  setUp(HomeCache.clearForTest);

  test('bound keeps 8 rows of 20 items', () {
    final rows = [for (var i = 0; i < 12; i++) section(i, 30)];
    final bounded = HomeCache.bound(rows);
    expect(bounded.length, HomeCache.maxRows);
    expect(bounded.first.items.length, HomeCache.maxItems);
    expect(bounded.last.title, 'Row 7');
  });

  test('encode/decode round-trips every visible field', () {
    final rows = [section(0, 3)];
    final decoded = HomeCache.decode(jsonEncode(HomeCache.encode(rows)))!;
    expect(decoded.single.title, 'Row 0');
    final item = decoded.single.items[1];
    expect(item.id, 'item-0-1');
    expect(item.title, 'Title 0 1');
    expect(item.type, 'series');
    expect(item.poster, 'https://cdn.example/0/1.jpg');
    expect(item.genres, ['Drama']);
    expect(item.rating, 7.5);
    expect(item.year, 2026);
  });

  test('corrupt rows and payloads decode to null instead of throwing', () {
    expect(HomeCache.decode('not json'), isNull);
    expect(HomeCache.decode('{}'), isNull);
    expect(HomeCache.decode('[{"title":"x","items":"bad"}]'), isNull);
    expect(HomeCache.decode('[{"title":"","items":[]}]'), isNull);
    expect(
      HomeCache.decode('[{"title":"ok","items":[{"id":"a","title":"A"}]}]')!
          .single
          .items
          .single
          .id,
      'a',
    );
  });
}
