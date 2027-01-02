import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/media_helpers.dart';
import '../core/module_icon.dart';
import '../core/db/app_database.dart';
import '../core/models.dart';
import '../core/plugin/plugin.dart';
import '../core/plugin/plugin_manager.dart';
import '../core/plugin/stremio_addon.dart';
import '../core/plugin/stremio_client.dart';
import '../core/plugin/stremio_plugin.dart';
import '../core/module/network_health.dart';
import '../core/search/search_engine.dart';
import '../core/search/search_results.dart';
import '../core/search/search_text.dart';
import '../core/search/suggestions.dart';
import '../core/search/tmdb_suggestions.dart';
import 'detail_screen.dart';
import 'search_screen_legacy.dart';
import 'cloudflare_check_sheet.dart';
import 'widgets.dart';

/// Reads the state from anywhere above the tree without a Provider argument
/// for the plugin picker sheet. Kept local to this file.
const List<({String key, String label})> _typeChips = [
  (key: 'all', label: 'All'),
  (key: 'movie', label: 'Movies'),
  (key: 'series', label: 'TV Series'),
  (key: 'anime', label: 'Anime'),
];

const Map<String, Set<String>> _typesForChip = {
  'all': <String>{},
  'movie': <String>{'movie'},
  'series': <String>{'series'},
  'anime': <String>{'anime'},
};

class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    this.initialQuery,
    this.initialSelectedPlugins,
    this.embedded = false,
    this.isActive = true,
  });

  final String? initialQuery;
  final Set<String>? initialSelectedPlugins;

  /// True when this screen is a tab inside [Shell], which owns the app bar.
  final bool embedded;

  /// Whether the tab is the visible one, so the field can autofocus on entry.
  final bool isActive;

  @override
  State<SearchScreen> createState() => SearchScreenState();
}

class SearchScreenState extends State<SearchScreen> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();

  late SearchEngine _engine;
  TmdbSuggestionService? _tmdb;
  Set<String> _pendingPlugins = <String>{};
  String? _filterMessage;

  // Text + suggestions
  String _type = 'all';
  Set<String> _selectedPlugins = <String>{};
  List<SearchSuggestion> _suggestions = const [];
  List<TmdbSuggestion> _tmdbItems = const [];
  Timer? _suggestTimer;
  Timer? _searchDebounce;
  int _suggestRequest = 0;

  // History + trending
  List<SearchHistoryEntry> _history = const [];
  List<TmdbSuggestion> _trending = const [];
  bool _historyLoaded = false;

  // Results
  String? _resultsQuery;
  final Map<String, _PluginBlock> _blocks = <String, _PluginBlock>{};
  int _searchRequest = 0;
  int _firstResultMs = -1;
  Stopwatch? _searchStopwatch;
  bool _searching = false;
  bool _showEmptyResults = false;
  bool _sourcesLoading = false;
  bool _offline = false;
  final List<SeenTitle> _seenResults = <SeenTitle>[];

  bool _booted = false;

  @override
  void initState() {
    super.initState();
    _engine = SearchEngine(state: context.read<AppState>());
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive && mounted) {
      _focus.requestFocus();
    }
  }

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _searchDebounce?.cancel();
    _engine.cancel();
    _tmdb?.cancel();
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // Everything the shell needs to clear the field on back.

  bool get hasText => _controller.text.isNotEmpty;

  void clearText() {
    _controller.clear();
    _onChanged('');
    _focus.unfocus();
  }

  Future<void> _bootstrap() async {
    if (_booted || !mounted) return;
    _booted = true;
    final state = context.read<AppState>();
    await state.ensureSourcesLoaded();
    if (!mounted) return;
    _selectedPlugins = widget.initialSelectedPlugins != null
        ? Set<String>.from(widget.initialSelectedPlugins!)
        : _allPluginIds(state);
    if (state.tmdbApiKey.isNotEmpty) {
      _tmdb = TmdbSuggestionService(apiKey: state.tmdbApiKey);
      unawaited(_loadTrending());
    }
    await _loadHistory();
    if (!mounted) return;
    final initial = widget.initialQuery?.trim() ?? '';
    if (initial.isNotEmpty) {
      _controller.text = initial;
      await _runSearch(initial);
    } else if (widget.isActive) {
      _focus.requestFocus();
    }
    if (mounted) setState(() {});
  }

  Set<String> _allPluginIds(AppState state) {
    final modules = <InstalledModule>[
      ...state.enabledModules,
      for (final source in state.stremioSources)
        if (source.enabled && source.hasUrl) state.stremioModuleForAddon(source),
    ];
    // Drop rows that are the same plugin under two sources (e.g. the
    // installed Yastream module and the builtin Stremio Yastream add-on).
    final seen = <String>{};
    final ids = <String>{};
    for (final module in modules) {
      if (!seen.add(_pluginBaseName(module))) continue;
      ids.add(module.moduleId);
    }
    return ids;
  }

  String _pluginBaseName(InstalledModule module) {
    final base = module.name.toLowerCase().replaceAll(
      RegExp(r'\s*\([^)]*\)'),
      '',
    );
    return base.replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  Future<void> _loadHistory() async {
    final state = context.read<AppState>();
    final history = await state.searchHistoryEntries();
    if (!mounted) return;
    setState(() {
      _history = history;
      _historyLoaded = true;
    });
  }

  Future<void> _loadTrending() async {
    final tmdb = _tmdb;
    if (tmdb == null) return;
    try {
      final online = await _isOnline();
      if (!online) return;
      final items = await tmdb.trending();
      if (!mounted) return;
      setState(() => _trending = items.take(8).toList(growable: false));
    } on Object {
      // Trending is optional; the section simply stays hidden.
    }
  }

  Future<bool> _isOnline() async {
    try {
      final result = await Connectivity().checkConnectivity();
      return result.any((r) => r != ConnectivityResult.none);
    } on Object {
      return true;
    }
  }

  // ---------------------------------------------------------------------------
  // Typing
  // ---------------------------------------------------------------------------

  void _onChanged(String value) {
    final query = value.trim();
    _suggestTimer?.cancel();
    _searchDebounce?.cancel();
    _suggestRequest++;
    if (_resultsQuery != null || _searching) {
      _engine.cancel();
      _searching = false;
      _resultsQuery = null;
      _blocks.clear();
    }
    if (query.isEmpty) {
      setState(() {
        _suggestions = const [];
        _tmdbItems = const [];
      });
      return;
    }
    final request = _suggestRequest;
    // History and local titles are synchronous, so they show on the keystroke.
    setState(() {
      _suggestions = buildSuggestions(
        query: query,
        history: _history,
        local: _localTitles(),
        tmdb: _tmdbItems,
      );
    });
    if (query.length < 2) return;
    if (!context.read<AppState>().searchSuggestions) return;
    _suggestTimer = Timer(const Duration(milliseconds: 300), () async {
      final tmdb = _tmdb;
      if (tmdb == null) return;
      final items = await tmdb.searchMulti(query);
      if (!mounted || request != _suggestRequest) return;
      setState(() {
        _tmdbItems = items;
        _suggestions = buildSuggestions(
          query: query,
          history: _history,
          local: _localTitles(),
          tmdb: items,
        );
      });
    });
  }

  List<SeenTitle> _localTitles() {
    final state = context.read<AppState>();
    final seen = <String, SeenTitle>{};
    void put(String title, String? poster, String? year, String? pluginId) {
      final trimmed = title.trim();
      if (trimmed.isEmpty) return;
      final key = normalizeSearchText(trimmed);
      if (key.isEmpty) return;
      seen.putIfAbsent(
        key,
        () => SeenTitle(
          title: trimmed,
          poster: poster,
          year: year,
          pluginId: pluginId,
        ),
      );
    }

    for (final item in state.library) {
      put(item.title, item.poster, _yearFromPayload(item.payload), item.moduleId);
    }
    for (final entry in state.continueWatchingList) {
      put(entry.title, entry.poster, entry.subtitle, entry.moduleId);
    }
    for (final entry in state.downloadList) {
      put(
        entry.title,
        entry.poster ?? entry.thumbnail,
        null,
        entry.moduleId,
      );
    }
    for (final item in _seenResults) {
      put(item.title, item.poster, item.year, item.pluginId);
    }
    return seen.values.toList(growable: false);
  }

  String? _yearFromPayload(String payload) {
    if (payload.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) {
        for (final key in const ['year', 'releaseDate', 'release_date']) {
          final value = decoded[key]?.toString() ?? '';
          final match = RegExp(r'(19|20)\d{2}').firstMatch(value);
          if (match != null) return match.group(0);
        }
      }
    } on Object {
      // Payload is only a hint.
    }
    return null;
  }

  void _editSuggestion(String text) {
    _suggestTimer?.cancel();
    _controller.text = text;
    _controller.selection = TextSelection.collapsed(offset: text.length);
    _focus.requestFocus();
    _onChanged(text);
  }

  void _submitField() {
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    _searchDebounce?.cancel();
    _runSearch(query);
  }

  // ---------------------------------------------------------------------------
  // Results
  // ---------------------------------------------------------------------------

  Future<void> _runSearch(String rawQuery, {bool fromTyping = false}) async {
    final query = rawQuery.trim();
    final state = context.read<AppState>();
    if (!state.sourcesLoaded) {
      if (mounted) setState(() => _sourcesLoading = true);
      await state.ensureSourcesLoaded();
      if (!mounted) return;
      setState(() => _sourcesLoading = false);
    }
    final all = _allPluginIds(state);
    final valid = _selectedPlugins.where(all.contains).toSet();
    _selectedPlugins = valid.isEmpty ? all : valid;
    if (query.isEmpty || all.isEmpty) return;
    _suggestTimer?.cancel();
    _suggestRequest++;
    if (!fromTyping) {
      _focus.unfocus();
      _controller.text = query;
      _controller.selection = TextSelection.collapsed(offset: query.length);
    }

    final request = ++_searchRequest;
    _firstResultMs = -1;
    _searchStopwatch = Stopwatch()..start();
    _engine.cancel();
    final selected = _resolvePlugins(state);
    final filterEmpty = selected.isEmpty;
    if (filterEmpty) {
      final online = await _isOnline();
      if (!mounted || request != _searchRequest) return;
      setState(() {
        _resultsQuery = query;
        _suggestions = const [];
        _tmdbItems = const [];
        _searching = false;
        _offline = !online;
        _filterMessage = 'No installed module can answer this filter. Try All plugins or All.';
        _blocks.clear();
      });
      return;
    }
    final blocks = <String, _PluginBlock>{};
    for (final module in selected) {
      blocks[module.moduleId] = _PluginBlock(
        name: module.name,
        version: module.version,
      );
    }
    final online = await _isOnline();
    if (!mounted || request != _searchRequest) return;
    setState(() {
      _resultsQuery = query;
      _suggestions = const [];
      _tmdbItems = const [];
      _searching = true;
      _offline = !online;
      _filterMessage = null;
      _pendingPlugins = selected.map((m) => m.moduleId).toSet();
      _blocks
        ..clear()
        ..addAll(blocks);
    });

    await state.addSearchHistory(query);
    unawaited(_loadHistory());

    if (!online) {
      setState(() {
        _searching = false;
        for (final block in _blocks.values) {
          block
            ..loading = false
            ..error = 'Offline';
        }
      });
      return;
    }

    final types = _typesForChip[_type] ?? const <String>{};
    final moduleQuery = cleanModuleQuery(query);
    final id = await _engine.search(
      searchId: request,
      query: moduleQuery,
      selectedPlugins: _selectedPlugins,
      selectedTypes: types,
      preferredPluginId: context.read<PluginManager>().active?.id,
      onDrop: (pluginId) {
        if (!mounted || request != _searchRequest) return;
        setState(() {
          final block = _blocks[pluginId];
          if (block != null) {
            block.loading = true;
            block.error = null;
          }
        });
      },
      onPage: (pluginId, page) {
        if (!mounted || request != _searchRequest) return;
        unawaited(_applySearchPage(request, pluginId, page));
      },
      onError: (pluginId, error) {
        if (!mounted || request != _searchRequest) return;
        setState(() {
          _pendingPlugins.remove(pluginId);
          final block = _blocks[pluginId] ??= _PluginBlock(name: pluginId);
          block
            ..loading = false
            ..error = _shortError(error);
        });
      },
    );
    if (!mounted || id != _searchRequest) return;
    setState(() {
      _searching = false;
      _pendingPlugins.clear();
    });
  }

  List<InstalledModule> _resolvePlugins(AppState state) {
    final allModulesRaw = <InstalledModule>[
      ...state.enabledModules,
      for (final source in state.stremioSources)
        if (source.enabled && source.hasUrl)
          state.stremioModuleForAddon(source),
    ];
    final seenPluginNames = <String>{};
    final allModules = allModulesRaw
        .where((m) => seenPluginNames.add(_pluginBaseName(m)))
        .toList(growable: false);
    // Keep the order the user picked the plugins in, so result rows follow
    // the same order and a slow or failed plugin can never be hidden by a
    // name sort.
    final orderedIds = _selectedPlugins.isEmpty
        ? allModules.map((m) => m.moduleId).toList(growable: false)
        : _selectedPlugins.toList(growable: false);
    final byId = <String, InstalledModule>{
      for (final m in allModules) m.moduleId: m,
    };
    var modules = orderedIds
        .map((id) => byId[id])
        .whereType<InstalledModule>()
        .toList(growable: false);
    final types = _typesForChip[_type] ?? const <String>{};
    if (types.isNotEmpty) {
      final filtered = modules.where((m) {
        final ct = m.contentType.toLowerCase();
        final supported = ct == 'anime'
            ? <String>{'anime', 'series'}
            : (ct == 'image' ? <String>{'movie'} : <String>{'movie', 'series'});
        return supported.any(types.contains);
      }).toList(growable: false);
      modules = filtered;
    }
    final preferred = context.read<PluginManager>().active?.id;
    final sorted = List<InstalledModule>.from(modules)
      ..sort((a, b) {
        if (preferred != null) {
          final ap = a.moduleId == preferred ? 0 : 1;
          final bp = b.moduleId == preferred ? 0 : 1;
          if (ap != bp) return ap - bp;
        }
        return a.name.compareTo(b.name);
      });
    return sorted;
  }

  String _shortError(Object error) {
    final text = error.toString();
    if (text.contains('HTTP 0')) {
      final host = hostFromText(text);
      final reason = (host != null ? HostHealth.reasonFor(host) : null) ??
          'Cannot reach the server';
      if (host != null) HostHealth.record(host, reason);
      NetworkRequestLog.add('search', host ?? '', reason);
      return reason;
    }
    if (text.contains('TimeoutException') || text.contains('Timed out')) {
      return 'Timed out';
    }
    return shortSearchReason(error);
  }

  List<MediaItem> _filterAddonItems(List<MediaItem> items, String query) {
    final types = _typesForChip[_type] ?? const <String>{};
    final preferredType = types.length == 1 ? types.first : '';
    return filterAddonItems(
      items,
      query,
      preferredType: preferredType,
      year: int.tryParse(_resultsQuery == null
          ? ''
          : (RegExp(r'\b(?:19|20)\d{2}\b').firstMatch(_resultsQuery!)?.group(0) ?? '')),
    );
  }

  int _compareSearchItems(MediaItem a, MediaItem b, String query) {
    final types = _typesForChip[_type] ?? const <String>{};
    final preferredType = types.length == 1 ? types.first : '';
    return compareSearchItems(
      a,
      b,
      query,
      preferredType: preferredType,
    );
  }

  Future<void> _fillAddonCovers(
    int request,
    String pluginId,
    List<MediaItem> items,
  ) async {
    final state = context.read<AppState>();
    if (state.tmdbApiKey.trim().isEmpty) return;
    final tmdb = _tmdb ?? TmdbSuggestionService(apiKey: state.tmdbApiKey);
    _tmdb ??= tmdb;
    final suggestions = await tmdb.searchMulti(_resultsQuery ?? '');
    if (!mounted || request != _searchRequest) return;
    final posterByTitle = <String, String>{};
    for (final suggestion in suggestions) {
      final poster = suggestion.posterUrl;
      if (poster == null || poster.trim().isEmpty) continue;
      final key = normalizeSearchText(suggestion.text);
      if (key.isEmpty || posterByTitle.containsKey(key)) continue;
      posterByTitle[key] = poster;
    }
    var changed = false;
    final updated = items.map((item) {
      if ((item.poster ?? '').trim().isNotEmpty) return item;
      final key = normalizeSearchText(item.title);
      final poster = posterByTitle[key];
      if (poster == null) return item;
      changed = true;
      return withPoster(item, poster);
    }).toList(growable: false);
    if (!changed || !mounted || request != _searchRequest) return;
    setState(() {
      final block = _blocks[pluginId];
      if (block == null) return;
      block.items = updated;
    });
  }

  Future<void> _applySearchPage(
    int request,
    String pluginId,
    PluginSearchPage page,
  ) async {
    if (!mounted || request != _searchRequest) return;
    if (_firstResultMs < 0 && _searchStopwatch != null) {
      _firstResultMs = _searchStopwatch!.elapsedMilliseconds;
    }
    final state = context.read<AppState>();
    InstalledModule? module;
    for (final m in state.enabledModules) {
      if (m.moduleId == pluginId) {
        module = m;
        break;
      }
    }
    module ??= state.stremioModuleById(pluginId);
    // Search shows exactly what the module returned. Stream availability is
    // checked only when the user opens a title.
    var visible = List<MediaItem>.from(page.items);
    // Addon rows are filtered to the words the user typed, because add-ons
    // such as TorrentClaw often return unrelated titles for a query.
    if (module != null && StremioRef.isModuleId(pluginId)) {
      visible = _filterAddonItems(visible, _resultsQuery ?? '');
      unawaited(_fillAddonCovers(request, pluginId, visible));
    }
    visible.sort((a, b) => _compareSearchItems(a, b, _resultsQuery ?? ''));
    if (!mounted || request != _searchRequest) return;
    setState(() {
      _pendingPlugins.remove(pluginId);
      final block = _blocks[pluginId] ??= _PluginBlock(name: pluginId);
      block
        ..loading = false
        ..error = null
        ..items = visible
        ..nextPage = page.page + 1
        ..hasMore = page.hasMore;
    });
    for (final item in visible) {
      _seenResults.add(SeenTitle(
        title: item.title,
        poster: item.poster,
        year: item.subtitle,
        pluginId: pluginId,
      ));
    }
    if (_seenResults.length > 200) {
      _seenResults.removeRange(0, _seenResults.length - 200);
    }
  }

  String? _challengeUrl(AppState state, String pluginId) {
    final addonId = StremioRef.addonIdFromModuleId(pluginId);
    if (addonId == null) return null;
    final base = state.stremioSourceById(addonId)?.url;
    final host = base == null ? null : Uri.tryParse(base)?.host.toLowerCase();
    return host == null ? null : StremioAddonClient.challenged[host];
  }

  Future<void> _solveAndRetry(String pluginId, String url) async {
    final pass = await showCloudflareCheck(context, url);
    if (pass == null || !mounted) return;
    StremioAddonClient.challenged.remove(pass.host);
    await _retryPlugin(pluginId);
  }

  Future<void> _retryPlugin(String pluginId) async {
    final query = _resultsQuery;
    if (query == null) return;
    final state = context.read<AppState>();
    InstalledModule? module;
    for (final m in state.enabledModules) {
      if (m.moduleId == pluginId) {
        module = m;
        break;
      }
    }
    module ??= state.stremioModuleById(pluginId);
    if (module == null) return;
    setState(() {
      _blocks[pluginId] = _PluginBlock(name: module!.name);
    });
    final request = _searchRequest;
    try {
      final addonId = StremioRef.addonIdFromModuleId(pluginId);
      final addon =
          addonId == null ? null : state.stremioSourceById(addonId);
      final Plugin plugin = addon == null
          ? ModulePluginWrapper(module, state)
          : StremioPlugin(addon: addon, state: state);
      final raw = await plugin
          .search(cleanModuleQuery(query))
          .timeout(kSearchTimeout);
      if (!mounted || request != _searchRequest) return;
      var items = List<MediaItem>.from(raw);
      if (StremioRef.isModuleId(pluginId)) {
        items = _filterAddonItems(items, query);
      }
      items.sort((a, b) => _compareSearchItems(a, b, query));
      setState(() {
        _blocks[pluginId] = _PluginBlock(name: module!.name)
          ..loading = false
          ..items = items
          ..hasMore = items.length >= 10;
      });
    } on Object catch (error) {
      if (!mounted || request != _searchRequest) return;
      setState(() {
        _blocks[pluginId] = _PluginBlock(name: module!.name)
          ..loading = false
          ..error = _shortError(error);
      });
    }
  }

  Future<({List<MediaItem> items, bool hasMore})?> _loadMore(String pluginId) async {
    final query = _resultsQuery;
    final block = _blocks[pluginId];
    if (query == null || block == null || block.loadingMore) return null;
    final state = context.read<AppState>();
    InstalledModule? module;
    for (final m in state.enabledModules) {
      if (m.moduleId == pluginId) {
        module = m;
        break;
      }
    }
    module ??= state.stremioModuleById(pluginId);
    if (module == null) return null;
    setState(() => block.loadingMore = true);
    final page = await _engine.loadMore(
      query: query,
      plugin: ModulePluginWrapper(module, state),
      nextPage: block.nextPage,
      seenUrls: <String>{
        for (final item in block.items) '$pluginId:${item.id}',
      },
    );
    if (!mounted) return null;
    setState(() {
      block.loadingMore = false;
      if (page != null) {
        block.items = [...block.items, ...page.items];
        block.nextPage = page.page + 1;
        block.hasMore = page.hasMore;
      }
    });
    if (page == null) return null;
    return (items: List<MediaItem>.from(block.items), hasMore: block.hasMore);
  }

  Widget _buildGroupedRows(
    AppState state,
    Map<String, _PluginBlock> blocks,
    List<String> ids,
  ) {
    final empty = <Map<String, String>>[];
    final blocked = <({String id, String name, String url})>[];
    final slivers = <Widget>[];
    if (_offline) slivers.add(const SliverToBoxAdapter(child: _OfflineNote()));
    if (_searching) {
      slivers.add(const SliverToBoxAdapter(
        child: LinearProgressIndicator(minHeight: 2),
      ));
    }
    for (final id in ids) {
      final block = blocks[id];
      if (block == null) continue;
      final visibleItems = block.items
          .where((i) => (i.poster ?? '').trim().isNotEmpty)
          .toList(growable: false);
      if (visibleItems.isNotEmpty) {
        slivers.add(SliverToBoxAdapter(
          child: SourceResultSection(
            name: block.name,
            items: visibleItems,
            count: visibleItems.length,
            loading: block.loading,
            error: block.error,
            hasMore: block.hasMore,
            onHeaderTap: () => _openFullResults(id, block.name),
            onRetry: () => _retryPlugin(id),
            onItemTap: (item) => _openResult(id, item),
          ),
        ));
      } else if (!block.loading && _challengeUrl(state, id) != null) {
        blocked.add((id: id, name: block.name, url: _challengeUrl(state, id)!));
      } else {
        final reason = block.loading
            ? 'Searching...'
            : (block.error ??
                (block.items.isEmpty ? 'No results' : 'No cover'));
        empty.add({'id': id, 'name': block.name, 'reason': reason});
      }
    }
    // Never folded away: the title may only exist on a blocked source.
    for (final source in blocked) {
      slivers.add(SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          child: Row(
            children: [
              const Icon(Icons.shield_outlined, size: 18, color: Colors.amber),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${source.name} needs a Cloudflare check',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
              TextButton(
                onPressed: () => _solveAndRetry(source.id, source.url),
                child: const Text('Solve'),
              ),
            ],
          ),
        ),
      ));
    }
    if (empty.isNotEmpty) {
      slivers.add(SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: InkWell(
            onTap: () => setState(() => _showEmptyResults = !_showEmptyResults),
            child: Row(
              children: [
                Icon(
                  _showEmptyResults
                      ? Icons.expand_less
                      : Icons.expand_more,
                  size: 18,
                  color: Colors.white54,
                ),
                const SizedBox(width: 6),
                Text(
                  'Show empty results (${empty.length})',
                  style: const TextStyle(fontSize: 12, color: Colors.white54),
                ),
              ],
            ),
          ),
        ),
      ));
      if (_showEmptyResults) {
        slivers.add(SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final e in empty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${e['name']} - ${e['reason']}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        TextButton(
                          onPressed: () => _retryPlugin(e['id']!),
                          child: const Text('Retry', style: TextStyle(fontSize: 11.5)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ));
      }
    }
    slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 12)));
    return CustomScrollView(slivers: slivers);
  }

  /// Every selected module is listed with its result count and error, so a
  /// hidden, failed or timed-out module can never be silent again.
  String _debugLine(Map<String, _PluginBlock> blocks, List<String> ids) {
    final modules = <SearchDebugModule>[];
    for (final id in ids) {
      final block = blocks[id];
      if (block == null) continue;
      modules.add(SearchDebugModule(
        name: block.name,
        count: block.items.length,
        error: block.error,
        loading: block.loading,
      ));
    }
    return formatSearchDebugLine(
      modules,
      firstResultMs: _firstResultMs,
    );
  }

  void _openFullResults(String pluginId, String pluginName) {
    final block = _blocks[pluginId];
    if (block == null) return;
    final query = _resultsQuery ?? '';
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _FullResultsScreen(
          pluginId: pluginId,
          pluginName: pluginName,
          query: query,
          items: block.items,
          hasMore: block.hasMore,
          nextPage: block.nextPage,
          onLoadMore: () => _loadMore(pluginId),
          onOpen: (item) => _openResult(pluginId, item),
        ),
      ),
    );
  }

  void _searchAllPlugins() {
    final state = context.read<AppState>();
    setState(() {
      _selectedPlugins = _allPluginIds(state);
      _type = 'all';
    });
    final query = _resultsQuery ?? _controller.text.trim();
    if (query.isNotEmpty) _runSearch(query);
  }

  void _openResult(String pluginId, MediaItem item) {
    final state = context.read<AppState>();
    InstalledModule? module;
    for (final m in state.installed) {
      if (m.moduleId == pluginId) {
        module = m;
        break;
      }
    }
    module ??= state.stremioModuleById(pluginId);
    if (module == null) {
      showSnack(context, 'That plugin is no longer installed.');
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailScreen(module: module!, item: item),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Plugin picker
  // ---------------------------------------------------------------------------

  String get _pluginChipLabel {
    final state = context.read<AppState>();
    final all = _allPluginIds(state);
    if (_selectedPlugins.isEmpty || _selectedPlugins.containsAll(all)) {
      return 'All plugins';
    }
    if (_selectedPlugins.length == 1) {
      final id = _selectedPlugins.first;
      for (final m in state.enabledModules) {
        if (m.moduleId == id) return m.name;
      }
      return '1 plugin';
    }
    return '${_selectedPlugins.length} plugins';
  }

  Future<void> _openPluginPicker() async {
    final state = context.read<AppState>();
    final pluginsRaw = <InstalledModule>[
      ...state.enabledModules,
      for (final source in state.stremioSources)
        if (source.enabled && source.hasUrl) state.stremioModuleForAddon(source),
    ];
    final seenPluginNames = <String>{};
    final plugins = pluginsRaw
        .where((m) => seenPluginNames.add(_pluginBaseName(m)))
        .toList(growable: true)
      ..sort((a, b) => a.name.compareTo(b.name));
    var temp = Set<String>.from(
      _selectedPlugins.isEmpty ? _allPluginIds(state) : _selectedPlugins,
    );
    final all = _allPluginIds(state);
    var showSecondary = false;
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setSheet) {
            return SafeArea(
              child: SizedBox(
                height: MediaQuery.of(context).size.height * 0.7,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Plugins',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => setSheet(() => temp = Set.of(all)),
                            child: const Text('Select all'),
                          ),
                          TextButton(
                            onPressed: () => setSheet(() => temp = <String>{}),
                            child: const Text('Clear'),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: PluginSourceSwitch(
                        showSecondary: showSecondary,
                        onChanged: (value) =>
                            setSheet(() => showSecondary = value),
                      ),
                    ),
                    Expanded(
                      child: Builder(
                        builder: (context) {
                          // Recompute from state so a source switch refreshes
                          // the list (and the tag) immediately.
                          final pluginsRaw = <InstalledModule>[
                            ...state.enabledModules,
                            for (final source in state.stremioSources)
                              if (source.enabled && source.hasUrl)
                                state.stremioModuleForAddon(source),
                          ];
                          final seenPluginNames = <String>{};
                          final plugins = pluginsRaw
                              .where((m) => seenPluginNames.add(_pluginBaseName(m)))
                              .toList(growable: true)
                            ..sort((a, b) => a.name.compareTo(b.name));
                          final visible = plugins
                              .where((p) =>
                                  _isSecondaryModule(state, p) ==
                                  showSecondary)
                              .toList(growable: false);
                          if (visible.isEmpty) {
                            return Center(
                              child: Text(
                                showSecondary
                                    ? 'No secondary plugins'
                                    : 'No primary plugins',
                                style: const TextStyle(color: Colors.white60),
                              ),
                            );
                          }
                          return ListView(
                            children: [
                              for (final plugin in visible)
                                CheckboxListTile(
                                  secondary: ModuleIcon(
                                    iconUrl: plugin.iconUrl,
                                    siteUrl: plugin.siteUrl,
                                  ),
                                  title: Row(
                                    children: [
                                      Expanded(child: Text(plugin.name)),
                                      const SizedBox(width: 8),
                                      _sourceTagForModule(
                                        plugin.moduleId,
                                        onTap: () async {
                                          await _togglePluginSource(
                                              context, plugin);
                                          setSheet(() {});
                                        },
                                      ),
                                    ],
                                  ),
                                  value: temp.contains(plugin.moduleId),
                                  onChanged: (value) {
                                    setSheet(() {
                                      if (value == true) {
                                        temp.add(plugin.moduleId);
                                      } else {
                                        temp.remove(plugin.moduleId);
                                      }
                                    });
                                  },
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      child: FilledButton(
                        onPressed: () => Navigator.of(context).pop(true),
                        child: const Text('Done'),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (changed != true || !mounted) return;
    setState(() {
      _selectedPlugins = temp.isEmpty ? Set.of(all) : temp;
    });
    await state.saveSearchSelection(
      _selectedPlugins,
      _typesForChip[_type] ?? const <String>{},
    );
    final query = _resultsQuery ?? _controller.text.trim();
    if (query.isNotEmpty && _resultsQuery != null) _runSearch(query);
  }

  void _setType(String type) {
    setState(() => _type = type);
    final state = context.read<AppState>();
    unawaited(state.saveSearchSelection(
      _selectedPlugins,
      _typesForChip[type] ?? const <String>{},
    ));
    final query = _resultsQuery;
    if (query != null) _runSearch(query);
  }

  Future<void> _removeHistory(String query) async {
    final state = context.read<AppState>();
    await state.deleteSearchHistory(query);
    await _loadHistory();
    if (!mounted) return;
    setState(() {
      _suggestions = _controller.text.trim().isEmpty
          ? const []
          : buildSuggestions(
              query: _controller.text,
              history: _history,
              local: _localTitles(),
              tmdb: _tmdbItems,
            );
    });
  }

  Future<void> _clearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear search history?'),
        content: const Text('Every saved search on this device is removed.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await context.read<AppState>().clearSearchHistory();
    await _loadHistory();
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (!state.searchV2) {
      return LegacySearchScreen(
        initialQuery: widget.initialQuery,
        initialSelectedPlugins: widget.initialSelectedPlugins,
        embedded: widget.embedded,
      );
    }

    final Widget body;
    if (_resultsQuery != null) {
      body = _buildResults(state);
    } else if (_controller.text.trim().isEmpty) {
      body = _buildEmpty(state);
    } else {
      body = _buildSuggestions(state);
    }

    final content = SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: _SearchField(
                controller: _controller,
                focusNode: _focus,
                onChanged: _onChanged,
                onSubmitted: (_) => _submitField(),
                onClear: clearText,
                onPlugins: _openPluginPicker,
              ),
            ),
            _FilterRow(
              pluginLabel: _pluginChipLabel,
              onPlugins: _openPluginPicker,
              type: _type,
              onType: _setType,
            ),
            Expanded(
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification is ScrollStartNotification &&
                      notification.dragDetails != null) {
                    _focus.unfocus();
                  }
                  return false;
                },
                child: body,
              ),
            ),
          ],
        ),
      );
    // As a tab the shell handles back centrally (see Shell), because a
    // PopScope here would stay registered even while another tab is visible.
    if (widget.embedded) return content;
    return PopScope(
      canPop: _controller.text.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) clearText();
      },
      child: content,
    );
  }

  Widget _buildEmpty(AppState state) {
    final recent = _history.take(10).toList(growable: false);
    final trending = _trending;
    if (!_historyLoaded) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: const [
          _SkeletonLine(width: 140),
          SizedBox(height: 16),
          _SkeletonLine(width: double.infinity),
          SizedBox(height: 12),
          _SkeletonLine(width: double.infinity),
        ],
      );
    }
    if (recent.isEmpty && trending.isEmpty) {
      return EmptyState(
        icon: Icons.search,
        title: 'Find something to watch',
        body: state.enabledModules.isEmpty
            ? 'Install a plugin in Settings → Models, then search here.'
            : 'Type a title — even part of one. Your history will appear here.',

      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 96),
      children: [
        if (recent.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Recent searches',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                TextButton(
                  onPressed: _clearHistory,
                  child: const Text('Clear all'),
                ),
              ],
            ),
          ),
          for (final entry in recent)
            _HistoryRow(
              entry: entry,
              onTap: () => _runSearch(entry.query),
              onEdit: () => _editSuggestion(entry.query),
              onRemove: () => _removeHistory(entry.query),
            ),
        ],
        if (trending.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
            child: Text(
              'Trending',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final item in trending)
                  ActionChip(
                    label: Text(item.text),
                    onPressed: () => _runSearch(item.text),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSuggestions(AppState state) {
    final query = _controller.text.trim();
    final suggestions = _suggestions;
    final plugin = _pluginChipLabel;
    return ListView(
      padding: const EdgeInsets.only(top: 4, bottom: 96),
      children: [
        if (suggestions.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
            child: Text(
              'No local matches yet. Press search to look in $plugin.',
              style: const TextStyle(fontSize: 12.5, color: Colors.white54),
            ),
          )
        else
          AnimatedSize(
            duration: const Duration(milliseconds: 150),
            alignment: Alignment.topCenter,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final suggestion in suggestions)
                  _SuggestionRow(
                    suggestion: suggestion,
                    query: query,
                    onTap: () => _runSearch(suggestion.query),
                    onEdit: () => _editSuggestion(suggestion.query),
                  ),
              ],
            ),
          ),
        ListTile(
          leading: const Icon(Icons.search),
          title: Text(
            'Search "$query" in $plugin',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _runSearch(query),
        ),
      ],
    );
  }

  Widget _buildResults(AppState state) {
    final blocks = _blocks;
    if (_filterMessage != null) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 24),
          const Icon(Icons.filter_alt_off, size: 40, color: Colors.white24),
          const SizedBox(height: 14),
          Text(
            _filterMessage!,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 18),
          Center(
            child: FilledButton(
              onPressed: _searchAllPlugins,
              child: const Text('Search all plugins'),
            ),
          ),
        ],
      );
    }
    if (blocks.isEmpty) {
      return _NoResults(
        query: _resultsQuery ?? '',
        offline: _offline,
        anyPluginAnswered: false,
        onSearchAll: _searchAllPlugins,
        onRetry: () => _runSearch(_resultsQuery ?? ''),
      );
    }

    final grouped = state.groupedSearchResults;
    final ids = blocks.keys.toList();
    final singlePlugin = _selectedPlugins.length <= 1 || state.enabledModules.length <= 1;
    if (!grouped) {
      final tiles = <({String pluginId, String pluginName, String pluginVersion, MediaItem item})>[];
      for (final id in ids) {
        for (final item in blocks[id]!.items) {
          tiles.add((
            pluginId: id,
            pluginName: blocks[id]!.name,
            pluginVersion: blocks[id]!.version,
            item: item,
          ));
        }
      }
      return CustomScrollView(
        slivers: [
          if (_offline)
            const SliverToBoxAdapter(child: _OfflineNote()),
          if (_sourcesLoading)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('Loading sources...'),
              ),
            ),
          if (_searching)
            const SliverToBoxAdapter(
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_searching && _pendingPlugins.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Text(
                  '${_pendingPlugins.length} still searching…',
                  style: const TextStyle(fontSize: 11.5, color: Colors.white54),
                ),
              ),
            ),
          for (final id in ids)
            if (blocks[id] != null && blocks[id]!.items.isEmpty)
              SliverToBoxAdapter(
                child: _PluginThinRow(
                  name: blocks[id]!.name,
                  loading: blocks[id]!.loading,
                  error: blocks[id]!.error,
                  onRetry: () => _retryPlugin(id),
                ),
              ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                childAspectRatio: 0.52,
                crossAxisSpacing: 10,
                mainAxisSpacing: 14,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final tile = tiles[index];
                  return _ResultTile(
                    item: tile.item,
                    pluginBadge: tile.pluginName,
                    provider: tile.pluginVersion.trim().isEmpty
                        ? tile.pluginName
                        : '${tile.pluginName} ${tile.pluginVersion}',
                    onTap: () => _openResult(tile.pluginId, tile.item),
                  );
                },
                childCount: tiles.length,
              ),
            ),
          ),
        ],
      );
    }

    if (!singlePlugin) {
      return _buildGroupedRows(state, blocks, ids);
    }

    final visible = ids
        .where((id) => blocks[id]?.items.isNotEmpty ?? false)
        .toList(growable: false);
    return CustomScrollView(
      slivers: [
        if (_offline) const SliverToBoxAdapter(child: _OfflineNote()),
        if (_searching)
          const SliverToBoxAdapter(
            child: LinearProgressIndicator(minHeight: 2),
          ),
        if (_searching && _pendingPlugins.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Text(
                '${_pendingPlugins.length} still searching…',
                style: const TextStyle(fontSize: 11.5, color: Colors.white54),
              ),
            ),
          ),
        for (final id in ids)
          if (blocks[id] != null && blocks[id]!.items.isEmpty)
            SliverToBoxAdapter(
              child: _PluginThinRow(
                name: blocks[id]!.name,
                loading: blocks[id]!.loading,
                error: blocks[id]!.error,
                onRetry: () => _retryPlugin(id),
              ),
            ),
        for (final id in visible)
          SliverMainAxisGroup(
            slivers: [
              SliverPersistentHeader(
                pinned: true,
                delegate: _SectionHeaderDelegate(
                  height: 46,
                  child: _PluginHeader(
                    name: blocks[id]!.name,
                    count: blocks[id]!.items.length,
                    loading: false,
                    error: null,
                    onRetry: () => _retryPlugin(id),
                  ),
                ),
              ),
              SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  sliver: SliverGrid(
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      childAspectRatio: 0.52,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 14,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final item = blocks[id]!.items[index];
                        return _ResultTile(
                          item: item,
                          onTap: () => _openResult(id, item),
                        );
                      },
                      childCount: blocks[id]!.items.length,
                    ),
                  ),
                ),
              if (blocks[id]!.hasMore)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: OutlinedButton(
                      onPressed: blocks[id]!.loadingMore
                          ? null
                          : () => _loadMore(id),
                      child: blocks[id]!.loadingMore
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child:
                                  VesperLoader(size: 24),
                            )
                          : const Text('Load more'),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Widgets
// ---------------------------------------------------------------------------

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onSubmitted,
    required this.onClear,
    required this.onPlugins,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;
  final VoidCallback onPlugins;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        return Container(
          height: 72,
          decoration: BoxDecoration(
            color: const Color(0xFF181524),
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              const Icon(Icons.search, color: Colors.white54),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focusNode,
                  textInputAction: TextInputAction.search,
                  onChanged: onChanged,
                  onSubmitted: onSubmitted,
                  style: const TextStyle(fontSize: 15),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Search movies, series, anime',
                    hintMaxLines: 1,
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Plugins',
                icon: const Icon(Icons.extension_outlined, color: Colors.white54),
                onPressed: onPlugins,
              ),
              if (value.text.isNotEmpty)
                IconButton(
                  tooltip: 'Clear',
                  icon: const Icon(Icons.close, color: Colors.white54),
                  onPressed: onClear,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _FilterRow extends StatelessWidget {
  const _FilterRow({
    required this.pluginLabel,
    required this.onPlugins,
    required this.type,
    required this.onType,
  });

  final String pluginLabel;
  final VoidCallback onPlugins;
  final String type;
  final ValueChanged<String> onType;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Row(
        children: [
          for (final chip in _typeChips) ...[
            ChoiceChip(
              label: Text(chip.label),
              selected: chip.key == type,
              selectedColor: const Color(0xFFFFB454),
              labelStyle: TextStyle(
                color: chip.key == type
                    ? const Color(0xFF241500)
                    : Colors.white70,
              ),
              backgroundColor: const Color(0xFF242033),
              onSelected: (_) => onType(chip.key),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.entry,
    required this.onTap,
    required this.onEdit,
    required this.onRemove,
  });

  final SearchHistoryEntry entry;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      onLongPress: onEdit,
      child: SizedBox(
        height: 48,
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 4),
          child: Row(
            children: [
              const Icon(Icons.history, size: 20, color: Colors.white38),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  entry.query,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
              ),
              IconButton(
                tooltip: 'Edit in search bar',
                icon: const Icon(Icons.north_west, size: 18),
                onPressed: onEdit,
              ),
              IconButton(
                tooltip: 'Remove',
                icon: const Icon(Icons.close, size: 18),
                onPressed: onRemove,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({
    required this.suggestion,
    required this.query,
    required this.onTap,
    required this.onEdit,
  });

  final SearchSuggestion suggestion;
  final String query;
  final VoidCallback onTap;
  final VoidCallback onEdit;

  IconData get _icon {
    switch (suggestion.kind) {
      case SuggestionKind.history:
        return Icons.history;
      case SuggestionKind.local:
        return Icons.bookmark_border;
      case SuggestionKind.tmdb:
        return Icons.public;
    }
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      onLongPress: onEdit,
      child: SizedBox(
        height: 72,
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 4),
          child: Row(
            children: [
              if (suggestion.poster != null && suggestion.poster!.isNotEmpty)
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(
                    suggestion.poster!,
                    width: 40,
                    height: 60,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => SizedBox(
                      width: 40,
                      height: 60,
                      child: Icon(_icon, size: 18, color: Colors.white38),
                    ),
                  ),
                )
              else
                SizedBox(
                  width: 32,
                  child: Icon(_icon, size: 20, color: Colors.white38),
                ),
              const SizedBox(width: 12),
              Expanded(
                child: _HighlightedTitle(
                  title: suggestion.title,
                  query: query,
                  style: const TextStyle(fontSize: 14),
                ),
              ),
              if (suggestion.year != null || suggestion.typeLabel != null)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Text(
                    [
                      if (suggestion.typeLabel != null) suggestion.typeLabel!,
                      if (suggestion.year != null) suggestion.year!,
                    ].join(' · '),
                    style: const TextStyle(fontSize: 11, color: Colors.white38),
                  ),
                ),
              IconButton(
                tooltip: 'Edit in search bar',
                icon: const Icon(Icons.north_west, size: 18),
                onPressed: onEdit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HighlightedTitle extends StatelessWidget {
  const _HighlightedTitle({
    required this.title,
    required this.query,
    required this.style,
  });

  final String title;
  final String query;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final words = title.split(RegExp(r'\s+'));
    final matched = matchedWordIndexes(title, query);
    return Text.rich(
      TextSpan(
        children: [
          for (var i = 0; i < words.length; i++)
            TextSpan(
              text: i == 0 ? words[i] : ' ${words[i]}',
              style: matched.contains(i)
                  ? style.copyWith(fontWeight: FontWeight.w800)
                  : style,
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class _ResultTile extends StatelessWidget {
  const _ResultTile({
    required this.item,
    required this.onTap,
    this.pluginBadge,
    this.provider,
  });

  final MediaItem item;
  final VoidCallback onTap;
  final String? pluginBadge;
  final String? provider;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final poster = item.poster ?? '';
    final year = _yearOf(item.subtitle);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (poster.isEmpty)
                    const ColoredBox(
                      color: Color(0xFF242033),
                      child: Icon(Icons.movie_outlined, color: Colors.white24),
                    )
                  else
                    Image.network(
                      poster,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const ColoredBox(
                        color: Color(0xFF242033),
                        child: Icon(
                          Icons.movie_outlined,
                          color: Colors.white24,
                        ),
                      ),
                    ),
                  if (pluginBadge != null)
                    Positioned(
                      left: 4,
                      top: 4,
                      right: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          pluginBadge!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 8.5),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          if (year != null)
            Text(
              year,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10, color: Colors.white38),
            ),
          if (provider != null && provider!.trim().isNotEmpty)
            Text(
              provider!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10, color: Colors.white54),
            ),
        ],
      ),
    );
  }

  String? _yearOf(String? subtitle) {
    if (subtitle == null) return null;
    final match = RegExp(r'(19|20)\d{2}').firstMatch(subtitle);
    return match?.group(0);
  }
}

class _PluginHeader extends StatelessWidget {
  const _PluginHeader({
    required this.name,
    required this.count,
    required this.loading,
    required this.error,
    required this.onRetry,
  });

  final String name;
  final int count;
  final bool loading;
  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: theme.scaffoldBackgroundColor,
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              name.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: Color(0xFFB3E5FC),
              ),
            ),
          ),
          if (loading)
            const SizedBox(
              width: 14,
              height: 14,
              child: VesperLoader(size: 24),
            )
          else if (error != null)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    error!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5, color: Colors.white70),
                  ),
                ),
                TextButton(
                  onPressed: onRetry,
                  child: const Text('Retry', style: TextStyle(fontSize: 11.5)),
                ),
              ],
            )
          else
            Text(
              '$count',
              style: const TextStyle(fontSize: 12, color: Colors.white38),
            ),
        ],
      ),
    );
  }
}

class _SectionHeaderDelegate extends SliverPersistentHeaderDelegate {
  _SectionHeaderDelegate({required this.height, required this.child});

  final double height;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) =>
      SizedBox(height: height, child: child);

  @override
  bool shouldRebuild(covariant _SectionHeaderDelegate oldDelegate) =>
      oldDelegate.child != child || oldDelegate.height != height;
}

class _OfflineNote extends StatelessWidget {
  const _OfflineNote();

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF242033),
        borderRadius: BorderRadius.circular(10),
      ),
      child: const Row(
        children: [
          Icon(Icons.cloud_off, size: 16, color: Colors.white54),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'You are offline. Plugin results need a connection; your saved '
              'titles and history still work.',
              style: TextStyle(fontSize: 11.5, color: Colors.white54),
            ),
          ),
        ],
      ),
    );
  }
}

class _NoResults extends StatelessWidget {
  const _NoResults({
    required this.query,
    required this.offline,
    required this.anyPluginAnswered,
    required this.onSearchAll,
    required this.onRetry,
  });

  final String query;
  final bool offline;
  final bool anyPluginAnswered;
  final VoidCallback onSearchAll;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 24),
        const Icon(Icons.search_off, size: 40, color: Colors.white24),
        const SizedBox(height: 14),
        Text(
          offline
              ? 'You are offline'
              : 'No results for "$query"',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 10),
        Text(
          offline
              ? 'Connect to the internet to search your plugins. Titles you '
                  'already opened still appear as you type.'
              : anyPluginAnswered
                  ? 'Check the spelling, try fewer words, or search every '
                      'installed plugin.'
                  : 'None of the selected plugins answered. Try again or search '
                      'every installed plugin.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white54, height: 1.4),
        ),
        const SizedBox(height: 18),
        Center(
          child: FilledButton(
            onPressed: onRetry,
            child: const Text('Tap to retry'),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: TextButton.icon(
            onPressed: onSearchAll,
            icon: const Icon(Icons.travel_explore),
            label: const Text('Search all plugins'),
          ),
        ),
      ],
    );
  }
}

class _SkeletonLine extends StatelessWidget {
  const _SkeletonLine({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: 14,
      decoration: BoxDecoration(
        color: const Color(0xFF242033),
        borderRadius: BorderRadius.circular(7),
      ),
    );
  }
}

class _PluginBlock {
  _PluginBlock({required this.name, this.version = ''});

  final String name;
  final String version;
  bool loading = true;
  bool loadingMore = false;
  String? error;
  List<MediaItem> items = const [];
  int nextPage = 2;
  bool hasMore = false;
}



class _PluginThinRow extends StatelessWidget {
  const _PluginThinRow({
    required this.name,
    required this.loading,
    required this.error,
    required this.onRetry,
  });

  final String name;
  final bool loading;
  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final message = loading
        ? 'Searching…'
        : (error != null && error!.trim().isNotEmpty
            ? error!.trim()
            : 'No results');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: Text(
              name.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: Color(0xFFB3E5FC),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              message,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: error != null
                    ? Colors.white70
                    : Colors.white38,
              ),
            ),
          ),
          if (error != null)
            TextButton(
              onPressed: onRetry,
              child: const Text('Retry', style: TextStyle(fontSize: 11.5)),
            ),
        ],
      ),
    );
  }
}

class SourceResultSection extends StatelessWidget {
  const SourceResultSection({
    super.key,
    required this.name,
    required this.items,
    this.count,
    this.loading = false,
    this.error,
    this.hasMore = false,
    required this.onHeaderTap,
    required this.onRetry,
    this.onItemTap,
  });

  final String name;
  final List<MediaItem> items;
  final int? count;
  final bool loading;
  final String? error;
  final bool hasMore;
  final VoidCallback onHeaderTap;
  final VoidCallback onRetry;
  final void Function(MediaItem item)? onItemTap;

  @override
  Widget build(BuildContext context) {
    final visibleItems = items
        .where((i) => (i.poster ?? '').trim().isNotEmpty)
        .toList(growable: false);
    if (visibleItems.isEmpty) return const SizedBox.shrink();
    final scaler = MediaQuery.textScalerOf(context);
    final cardWidth = MediaQuery.of(context).size.width < 360 ? 104.0 : 112.0;
    final posterHeight = cardWidth * 1.5;
    final titleLine = scaler.scale(12.0) * 1.35;
    final labelHeight = titleLine * 2 + 8;
    final rowHeight = posterHeight + 5 + labelHeight + 12;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _PluginRowHeader(
            name: name,
            count: count ?? visibleItems.length,
            loading: loading,
            error: error,
            hasMore: hasMore,
            onTap: onHeaderTap,
            onRetry: onRetry,
          ),
          SizedBox(
            height: rowHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              itemCount: visibleItems.length > 6 ? 7 : visibleItems.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                if (index == 6 || index == visibleItems.length) {
                  final n = visibleItems.length;
                  final label = hasMore ? '$n+' : '$n';
                  return _SeeAllCard(
                    label: 'See all $label',
                    onTap: onHeaderTap,
                  );
                }
                if (index >= visibleItems.length) {
                  return const SizedBox.shrink();
                }
                final item = visibleItems[index];
                return _RowCard(
                  item: item,
                  onTap: () => onItemTap?.call(item),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PluginRowHeader extends StatelessWidget {
  const _PluginRowHeader({
    required this.name,
    required this.count,
    required this.loading,
    required this.error,
    required this.hasMore,
    required this.onTap,
    required this.onRetry,
  });

  final String name;
  final int count;
  final bool loading;
  final String? error;
  final bool hasMore;
  final VoidCallback onTap;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: (loading || error != null) ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                name.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFFB3E5FC),
                ),
              ),
            ),
            if (loading)
              const SizedBox(
                width: 14,
                height: 14,
                child: VesperLoader(size: 24),
              )
            else if (error != null)
              TextButton(
                onPressed: onRetry,
                child: Text(
                  "Couldn't reach $name · Retry",
                  style: const TextStyle(fontSize: 11.5),
                ),
              )
            else
              InkWell(
                onTap: onTap,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      hasMore ? '$count+' : '$count',
                      style: const TextStyle(fontSize: 12, color: Colors.white38),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.chevron_right, size: 16, color: Colors.white38),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RowCard extends StatelessWidget {
  const _RowCard({required this.item, required this.onTap});

  final MediaItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cardWidth = MediaQuery.of(context).size.width < 360 ? 104.0 : 112.0;
    return SizedBox(
      width: cardWidth,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: (item.poster == null || item.poster!.isEmpty)
                    ? const ColoredBox(
                        color: Color(0xFF242033),
                        child: Icon(Icons.movie_outlined, color: Colors.white24),
                      )
                    : Image.network(
                        item.poster!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const ColoredBox(
                          color: Color(0xFF242033),
                          child: Icon(Icons.movie_outlined, color: Colors.white24),
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              item.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            if (item.subtitle != null && item.subtitle!.isNotEmpty)
              Text(
                item.subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: Colors.white38),
              ),
          ],
        ),
      ),
    );
  }
}

class _SeeAllCard extends StatelessWidget {
  const _SeeAllCard({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cardWidth = MediaQuery.of(context).size.width < 360 ? 104.0 : 112.0;
    return SizedBox(
      width: cardWidth,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF242033),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.arrow_forward, color: Colors.white54),
                const SizedBox(height: 6),
                Text(
                  label,
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FullResultsScreen extends StatefulWidget {
  const _FullResultsScreen({
    required this.pluginId,
    required this.pluginName,
    required this.query,
    required this.items,
    required this.hasMore,
    required this.nextPage,
    required this.onLoadMore,
    required this.onOpen,
  });

  final String pluginId;
  final String pluginName;
  final String query;
  final List<MediaItem> items;
  final bool hasMore;
  final int nextPage;
  final Future<({List<MediaItem> items, bool hasMore})?> Function() onLoadMore;
  final void Function(MediaItem item) onOpen;

  @override
  State<_FullResultsScreen> createState() => _FullResultsScreenState();
}

class _FullResultsScreenState extends State<_FullResultsScreen> {
  late List<MediaItem> _items;
  late bool _hasMore;
  bool _loadingMore = false;
  String _type = 'all';

  @override
  void initState() {
    super.initState();
    _items = List<MediaItem>.from(widget.items);
    _hasMore = widget.hasMore;
  }

  List<MediaItem> get _filtered {
    if (_type == 'all') return _items;
    return _items.where((item) {
      final t = (item.payload['type'] ?? item.payload['contentType'] ?? 'movie')
          .toString()
          .toLowerCase();
      switch (_type) {
        case 'movie':
          return t == 'movie';
        case 'series':
          return t == 'series' || t == 'tv';
        case 'anime':
          return t == 'anime';
      }
      return true;
    }).toList();
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    final result = await widget.onLoadMore();
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      if (result != null) {
        _items = List<MediaItem>.from(result.items);
        _hasMore = result.hasMore;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.pluginName} · \'${widget.query}\''),
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                for (final chip in const [
                  ('all', 'All'),
                  ('movie', 'Movies'),
                  ('series', 'TV'),
                  ('anime', 'Anime'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(chip.$2),
                      selected: chip.$1 == _type,
                      onSelected: (_) => setState(() => _type = chip.$1),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                childAspectRatio: 0.52,
                crossAxisSpacing: 10,
                mainAxisSpacing: 14,
              ),
              itemCount: _filtered.length,
              itemBuilder: (context, index) {
                final item = _filtered[index];
                return _ResultTile(
                  item: item,
                  onTap: () => widget.onOpen(item),
                );
              },
            ),
          ),
          if (_hasMore)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: OutlinedButton(
                onPressed: _loadingMore ? null : _loadMore,
                child: _loadingMore
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: VesperLoader(size: 24),
                      )
                    : const Text('Load more'),
              ),
            ),
        ],
      ),
    );
  }
}

Future<void> _togglePluginSource(
  BuildContext context,
  InstalledModule plugin,
) async {
  final state = context.read<AppState>();
  try {
    await state.switchModuleSource(plugin);
    try {
      final manager = context.read<PluginManager>();
      await manager.rebuild();
    } on Object {
      // Best effort.
    }
    if (context.mounted) showSnack(context, 'Switched ${plugin.name} source.');
  } on Object catch (e) {
    if (context.mounted) showSnack(context, e.toString());
  }
}

bool _isSecondaryModule(AppState state, InstalledModule module) {
  if (StremioRef.isModuleId(module.moduleId)) {
    final addonId = StremioRef.addonIdFromModuleId(module.moduleId);
    for (final source in state.stremioSources) {
      if (source.id == addonId) {
        return source.role == StremioRoles.secondaryHome;
      }
    }
    return false;
  }
  return module.moduleId.contains('@');
}

Widget _sourceTagForModule(String moduleId, {VoidCallback? onTap}) {
  final String label;
  if (StremioRef.isModuleId(moduleId)) {
    label = 'Stremio';
  } else if (moduleId.contains('@')) {
    label = 'Secondary';
  } else {
    label = 'Primary';
  }
  final tappable = !StremioRef.isModuleId(moduleId) && onTap != null;
  final tag = Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: Colors.white12,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      label,
      style: const TextStyle(
        fontSize: 10,
        color: Colors.white70,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
  if (!tappable) return tag;
  return InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(6),
    child: tag,
  );
}
