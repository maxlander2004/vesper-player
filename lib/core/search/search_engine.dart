import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../db/app_database.dart';
import '../models.dart';
import '../plugin/module_plugin.dart';
import '../plugin/plugin.dart';
import '../plugin/stremio_plugin.dart';

/// A plugin search is given this long before its section disappears. A module
/// that takes longer is dropped from the visible list, but the app keeps
/// listening for its answer up to [kSearchTotalCap].
const Duration kSearchTimeout = Duration(seconds: 20);

/// Total cap for one search. Even a module that never answers is forgotten
/// after this, so the progress line can stop.
const Duration kSearchTotalCap = Duration(seconds: 30);

/// Every selected module keeps a row, including loading, dropped, empty,
/// failed and timed-out ones, so a source can never be silent.
class SearchSectionState {
  const SearchSectionState({
    required this.id,
    required this.itemCount,
    this.loading = false,
    this.dropped = false,
  });

  final String id;
  final int itemCount;
  final bool loading;
  final bool dropped;
}

List<SearchSectionState> visibleSearchSections(
  Iterable<SearchSectionState> sections,
) =>
    sections.toList(growable: false);

/// Pure helper for the Search screen view state.
enum SearchViewPhase { idle, loading, results, noResults, filterEmpty }

SearchViewPhase searchViewPhase({
  required bool hasQuery,
  required bool searching,
  required bool hasItems,
  required bool filterEmpty,
}) {
  if (filterEmpty) return SearchViewPhase.filterEmpty;
  if (!hasQuery) return SearchViewPhase.idle;
  if (hasItems) return SearchViewPhase.results;
  if (searching) return SearchViewPhase.loading;
  return SearchViewPhase.noResults;
}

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

/// Runs tasks with a short drop deadline and a longer total cap. A task that
/// answers late still delivers its result.
Future<void> runParallelSearchTasksWithLateAnswers<T>(
  List<Future<T> Function()> tasks, {
  required Duration dropAfter,
  required Duration totalCap,
  required void Function(int index, T value) onResult,
  required void Function(int index, Object error) onError,
}) async {
  if (tasks.isEmpty) return;
  final completers = <Completer<void>>[];
  for (var i = 0; i < tasks.length; i++) {
    final completer = Completer<void>();
    completers.add(completer);
    bool dropped = false;
    late Timer dropTimer;
    dropTimer = Timer(dropAfter, () {
      dropped = true;
      onError(i, TimeoutException('Timed out'));
    });
    tasks[i]().then((value) {
      dropTimer.cancel();
      onResult(i, value);
    }, onError: (Object e) {
      dropTimer.cancel();
      if (!dropped) onError(i, e);
    }).whenComplete(() {
      if (!completer.isCompleted) completer.complete();
    });
    unawaited(completer.future.timeout(totalCap, onTimeout: () {
      if (!completer.isCompleted) completer.complete();
    }));
  }
  await Future.wait(completers.map((c) => c.future));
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

Future<void> _runWithConcurrency<T>(
  List<T> items,
  int limit,
  Future<void> Function(T item) run,
) async {
  if (items.isEmpty) return;
  final queue = List<T>.from(items);
  final workers = <Future<void>>[];
  for (var i = 0; i < limit && i < queue.length; i++) {
    workers.add(_worker(queue, run));
  }
  await Future.wait(workers);
}

Future<void> _worker<T>(
  List<T> queue,
  Future<void> Function(T item) run,
) async {
  while (queue.isNotEmpty) {
    final item = queue.removeAt(0);
    await run(item);
  }
}

class SearchEngine {
  SearchEngine({required this.state, this.totalCap = kSearchTotalCap});

  final AppState state;
  final Duration totalCap;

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
    Duration? totalCap,
    void Function(String pluginId)? onDrop,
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
    // Then by selected types. No fallback: if nothing can answer, the caller
    // shows a message instead of searching every module.
    final types = selectedTypes;
    if (types.isNotEmpty) {
      candidates = candidates
          .where((p) =>
              p.supportedTypes.isEmpty ||
              p.supportedTypes.any((t) => types.contains(t)))
          .toList(growable: false);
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

    final cap = totalCap ?? this.totalCap;

    // Run modules 2 at a time, like Vega. Results still stream in per plugin.
    await _runWithConcurrency(candidates, 2, (plugin) => _runPlugin(
      searchId: id,
      plugin: plugin,
      query: query,
      page: 1,
      totalCap: cap,
      onDrop: onDrop,
      onPage: onPage,
      onError: onError,
    ));
    return id;
  }

  Future<void> _runPlugin({
    required int searchId,
    required Plugin plugin,
    required String query,
    required int page,
    required Duration totalCap,
    void Function(String pluginId)? onDrop,
    required void Function(String, PluginSearchPage) onPage,
    required void Function(String, Object) onError,
  }) async {
    if (searchId != _activeSearchId) return;
    final token = SearchCancelToken();
    _pluginTokens[plugin.id] = token;
    final completer = Completer<void>();
    late Timer dropTimer;
    late Timer capTimer;
    bool finished = false;

    void finish() {
      if (!finished) {
        finished = true;
        if (!completer.isCompleted) completer.complete();
      }
    }

    token.onCancel(finish);

    dropTimer = Timer(kSearchTimeout, () {
      if (searchId != _activeSearchId || token.isCancelled || finished) return;
      onError(plugin.id, TimeoutException('Timed out'));
      // Keep the completer open so a late answer can still paint.
    });
    capTimer = Timer(totalCap, finish);

    plugin.search(query, page: page).then((items) {
      dropTimer.cancel();
      if (searchId != _activeSearchId || token.isCancelled || finished) {
        finish();
        return;
      }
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
      finish();
    }, onError: (Object e) {
      dropTimer.cancel();
      if (searchId != _activeSearchId || token.isCancelled || finished) {
        finish();
        return;
      }
      onError(plugin.id, e);
      finish();
    });

    await completer.future;
    dropTimer.cancel();
    capTimer.cancel();
    _pluginTokens.remove(plugin.id);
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
  final List<void Function()> _listeners = <void Function()>[];
  bool get isCancelled => _cancelled;
  void onCancel(void Function() cb) {
    if (_cancelled) {
      cb();
    } else {
      _listeners.add(cb);
    }
  }
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final cb in List<void Function()>.from(_listeners)) {
      cb();
    }
    _listeners.clear();
  }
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