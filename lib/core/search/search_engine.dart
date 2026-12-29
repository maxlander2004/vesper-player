import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../db/app_database.dart';
import '../models.dart';
import '../plugin/module_plugin.dart';
import '../plugin/plugin.dart';
import '../plugin/stremio_plugin.dart';

/// A plugin search is given this long. A module that takes longer is dropped
/// from this search instead of holding the rest back. A slow host must never
/// make the whole search wait for it.
const Duration kSearchTimeout = Duration(seconds: 8);

/// How many plugins are queried at the same time.
const int kSearchParallelism = 4;

/// Runs module search tasks in parallel and delivers each result the moment it
/// is ready. A task that takes longer than [timeout] is dropped from this
/// search so it cannot hold the other modules back.
Future<void> runParallelSearchTasks<T>(
  Iterable<Future<T> Function()> tasks, {
  required void Function(T value) onResult,
  required void Function(Object error) onError,
  Duration timeout = kSearchTimeout,
}) async {
  await Future.wait(tasks.map((task) async {
    try {
      onResult(await task().timeout(timeout));
    } on Object catch (e) {
      onError(e);
    }
  }));
}

/// One page of results from a single plugin.
class PluginSearchPage {
  const PluginSearchPage({
    required this.pluginId,
    required this.pluginName,
    required this.items,
    required this.page,
    required this.hasMore,
  });

  final String pluginId;
  final String pluginName;
  final List<MediaItem> items;
  final int page;
  final bool hasMore;
}

/// A single search result tagged with its source plugin.
class TaggedResult {
  const TaggedResult({required this.item, required this.pluginId, required this.pluginName});

  final MediaItem item;
  final String pluginId;
  final String pluginName;
}

class SearchEngine {
  SearchEngine({required this.state});

  final AppState state;

  int _searchCounter = 0;
  int? _activeSearchId;
  final Map<String, SearchCancelToken> _pluginTokens = <String, SearchCancelToken>{};

  /// Cancels any in-flight search.
  void cancel() {
    for (final t in _pluginTokens.values) {
      t.cancel();
    }
    _pluginTokens.clear();
    _activeSearchId = null;
  }

  /// Runs a new search. Returns the search id. Results are delivered via [onPage].
  /// [onPage] is called per plugin as soon as it returns.
  Future<int> search({
    int? searchId,
    required String query,
    required Set<String> selectedPlugins,
    required Set<String> selectedTypes,
    String? preferredPluginId,
    required void Function(String pluginId, PluginSearchPage page) onPage,
    required void Function(String pluginId, Object error) onError,
  }) async {
    cancel();
    final id = searchId ?? ++_searchCounter;
    if (searchId != null && searchId > _searchCounter) _searchCounter = searchId;
    _activeSearchId = id;

    if (query.trim().isEmpty) {
      return id;
    }

    // Resolve candidate plugins.
    final allPlugins = <Plugin>[
      ...state.enabledModules.map((m) => ModulePluginWrapper(m, state)),
      for (final source in state.stremioSources)
        if (source.enabled && source.hasUrl)
          StremioPlugin(addon: source, state: state),
    ];
    // Filter by selection.
    var candidates = allPlugins
        .where((p) => selectedPlugins.isEmpty || selectedPlugins.contains(p.id))
        .toList(growable: false);
    // Then by selected types.
    final beforeType = List<ModulePluginWrapper>.from(candidates);
    final typeFiltered = candidates
        .where((p) =>
            p.supportedTypes.isEmpty ||
            p.supportedTypes.any((t) => selectedTypes.contains(t)))
        .toList(growable: false);
    if (typeFiltered.isNotEmpty) {
      candidates = typeFiltered;
    } else if (beforeType.isNotEmpty) {
      candidates = beforeType; // fallback
    }

    // The source selected in the switcher answers first; the rest stream in
    // as they answer. Inside each group, sort A-Z.
    candidates.sort((a, b) {
      if (preferredPluginId != null) {
        final ap = a.id == preferredPluginId ? 0 : 1;
        final bp = b.id == preferredPluginId ? 0 : 1;
        if (ap != bp) return ap - bp;
      }
      return a.name.compareTo(b.name);
    });

    // Every candidate plugin is searched. They run a few at a time because
    // each keeps its own WebView alive; results still stream in per plugin.
    final queue = List<Plugin>.from(candidates);
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        final index = cursor++;
        if (index >= queue.length) return;
        if (searchId != _activeSearchId) return;
        final plugin = queue[index];
        await _runPlugin(
          searchId: id,
          plugin: plugin,
          query: query,
          page: 1,
          onPage: onPage,
          onError: onError,
        );
      }
    }

    final workers = <Future<void>>[];
    // Four at a time: the app keeps at most four WebView runtimes alive, so a
    // higher number would only queue on their creation anyway.
    final parallel = queue.length < kSearchParallelism
        ? queue.length
        : kSearchParallelism;
    for (var i = 0; i < parallel; i++) {
      workers.add(worker());
    }
    await Future.wait(workers, eagerError: false);
    return id;
  }

  Future<void> _runPlugin({
    required int searchId,
    required Plugin plugin,
    required String query,
    required int page,
    required void Function(String, PluginSearchPage) onPage,
    required void Function(String, Object) onError,
  }) async {
    if (searchId != _activeSearchId) return;
    final token = SearchCancelToken();
    _pluginTokens[plugin.id] = token;
    try {
      final items = await _searchWithRetry(plugin, query, page);
      if (searchId != _activeSearchId) return;
      if (token.isCancelled) return;
      onPage(
        plugin.id,
        PluginSearchPage(
          pluginId: plugin.id,
          pluginName: plugin.name,
          items: items,
          page: page,
          hasMore: items.length >= 10,
        ),
      );
    } on Object catch (e) {
      if (searchId != _activeSearchId) return;
      if (token.isCancelled) return;
      onError(plugin.id, e);
    } finally {
      _pluginTokens.remove(plugin.id);
    }
  }

  /// One automatic retry after a per-plugin timeout, so a single slow host
  /// cannot hold a plugin's block open for half a minute.
  Future<List<MediaItem>> _searchWithRetry(
    Plugin plugin,
    String query,
    int page,
  ) async {
    // A module that takes over 8 s is dropped from this search. Do not retry
    // it: the other modules already answered and the slow one only adds wait.
    return plugin.search(query, page: page).timeout(kSearchTimeout);
  }

  /// Loads the next page for a single plugin. Returns null if already loading (double-tap lock).
  final Set<String> _loadingMore = <String>{};

  Future<PluginSearchPage?> loadMore({
    required String query,
    required Plugin plugin,
    required int nextPage,
    required Set<String> seenUrls,
  }) async {
    final key = '${plugin.id}:$nextPage';
    if (_loadingMore.contains(key)) return null;
    _loadingMore.add(key);
    try {
      final items = await plugin.search(query, page: nextPage).timeout(const Duration(seconds: 15));
      final deduped = <MediaItem>[];
      for (final it in items) {
        final key = '${plugin.id}:${it.id}';
        if (seenUrls.contains(key)) continue;
        seenUrls.add(key);
        deduped.add(it);
      }
      return PluginSearchPage(
        pluginId: plugin.id,
        pluginName: plugin.name,
        items: deduped,
        page: nextPage,
        hasMore: items.length >= 10,
      );
    } on Object {
      return null;
    } finally {
      _loadingMore.remove(key);
    }
  }

}

/// Minimal cancel token.
class SearchCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// Wrapper to expose Plugin.search uniformly. ModulePlugin already implements Plugin.search;
/// this just adapts InstalledModule if needed.
class ModulePluginWrapper implements Plugin {
  ModulePluginWrapper(this.module, this.state);

  final InstalledModule module;
  final AppState state;

  late final _inner = ModulePlugin(module: module, state: state);

  @override
  String get id => _inner.id;
  @override
  String get name => _inner.name;
  @override
  IconData get icon => _inner.icon;
  @override
  Set<String> get supportedTypes => _inner.supportedTypes;
  @override
  String get lang => _inner.lang;
  @override
  bool get hasQuickSearch => _inner.hasQuickSearch;
  @override
  Future<List<HomeSection>> getHomeSections() => _inner.getHomeSections();
  @override
  Future<List<MediaItem>> search(String query, {int page = 1}) => _inner.search(query, page: page);
}
