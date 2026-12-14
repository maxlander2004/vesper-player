import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/plugin/plugin_manager.dart';
import '../core/search/search_engine.dart';
import '../core/search/tmdb_suggestions.dart';
import 'detail_screen.dart';
import 'widgets.dart';

class LegacySearchScreen extends StatefulWidget {
  const LegacySearchScreen({
    super.key,
    this.initialQuery,
    this.initialSelectedPlugins,
    this.embedded = false,
  });

  final String? initialQuery;
  final Set<String>? initialSelectedPlugins;

  /// True when this screen is a tab inside [Shell], which already draws the
  /// "Search" app bar. Without this the title appeared twice at the top.
  final bool embedded;

  @override
  State<LegacySearchScreen> createState() => _LegacySearchScreenState();
}

class _LegacySearchScreenState extends State<LegacySearchScreen> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  late SearchEngine _realEngine;
  TmdbSuggestionService? _tmdb;

  final ScrollController _scroll = ScrollController();

  Set<String> _selectedTypes = <String>{'movie', 'series', 'anime'};
  Set<String> _selectedPlugins = <String>{};

  // Results state
  final Map<String, List<MediaItem>> _resultsByPlugin = <String, List<MediaItem>>{};
  final Map<String, int> _nextPageByPlugin = <String, int>{};
  final Map<String, bool> _hasMoreByPlugin = <String, bool>{};
  final Set<String> _seenUrls = <String>{};
  bool _busy = false;
  int? _currentSearchId;
  String? _error;

  // Suggestions
  List<TmdbSuggestion> _suggestions = const <TmdbSuggestion>[];
  bool _showSuggestions = false;

  // History
  List<({String query, DateTime time, String? key})> _history = const [];
  bool _loadingHistory = false;

  // Double-tap lock for load more
  final Set<String> _loadingMore = <String>{};

  bool _didInit = false;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _realEngine = SearchEngine(state: context.read<AppState>());
    _init();
  }

  Future<void> _init() async {
    final state = context.read<AppState>();
    // Search every installed plugin by default. A saved filter used to persist
    // (including after installing more plugins), so only some sources ever
    // answered; the Filters sheet can still narrow a session on request.
    final installedIds = state.enabledModules.map((m) => m.moduleId).toSet();
    _selectedTypes = <String>{'movie', 'series', 'anime'};
    _selectedPlugins = widget.initialSelectedPlugins != null
        ? Set<String>.from(widget.initialSelectedPlugins!)
        : Set<String>.from(installedIds);
    if (state.tmdbApiKey.isNotEmpty) {
      _tmdb = TmdbSuggestionService(apiKey: state.tmdbApiKey);
    }
    await _loadHistory();
    _didInit = true;
    if (widget.initialQuery != null && widget.initialQuery!.trim().isNotEmpty) {
      _controller.text = widget.initialQuery!;
      WidgetsBinding.instance.addPostFrameCallback((_) => _runSearch());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    _realEngine.cancel();
    _tmdb?.cancel();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    final state = context.read<AppState>();
    _loadingHistory = true;
    if (mounted) setState(() {});
    final h = await state.searchHistory();
    if (!mounted) return;
    setState(() {
      _history = h;
      _loadingHistory = false;
    });
  }

  // ---------- Search ----------

  Future<void> _runSearch() async {
    final state = context.read<AppState>();
    final query = _controller.text.trim();
    _tmdb?.cancel();
    setState(() {
      _showSuggestions = false;
      _suggestions = const [];
    });

    if (query.length < 2) {
      _realEngine.cancel();
      setState(() {
        _resultsByPlugin.clear();
        _nextPageByPlugin.clear();
        _hasMoreByPlugin.clear();
        _seenUrls.clear();
        _busy = false;
        _error = null;
        _currentSearchId = null;
      });
      return;
    }

    // Save to history on submit.
    await state.addSearchHistory(query);

    // Hide keyboard.
    _focus.unfocus();

    setState(() {
      _busy = true;
      _error = null;
      _resultsByPlugin.clear();
      _nextPageByPlugin.clear();
      _hasMoreByPlugin.clear();
      _seenUrls.clear();
    });

    final myId = (_currentSearchId ?? 0) + 1;
    _currentSearchId = myId;
    final id = await _realEngine.search(
      searchId: myId,
      query: query,
      selectedPlugins: _selectedPlugins,
      selectedTypes: _selectedTypes,
      onPage: (pluginId, page) {
        if (_currentSearchId != myId) return;
        if (!mounted) return;
        setState(() {
          final existing = _resultsByPlugin[pluginId] ?? <MediaItem>[];
          for (final it in page.items) {
            final key = '$pluginId:${it.id}';
            if (_seenUrls.contains(key)) continue;
            _seenUrls.add(key);
            existing.add(it);
          }
          _resultsByPlugin[pluginId] = existing;
          _nextPageByPlugin[pluginId] = page.page + 1;
          _hasMoreByPlugin[pluginId] = page.hasMore;
          _busy = false;
        });
      },
      onError: (pluginId, e) {
        if (!mounted) return;
        setState(() {
          _error = e.toString();
          _busy = false;
        });
      },
    );
    _currentSearchId = id;
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _loadMore(String pluginId) async {
    final state = context.read<AppState>();
    final plugin = state.enabledModules.firstWhere(
      (m) => m.moduleId == pluginId,
      orElse: () => state.enabledModules.first,
    );
    final wrapper = ModulePluginWrapper(plugin, state);
    final key = '$pluginId:${_nextPageByPlugin[pluginId]}';
    if (_loadingMore.contains(key)) return;
    _loadingMore.add(key);
    final query = _controller.text.trim();
    final nextPage = _nextPageByPlugin[pluginId] ?? 2;
    final page = await _realEngine.loadMore(
      query: query,
      plugin: wrapper,
      nextPage: nextPage,
      seenUrls: _seenUrls,
    );
    _loadingMore.remove(key);
    if (!mounted || page == null) return;
    setState(() {
      final existing = _resultsByPlugin[pluginId] ?? <MediaItem>[];
      for (final it in page.items) {
        final key = '$pluginId:${it.id}';
        if (_seenUrls.contains(key)) continue;
        _seenUrls.add(key);
        existing.add(it);
      }
      _resultsByPlugin[pluginId] = existing;
      _nextPageByPlugin[pluginId] = page.page + 1;
      _hasMoreByPlugin[pluginId] = page.hasMore;
    });
  }

  // ---------- Suggestions ----------

  void _onTextChanged(String value) {
    if (value.trim().isEmpty) {
      setState(() {
        _showSuggestions = false;
        _suggestions = const [];
      });
      _runSearch();
      return;
    }
    if (value.trim().length < 2) {
      setState(() {
        _showSuggestions = false;
        _suggestions = const [];
      });
      return;
    }
    final state = context.read<AppState>();
    if (!state.searchSuggestions) {
      setState(() {
        _showSuggestions = false;
        _suggestions = const [];
      });
      return;
    }
    _tmdb?.schedule(value, (items) {
      if (!mounted) return;
      setState(() {
        _suggestions = items;
        _showSuggestions = items.isNotEmpty;
      });
    });
    // Don't auto-search while typing; only suggestions. Clear results? Keep previous.
  }

  void _submitSuggestion(String text, {required bool searchNow}) {
    _controller.text = text;
    _controller.selection = TextSelection.collapsed(offset: text.length);
    setState(() {
      _showSuggestions = false;
      _suggestions = const [];
    });
    if (searchNow) _runSearch();
  }

  // ---------- Provider picker ----------

  Future<void> _openProviderPicker() async {
    final state = context.read<AppState>();
    final allPlugins = state.enabledModules;
    final supportedTypes = _installedSupportedTypes(state);
    var tempTypes = Set<String>.from(_selectedTypes);
    var tempPlugins = Set<String>.from(_selectedPlugins);
    // Ensure all plugins checked by default if selection empty.
    if (tempPlugins.isEmpty) {
      tempPlugins = allPlugins.map((m) => m.moduleId).toSet();
    }

    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1A1A1A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setModal) {
          // Filter plugins by selected types.
          final filtered = allPlugins.where((m) {
            // derive supported types
            final ct = m.contentType.toLowerCase();
            final types = ct == 'anime'
                ? {'anime', 'series'}
                : (ct == 'image' ? {'movie'} : {'movie', 'series'});
            return types.any((t) => tempTypes.contains(t));
          }).toList()
            ..sort((a, b) => a.name.compareTo(b.name));

          // Sync: if tempPlugins doesn't include any of filtered, keep as is.
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(ctx).viewInsets.bottom,
              left: 16,
              right: 16,
              top: 12,
            ),
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.7,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const Text('Filters', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                  const SizedBox(height: 8),
                  // Type chips
                  Wrap(
                    spacing: 8,
                    children: supportedTypes.map((t) {
                      final selected = tempTypes.contains(t);
                      return FilterChip(
                        label: Text(_typeLabel(t)),
                        selected: selected,
                        onSelected: (v) {
                          setModal(() {
                            if (v) {
                              tempTypes.add(t);
                            } else {
                              tempTypes.remove(t);
                            }
                            // refresh plugin list sync handled by rebuild
                          });
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView(
                      children: filtered.map((m) {
                        final checked = tempPlugins.contains(m.moduleId);
                        return CheckboxListTile(
                          value: checked,
                          title: Text(m.name),
                          onChanged: (v) {
                            setModal(() {
                              if (v == true) {
                                tempPlugins.add(m.moduleId);
                              } else {
                                tempPlugins.remove(m.moduleId);
                              }
                            });
                          },
                        );
                      }).toList(),
                    ),
                  ),
                  Row(
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: const Text('Cancel'),
                      ),
                      const Spacer(),
                      FilledButton(
                        onPressed: () {
                          Navigator.of(ctx).pop(true);
                        },
                        child: const Text('Apply'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          );
        });
      },
    );

    if (changed == true) {
      final beforeP = Set<String>.from(_selectedPlugins);
      final beforeT = Set<String>.from(_selectedTypes);
      setState(() {
        _selectedPlugins = tempPlugins;
        _selectedTypes = tempTypes;
      });
      await state.saveSearchSelection(tempPlugins, tempTypes);
      // Re-run search only if something changed.
      if (beforeP.join(',') != tempPlugins.join(',') ||
          beforeT.join(',') != tempTypes.join(',')) {
        await _runSearch();
      }
    }
  }

  Set<String> _installedSupportedTypes(AppState state) {
    final out = <String>{};
    for (final m in state.enabledModules) {
      final ct = m.contentType.toLowerCase();
      if (ct == 'anime') {
        out.addAll(['anime', 'series']);
      } else if (ct == 'image') {
        out.add('movie');
      } else {
        out.addAll(['movie', 'series']);
      }
    }
    if (out.isEmpty) out.addAll(['movie', 'series', 'anime']);
    return out;
  }

  String _typeLabel(String t) {
    switch (t) {
      case 'movie':
        return 'Movie';
      case 'series':
        return 'TV Series';
      case 'anime':
        return 'Anime';
      default:
        return t;
    }
  }

  // ---------- Build ----------

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final manager = context.watch<PluginManager>();

    // Refresh plugin list when modules change (rebuild handled by manager).
    // Auto-reload results if a search is active and plugins changed.
    final installedIds = state.enabledModules.map((m) => m.moduleId).toSet();
    if (_selectedPlugins.isNotEmpty &&
        !_selectedPlugins.any((id) => installedIds.contains(id)) &&
        installedIds.isNotEmpty) {
      _selectedPlugins = installedIds;
    }

    final supportedTypes = _installedSupportedTypes(state);

    // Sync selected types with supported.
    _selectedTypes = _selectedTypes.intersection(supportedTypes);
    if (_selectedTypes.isEmpty) _selectedTypes = Set<String>.from(supportedTypes);

    final query = _controller.text.trim();

    return Scaffold(
      appBar: widget.embedded ? null : AppBar(title: const Text('Search')),
      body: SafeArea(
        child: Column(
          children: [
            // Search bar
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF15161E),
              borderRadius: BorderRadius.circular(16),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.mic, color: Colors.white54),
                  onPressed: () {},
                  tooltip: 'Voice search',
                ),
                const Icon(Icons.search, color: Colors.white54),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _controller,
                    focusNode: _focus,
                    textInputAction: TextInputAction.search,
                    onChanged: _onTextChanged,
                    onSubmitted: (_) => _runSearch(),
                    decoration: const InputDecoration(
                      hintText: 'Search movies, series, anime…',
                      border: InputBorder.none,
                    ),
                  ),
                ),
                if (query.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white54),
                    onPressed: () {
                      _controller.clear();
                      _onTextChanged('');
                    },
                  ),
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                IconButton(
                  icon: const Icon(Icons.tune, color: Colors.white54),
                  onPressed: _openProviderPicker,
                  tooltip: 'Filters',
                ),
              ],
            ),
          ),
        ),
        // Type chips
        if (supportedTypes.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: supportedTypes.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final t = supportedTypes.elementAt(index);
                final selected = _selectedTypes.contains(t);
                return FilterChip(
                  label: Text(_typeLabel(t)),
                  selected: selected,
                  onSelected: (v) {
                    setState(() {
                      if (v) {
                        _selectedTypes.add(t);
                      } else {
                        _selectedTypes.remove(t);
                      }
                    });
                    if (_selectedTypes.isEmpty) {
                      _selectedTypes = Set<String>.from(supportedTypes);
                    }
                    state.saveSearchSelection(_selectedPlugins, _selectedTypes);
                    if (query.length >= 2) _runSearch();
                  },
                );
              },
            ),
          ),
        const SizedBox(height: 8),
        // Suggestions overlay
        if (_showSuggestions && _suggestions.isNotEmpty)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: const Color(0xFF1A1A1A),
              borderRadius: BorderRadius.circular(12),
              boxShadow: const [
                BoxShadow(color: Color(0x66000000), blurRadius: 12),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ..._suggestions.map((s) => ListTile(
                      title: Text(s.text),
                      trailing: IconButton(
                        icon: const Icon(Icons.north_west, size: 16),
                        onPressed: () => _submitSuggestion(s.text, searchNow: false),
                      ),
                      onTap: () => _submitSuggestion(s.text, searchNow: true),
                    )),
                ListTile(
                  title: const Text('Clear suggestions'),
                  onTap: () {
                    setState(() {
                      _suggestions = const [];
                      _showSuggestions = false;
                    });
                  },
                ),
              ],
            ),
          ),
        Expanded(child: _body(state, manager)),
      ],
        ),
      ),
    );
  }

  Widget _body(AppState state, PluginManager manager) {
    final query = _controller.text.trim();
    if (query.isEmpty) {
      // History
      if (_loadingHistory) {
        return const Center(child: CircularProgressIndicator());
      }
      if (_history.isEmpty) {
        return const EmptyState(
          icon: Icons.search,
          title: 'Find something to watch',
          body: 'Type at least 2 characters to search your installed plugins.',
        );
      }
      return Column(
        children: [
          Expanded(
            child: ListView.builder(
              itemCount: _history.length,
              itemBuilder: (context, index) {
                final h = _history[index];
                return ListTile(
                  title: Text(h.query),
                  trailing: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () async {
                      await state.deleteSearchHistory(h.query);
                      await _loadHistory();
                    },
                  ),
                  onTap: () {
                    _controller.text = h.query;
                    _runSearch();
                  },
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: OutlinedButton(
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Clear history?'),
                    content: const Text('This will remove all saved searches.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear')),
                    ],
                  ),
                );
                if (ok == true) {
                  await state.clearSearchHistory();
                  await _loadHistory();
                }
              },
              child: const Text('Clear history'),
            ),
          ),
        ],
      );
    }

    if (_busy && _resultsByPlugin.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _resultsByPlugin.isEmpty) {
      return NoticeCard(title: 'Search could not run', body: _error!);
    }
    if (_resultsByPlugin.isEmpty) {
      return const EmptyState(
        icon: Icons.search_off,
        title: 'No matches',
        body: 'That returned nothing. Try another query.',
      );
    }

    final advanced = state.advancedSearch;
    if (advanced) {
      // Advanced: one section per plugin, pinned first.
      final pluginIds = _resultsByPlugin.keys.toList();
      // sort: pinned first, then A-Z by name
      pluginIds.sort((a, b) {
        final ma = state.installed.firstWhere((m) => m.moduleId == a, orElse: () => state.installed.first);
        final mb = state.installed.firstWhere((m) => m.moduleId == b, orElse: () => state.installed.first);
        if (ma.pinned != mb.pinned) return ma.pinned ? -1 : 1;
        return ma.name.compareTo(mb.name);
      });
      return ListView(
        controller: _scroll,
        children: [
          for (final pid in pluginIds) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      onTap: () {},
                      child: Text(
                        _pluginName(pid, state),
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const Icon(Icons.chevron_right),
                ],
              ),
            ),
            SizedBox(
              height: 200,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: _resultsByPlugin[pid]!.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (context, index) {
                  final item = _resultsByPlugin[pid]![index];
                  return PosterCard(
                    title: item.title,
                    imageUrl: item.poster,
                    width: 120,
                    onTap: () => _openDetail(state, pid, item),
                  );
                },
              ),
            ),
            if (_hasMoreByPlugin[pid] == true)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: OutlinedButton(
                  onPressed: () => _loadMore(pid),
                  child: const Text('Load more'),
                ),
              ),
          ],
          const SizedBox(height: 120),
        ],
      );
    }

    // Simple: interleaved 3-column grid.
    final merged = <MediaItem>[];
    final maxLen = _resultsByPlugin.values.fold<int>(0, (a, b) => a > b.length ? a : b.length);
    for (var i = 0; i < maxLen; i++) {
      for (final pid in _resultsByPlugin.keys) {
        final list = _resultsByPlugin[pid]!;
        if (i < list.length) merged.add(list[i]);
      }
    }
    return GridView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 120),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 0.52,
        crossAxisSpacing: 10,
        mainAxisSpacing: 14,
      ),
      itemCount: merged.length,
      itemBuilder: (context, index) {
        final item = merged[index];
        // find plugin id by item id
        String pid = _resultsByPlugin.keys.first;
        for (final k in _resultsByPlugin.keys) {
          if (_resultsByPlugin[k]!.any((e) => e.id == item.id)) {
            pid = k;
            break;
          }
        }
        return PosterCard(
          title: item.title,
          imageUrl: item.poster,
          width: double.infinity,
          onTap: () => _openDetail(state, pid, item),
        );
      },
    );
  }

  String _pluginName(String pid, AppState state) {
    try {
      return state.installed.firstWhere((m) => m.moduleId == pid).name;
    } catch (_) {
      return pid;
    }
  }

  void _openDetail(AppState state, String pid, MediaItem item) {
    final module = state.installed.firstWhere(
      (m) => m.moduleId == pid,
      orElse: () => state.installed.first,
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => DetailScreen(module: module, item: item)),
    );
  }

}

