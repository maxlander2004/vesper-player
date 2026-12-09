import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/size_memory.dart';

void main() {
  setUp(SizeMemory.clearForTest);

  test('keys by host+path+quality and ignores the signed query', () {
    SizeMemory.remember(
      'https://cdn.example/video.mp4?token=abc',
      '480',
      1234,
    );
    expect(
      SizeMemory.lookup('https://cdn.example/video.mp4?token=xyz', '480'),
      1234,
    );
    expect(
      SizeMemory.lookup('https://cdn.example/video.mp4?token=abc', '720'),
      isNull,
    );
  });

  test('keeps separate sizes for different episodes in one URL', () {
    SizeMemory.remember(
      'https://cdn.example/video.mp4?ep=1',
      '720',
      100,
    );
    SizeMemory.remember(
      'https://cdn.example/video.mp4?ep=2',
      '720',
      200,
    );
    expect(SizeMemory.lookup('https://cdn.example/video.mp4?ep=1', '720'), 100);
    expect(SizeMemory.lookup('https://cdn.example/video.mp4?ep=2', '720'), 200);
  });

  test('ignores old-format memory after the version bump', () {
    SizeMemory.clearForTest();
    SizeMemory.hydrate('{"https://cdn.example/a.m3u8|auto": 500}');
    expect(SizeMemory.lookup('https://cdn.example/a.m3u8', 'auto'), isNull);
  });

  test('is bounded to the most recent entries', () {
    for (var i = 0; i < SizeMemory.maxEntries + 20; i++) {
      SizeMemory.remember('https://cdn.example/$i.mp4', 'auto', i + 1);
    }
    expect(SizeMemory.lookup('https://cdn.example/0.mp4', 'auto'), isNull);
    expect(
      SizeMemory.lookup(
        'https://cdn.example/${SizeMemory.maxEntries + 19}.mp4',
        'auto',
      ),
      isNotNull,
    );
  });

  test('round-trips through encode/hydrate and ignores corruption', () {
    SizeMemory.remember('https://cdn.example/a.m3u8', 'auto', 500);
    final raw = SizeMemory.encode();
    SizeMemory.clearForTest();
    SizeMemory.hydrate(raw);
    expect(SizeMemory.lookup('https://cdn.example/a.m3u8', 'auto'), 500);

    SizeMemory.clearForTest();
    SizeMemory.hydrate('not json');
    SizeMemory.hydrate('{"a":"b"}');
    expect(SizeMemory.lookup('https://cdn.example/a.m3u8', 'auto'), isNull);
  });
}
