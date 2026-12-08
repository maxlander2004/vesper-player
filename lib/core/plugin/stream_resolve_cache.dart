import '../models.dart';

/// One resolved source list per (plugin, title, episode, quality).
///
/// Play, the source picker and download share this cache, so choosing a source
/// and then downloading it never asks the plugin for the same episode twice.
/// In-flight resolves are coalesced: a Play and a Download started together
/// share a single module call. A failed or empty answer is not cached.
class StreamResolveCache {
  StreamResolveCache({this.ttl = const Duration(minutes: 10)});

  final Duration ttl;

  final Map<String, _StreamCacheEntry> _entries =
      <String, _StreamCacheEntry>{};
  final Map<String, Future<List<StreamSource>>> _inflight =
      <String, Future<List<StreamSource>>>{};

  static String keyOf({
    required String pluginId,
    required String itemId,
    String? episodeId,
    String quality = 'auto',
    String audio = '',
  }) =>
      '$pluginId|$itemId|${episodeId ?? ''}|$quality|$audio';

  /// A still-fresh cached answer, or null.
  List<StreamSource>? cached(String key) {
    final entry = _entries[key];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.at) >= ttl) {
      _entries.remove(key);
      return null;
    }
    return entry.sources;
  }

  Future<List<StreamSource>> resolve({
    required String pluginId,
    required String itemId,
    String? episodeId,
    String quality = 'auto',
    String audio = '',
    bool refresh = false,
    required Future<List<StreamSource>> Function() load,
  }) {
    final key = keyOf(
      pluginId: pluginId,
      itemId: itemId,
      episodeId: episodeId,
      quality: quality,
      audio: audio,
    );
    if (refresh) {
      _entries.remove(key);
      _inflight.remove(key);
    } else {
      final hit = cached(key);
      if (hit != null) return Future<List<StreamSource>>.value(hit);
      final running = _inflight[key];
      if (running != null) return running;
    }
    final future = load();
    _inflight[key] = future;
    // Side branch only; errors still reach the caller through `future`.
    future.then(
      (sources) {
        if (sources.isNotEmpty) {
          _entries[key] = _StreamCacheEntry(
            List<StreamSource>.unmodifiable(sources),
            DateTime.now(),
          );
        }
      },
      onError: (Object _) {},
    ).whenComplete(() {
      if (identical(_inflight[key], future)) _inflight.remove(key);
    });
    return future;
  }

  /// Drops every entry for one item (e.g. after a download reports a dead link).
  void invalidateItem({required String pluginId, required String itemId}) {
    final prefix = '$pluginId|$itemId|';
    _entries.removeWhere((key, _) => key.startsWith(prefix));
    _inflight.removeWhere((key, _) => key.startsWith(prefix));
  }

  void clearForTest() {
    _entries.clear();
    _inflight.clear();
  }
}

class _StreamCacheEntry {
  const _StreamCacheEntry(this.sources, this.at);

  final List<StreamSource> sources;
  final DateTime at;
}
