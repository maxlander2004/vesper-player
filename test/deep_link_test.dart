import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/deep_link.dart';

void main() {
  group('DeepLink.parse', () {
    test('parses module-only link', () {
      final link = DeepLink.parse('vesper://module/abc');
      expect(link, isNotNull);
      expect(link!.moduleId, 'abc');
      expect(link.isItem, isFalse);
    });

    test('parses host-style module link', () {
      final link = DeepLink.parse('vesper://module/abc');
      expect(link, isNotNull);
      expect(link!.moduleId, 'abc');
    });

    test('parses item link with title', () {
      final link = DeepLink.parse('vesper://module/abc/item/xyz?title=Hello');
      expect(link, isNotNull);
      expect(link!.moduleId, 'abc');
      expect(link.itemId, 'xyz');
      expect(link.title, 'Hello');
      expect(link.isItem, isTrue);
    });

    test('rejects non-vesper scheme', () {
      expect(DeepLink.parse('https://example.com/module/abc'), isNull);
    });

    test('rejects empty module', () {
      expect(DeepLink.parse('vesper://module/'), isNull);
    });

    test('rejects empty item', () {
      expect(DeepLink.parse('vesper://module/abc/item/'), isNull);
    });

    test('toUrl round-trips item link', () {
      final link = DeepLink.parse('vesper://module/abc/item/xyz?title=Hello')!;
      expect(link.toUrl(), 'vesper://module/abc/item/xyz?title=Hello');
    });

    test('toItem builds MediaItem', () {
      final link = DeepLink.parse('vesper://module/abc/item/xyz?title=Hello')!;
      final item = link.toItem();
      expect(item.id, 'xyz');
      expect(item.title, 'Hello');
    });
  });
}