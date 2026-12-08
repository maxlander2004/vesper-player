import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/plugin/stream_resolve_cache.dart';

StreamSource source(String url) =>
    StreamSource(url: url, type: 'hls', quality: '480');

void main() {
  late StreamResolveCache cache;
  setUp(() => cache = StreamResolveCache());

  test('same key resolves once; different episode resolves separately',
      () async {
    var calls = 0;
    Future<List<StreamSource>> load() async {
      calls++;
      return [source('https://cdn/$calls.m3u8')];
    }

    final first = await cache.resolve(
      pluginId: 'p',
      itemId: 'title',
      episodeId: 'e1',
      load: load,
    );
    final second = await cache.resolve(
      pluginId: 'p',
      itemId: 'title',
      episodeId: 'e1',
      load: load,
    );
    expect(second.single.url, first.single.url);
    expect(calls, 1);

    await cache.resolve(
      pluginId: 'p',
      itemId: 'title',
      episodeId: 'e2',
      load: load,
    );
    expect(calls, 2);
  });

  test('concurrent callers share one in-flight request', () async {
    final gate = Completer<void>();
    var calls = 0;
    Future<List<StreamSource>> load() async {
      calls++;
      await gate.future;
      return [source('https://cdn/a.m3u8')];
    }

    final a = cache.resolve(pluginId: 'p', itemId: 't', load: load);
    final b = cache.resolve(pluginId: 'p', itemId: 't', load: load);
    gate.complete();
    final results = await Future.wait([a, b]);
    expect(calls, 1);
    expect(results[0].single.url, results[1].single.url);
  });

  test('an empty or failed answer is not cached', () async {
    var calls = 0;
    Future<List<StreamSource>> empty() async {
      calls++;
      return const <StreamSource>[];
    }

    await cache.resolve(pluginId: 'p', itemId: 't', load: empty);
    await cache.resolve(pluginId: 'p', itemId: 't', load: empty);
    expect(calls, 2);

    var failures = 0;
    Future<List<StreamSource>> boom() async {
      failures++;
      throw StateError('offline');
    }

    await expectLater(
      cache.resolve(pluginId: 'p', itemId: 'x', load: boom),
      throwsStateError,
    );
    await expectLater(
      cache.resolve(pluginId: 'p', itemId: 'x', load: boom),
      throwsStateError,
    );
    expect(failures, 2);
  });

  test('refresh bypasses a cached answer', () async {
    var calls = 0;
    Future<List<StreamSource>> load() async {
      calls++;
      return [source('https://cdn/$calls.m3u8')];
    }

    await cache.resolve(pluginId: 'p', itemId: 't', load: load);
    final refreshed = await cache.resolve(
      pluginId: 'p',
      itemId: 't',
      refresh: true,
      load: load,
    );
    expect(calls, 2);
    expect(refreshed.single.url, 'https://cdn/2.m3u8');
  });
}
