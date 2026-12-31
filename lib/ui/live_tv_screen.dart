import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/live_tv.dart';
import '../core/module/module_kind.dart';
import '../core/db/app_database.dart';
import '../core/plugin/plugin.dart';
import 'widgets.dart';
import '../core/models.dart';
import 'player_screen.dart';
import 'native_player_screen.dart';

const List<String> _liveCategories = <String>[
  'News',
  'Sports',
  'Movies',
  'Music',
  'Kids',
  'Documentary',
  'Religious',
  'Entertainment',
];

class LiveTvScreen extends StatefulWidget {
  const LiveTvScreen({super.key});

  @override
  State<LiveTvScreen> createState() => _LiveTvScreenState();
}

class _LiveTvScreenState extends State<LiveTvScreen> {
  List<LiveSource> _sources = const <LiveSource>[];
  String? _selectedSourceId;
  List<LiveChannel> _channels = const <LiveChannel>[];
  List<HomeSection> _sections = const <HomeSection>[];
  List<String> _countries = const <String>[];
  List<String> _languages = const <String>[];
  Map<String, int> _languageCounts = const <String, int>{};
  Set<String> _favouriteIds = const <String>{};
  List<LiveChannel> _filtered = const <LiveChannel>[];
  int _visibleCount = 300;
  Timer? _searchDebounce;
  bool _loading = false;
  String? _error;
  String _query = '';
  String? _country;
  String? _category;
  String? _language;
  DateTime? _lastFetch;
  int _loadToken = 0;
  LastWatchedLiveChannel? _lastWatched;
  String _moduleQuery = '';
  List<ContentItem> _moduleSearchResults = const <ContentItem>[];
  Timer? _moduleSearchDebounce;
  bool _moduleSearching = false;

  @override
  void initState() {
    super.initState();
    final state = context.read<AppState>();
    _sources = decodeLiveSources(state.settings['liveSources'] ?? '');
    _syncModuleSources(state);
    _selectedSourceId = state.settings['liveSelectedSource'];
    _lastWatched = decodeLastWatchedLiveChannel(
      state.settings['liveLastWatched'] ?? state.settings['liveLastChannel'],
    );
    if (_sources.isNotEmpty) {
      _selectedSourceId ??= _sources.first.id;
      WidgetsBinding.instance.addPostFrameCallback((_) => _load(force: false));
    }
    state.addListener(_onAppStateChange);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _moduleSearchDebounce?.cancel();
    try {
      context.read<AppState>().removeListener(_onAppStateChange);
    } catch (_) {}
    super.dispose();
  }

  void _onAppStateChange() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = context.read<AppState>();
      _syncModuleSources(state);
      if (_selectedSourceId == null && _sources.isNotEmpty) {
        _selectedSourceId = _sources.first.id;
        unawaited(_load(force: false));
      }
      if (mounted) setState(() {});
    });
  }

  void _syncModuleSources(AppState state) {
    final known = _sources.map((s) => s.id).toSet();
    var changed = false;
    for (final module in state.installed) {
      if (!module.enabled) continue;
      if (!isLiveModuleKind(installedModuleMetadata(module))) continue;
      final id = 'module:${module.moduleId}';
      if (known.contains(id)) continue;
      _sources = <LiveSource>[..._sources, LiveSource(
        id: id,
        name: module.name,
        type: 'module',
        url: module.moduleId,
      )];
      known.add(id);
      changed = true;
    }
    final installedIds = state.installed.map((m) => 'module:${m.moduleId}').toSet();
    final filtered = _sources.where((s) =>
        s.type != 'module' || installedIds.contains(s.id)).toList(growable: false);
    if (filtered.length != _sources.length) {
      _sources = filtered;
      changed = true;
    }
    if (changed && _selectedSourceId != null &&
        !_sources.any((s) => s.id == _selectedSourceId)) {
      _selectedSourceId = _sources.isEmpty ? null : _sources.first.id;
    }
  }

  int get _activeFilterCount =>
      (_country != null ? 1 : 0) +
      (_language != null ? 1 : 0) +
      (_category != null ? 1 : 0);

  LiveSource? get _selectedSource {
    for (final s in _sources) {
      if (s.id == _selectedSourceId) return s;
    }
    return _sources.isEmpty ? null : _sources.first;
  }

  Future<File> _cacheFile(String sourceId) async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/live_source_$sourceId.json');
  }

  Future<void> _load({bool force = false}) async {
    final source = _selectedSource;
    if (source == null) return;
    if (source.type == 'module') {
      await _loadModuleSource(source, force: force);
      return;
    }
    final token = ++_loadToken;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
        _channels = const <LiveChannel>[];
        _sections = const <HomeSection>[];
      });
    }
    try {
      final file = await _cacheFile(source.id);
      if (!force) {
        final cached = await compute(_readLiveCache, file.path);
        if (!mounted || token != _loadToken) return;
        if (cached != null) {
          final channels = (cached['channels'] is List)
              ? (cached['channels'] as List)
                  .whereType<Map>()
                  .map((m) => LiveChannel.fromJson(Map<String, dynamic>.from(m)))
                  .toList(growable: false)
              : const <LiveChannel>[];
          // Re-classify old caches so updated categories apply at once.
          final cacheStale = isLiveCacheStale(cached);
          _channels = cacheStale ? reclassifyLiveChannels(channels) : channels;
          _updateDerived();
          _lastFetch = DateTime.tryParse(cached['fetchedAt']?.toString() ?? '');
          if (cacheStale) _lastFetch = null;
          if (mounted) setState(() {});
        }
      }
      final stale = force ||
          _lastFetch == null ||
          DateTime.now().difference(_lastFetch!) > const Duration(days: 1) ||
          _channels.isEmpty;
      if (stale) {
        final result = await compute(_fetchLiveSource, <String, dynamic>{
          'url': source.url,
          'sourceId': source.id,
          'cachePath': file.path,
        });
        if (!mounted || token != _loadToken) return;
        final channels = (result['channels'] is List)
            ? (result['channels'] as List)
                .whereType<Map>()
                .map((m) => LiveChannel.fromJson(Map<String, dynamic>.from(m)))
                .toList(growable: false)
            : const <LiveChannel>[];
        _channels = channels;
        _updateDerived();
        _lastFetch = DateTime.tryParse(result['fetchedAt']?.toString() ?? '');
        _error = null;
        if (mounted) setState(() {});
      }
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('not an M3U')) {
        _error = 'That link is not an M3U playlist';
      } else if (_channels.isEmpty) {
        _error = 'No connection. Try again when online.';
      } else {
        _error = 'Offline. Showing saved channels.';
      }
      if (mounted) setState(() {});
    } finally {
      if (mounted && token == _loadToken) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _loadModuleSource(LiveSource source, {bool force = false}) async {
    final token = ++_loadToken;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
        _channels = const <LiveChannel>[];
        _sections = const <HomeSection>[];
      });
    }
    try {
      final state = context.read<AppState>();
      InstalledModule? module;
      for (final m in state.installed) {
        if (m.moduleId == source.url) {
          module = m;
          break;
        }
      }
      if (module == null) throw StateError('Module not installed');
      final runtime = await state.runtimeFor(module);
      final sections = await runtime.liveSections();
      if (!mounted || token != _loadToken) return;
      _sections = sections;
      _error = null;
      if (mounted) setState(() {});
    } catch (e) {
      if (_sections.isEmpty) {
        _error = 'No connection. Try again when online.';
      } else {
        _error = 'Offline. Showing saved channels.';
      }
      if (mounted) setState(() {});
    } finally {
      if (mounted && token == _loadToken) {
        setState(() => _loading = false);
      }
    }
  }

  Widget _buildModuleContent() {
    final sections = _sections;
    final searching = _moduleQuery.trim().isNotEmpty;
    final results = searching ? _moduleSearchResults : const <ContentItem>[];
    return Column(
      children: [
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: DropdownButton<LiveSource>(
                  isExpanded: true,
                  value: _selectedSource,
                  items: _sources
                      .map((s) => DropdownMenuItem<LiveSource>(
                            value: s,
                            child: Text(s.name),
                          ))
                      .toList(),
                  onChanged: (s) {
                    if (s == null) return;
                    setState(() {
                      _selectedSourceId = s.id;
                      _channels = const <LiveChannel>[];
                      _sections = const <HomeSection>[];
                      _loading = true;
                      _error = null;
                      _moduleQuery = '';
                      _moduleSearchResults = const <ContentItem>[];
                      _updateDerived();
                    });
                    unawaited(context
                        .read<AppState>()
                        .setSetting('liveSelectedSource', s.id));
                    unawaited(_load(force: false));
                  },
                ),
              ),
              IconButton(
                tooltip: 'Add source',
                icon: const Icon(Icons.add),
                onPressed: _addSource,
              ),
              if (_sources.length > 1)
                IconButton(
                  tooltip: 'Remove source',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () {
                    final s = _selectedSource;
                    if (s != null) unawaited(_removeSource(s));
                  },
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Search channels',
              border: OutlineInputBorder(),
            ),
            onChanged: _onModuleSearchChanged,
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _load(force: true),
            child: ListView(
              children: [
                if (_moduleSearching)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: const VesperLoader(size: 72)),
                  )
                else if (searching) ...[
                  if (results.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: Text('No channels found.')),
                    )
                  else
                    for (final item in results)
                      ListTile(
                        title: Text(item.title),
                        onTap: () => unawaited(_openModuleLive(item)),
                      ),
                ] else if (sections.isEmpty && _loading)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: const VesperLoader(size: 72)),
                  )
                else if (sections.isEmpty && _error != null)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(child: Text(_error!)),
                  )
                else if (sections.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('Nothing on Home yet')),
                  )
                else
                  for (final section in sections)
                    _ModuleLiveRow(
                      title: section.title,
                      items: section.items,
                      onItemTap: (item) =>
                          unawaited(_openModuleLive(item)),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _onModuleSearchChanged(String v) {
    _moduleSearchDebounce?.cancel();
    _moduleSearchDebounce = Timer(
      const Duration(milliseconds: 250),
      () async {
        if (!mounted) return;
        final q = v.trim().toLowerCase();
        setState(() {
          _moduleQuery = v;
          _moduleSearching = false;
        });
        final liveItems = <ContentItem>[
          for (final section in _sections)
            for (final item in section.items)
              item,
        ];
        List<ContentItem> filtered = q.isEmpty
            ? liveItems
            : liveItems
                .where((it) => it.title.toLowerCase().contains(q))
                .toList(growable: false);
        // Try the module's own search when it covers live items.
        if (q.isNotEmpty) {
          final source = _selectedSource;
          if (source != null && source.type == 'module') {
            try {
              final state = context.read<AppState>();
              InstalledModule? module;
              for (final m in state.installed) {
                if (m.moduleId == source.url) {
                  module = m;
                  break;
                }
              }
              if (module != null) {
                final runtime = await state.runtimeFor(module);
                try {
                  final found = await runtime.search(v);
                  final liveFound = found
                      .map(contentFromMedia)
                      .toList(growable: false);
                  if (liveFound.isNotEmpty) filtered = liveFound;
                } catch (_) {
                  // Module has no search; keep local filter.
                }
              }
            } catch (_) {
              // Fall back to local filtering.
            }
          }
        }
        if (!mounted) return;
        setState(() {
          _moduleSearchResults = filtered;
        });
      },
    );
    // Show searching state immediately for responsiveness.
    if (v.trim().isNotEmpty) {
      setState(() => _moduleSearching = false);
    }
  }

  Future<void> _openModuleLive(ContentItem channel) async {
    final state = context.read<AppState>();
    final source = _selectedSource;
    if (source == null || source.type != 'module') return;
    InstalledModule? module;
    for (final m in state.installed) {
      if (m.moduleId == source.url) {
        module = m;
        break;
      }
    }
    if (module == null) return;
    final target = module;
    final liveItems = <ContentItem>[
      for (final section in _sections)
        for (final item in section.items)
          item,
    ];
    if (liveItems.isEmpty) return;
    final item = MediaItem(
      id: channel.id,
      title: channel.title,
      poster: channel.poster,
      isLive: true,
      payload: <String, dynamic>{
        'href': channel.id,
        'title': channel.title,
        'isLive': true,
      },
    );
    final episodes = liveItems
        .map((c) => Episode(
              id: c.id,
              title: c.title,
              thumbnail: c.poster,
              isLive: true,
            ))
        .toList(growable: false);
    var index = liveItems.indexWhere((c) => c.id == channel.id);
    if (index < 0) index = 0;
    try {
      final sources = await state
          .resolveStreams(target, item, null)
          .timeout(
            const Duration(seconds: 45),
            onTimeout: () => const <StreamSource>[],
          );
      if (!mounted) return;
      if (sources.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No plugin returned a playable stream for ${channel.title}.')),
        );
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => NativePlayerScreen(
            module: target,
            item: item,
            source: sources.first,
            sources: sources,
            episodes: episodes.isEmpty ? null : episodes,
            episodeIndex: episodes.isEmpty ? null : index,
          ),
        ),
      );
    }     on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }

  void _updateDerived() {
    _countries = _channels
        .map((c) => c.country)
        .where((c) => c.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort();
    final counts = <String, int>{};
    for (final c in _channels) {
      for (final l in c.languages) {
        if (l.trim().isEmpty) continue;
        counts[l] = (counts[l] ?? 0) + 1;
      }
    }
    _languageCounts = Map<String, int>.unmodifiable(counts);
    _languages = counts.keys.toList(growable: false)
      ..sort((a, b) => (counts[b] ?? 0).compareTo(counts[a] ?? 0));
    if (_language != null && !_languages.contains(_language)) {
      _language = null;
    }
    _filtered = filterLiveChannels(
      _channels,
      country: _country,
      category: _category,
      language: _language,
      query: _query,
    );
    // Do not keep a chip selected that has no channels for this source.
    if (_category != null && _filtered.isEmpty && _channels.isNotEmpty) {
      _category = null;
      _filtered = filterLiveChannels(
        _channels,
        country: _country,
        category: null,
        language: _language,
        query: _query,
      );
    }
    if (_language != null && _filtered.isEmpty && _channels.isNotEmpty) {
      _language = null;
      _filtered = filterLiveChannels(
        _channels,
        country: _country,
        category: _category,
        language: null,
        query: _query,
      );
    }
    _visibleCount = 300;
  }

  void _openFilters() {
    String? draftCountry = _country;
    String? draftLanguage = _language;
    String? draftCategory = _category;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final draftFiltered = filterLiveChannels(
              _channels,
              country: draftCountry,
              category: draftCategory,
              language: draftLanguage,
              query: _query,
            );
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(ctx).viewInsets.bottom,
                ),
                child: SizedBox(
                  height: MediaQuery.of(ctx).size.height * 0.75,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                        child: Text(
                          'Filters',
                          style: Theme.of(ctx).textTheme.titleLarge,
                        ),
                      ),
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                          children: [
                            const Text('Country',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                            const SizedBox(height: 4),
                            DropdownButtonFormField<String?>(
                              // ignore: deprecated_member_use
                              value: draftCountry,
                              decoration: const InputDecoration(
                                labelText: 'Country',
                                border: OutlineInputBorder(),
                              ),
                              items: <DropdownMenuItem<String?>>[
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('All countries'),
                                ),
                                ..._countries.map(
                                  (c) => DropdownMenuItem<String?>(
                                    value: c,
                                    child: Text(c),
                                  ),
                                ),
                              ],
                              onChanged: (v) =>
                                  setSheetState(() => draftCountry = v),
                            ),
                            const SizedBox(height: 16),
                            const Text('Language',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                            const SizedBox(height: 4),
                            DropdownButtonFormField<String?>(
                              // ignore: deprecated_member_use
                              value: draftLanguage,
                              decoration: const InputDecoration(
                                labelText: 'Language',
                                border: OutlineInputBorder(),
                              ),
                              items: <DropdownMenuItem<String?>>[
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('All languages'),
                                ),
                                ..._languages.map(
                                  (l) => DropdownMenuItem<String?>(
                                    value: l,
                                    child: Text(
                                      '$l (${_languageCounts[l] ?? 0})',
                                    ),
                                  ),
                                ),
                              ],
                              onChanged: (v) =>
                                  setSheetState(() => draftLanguage = v),
                            ),
                            const SizedBox(height: 16),
                            const Text('Category',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                            const SizedBox(height: 4),
                            DropdownButtonFormField<String?>(
                              // ignore: deprecated_member_use
                              value: draftCategory,
                              decoration: const InputDecoration(
                                labelText: 'Category',
                                border: OutlineInputBorder(),
                              ),
                              items: <DropdownMenuItem<String?>>[
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('All'),
                                ),
                                ..._liveCategories.map(
                                  (c) => DropdownMenuItem<String?>(
                                    value: c,
                                    child: Text(c),
                                  ),
                                ),
                              ],
                              onChanged: (v) =>
                                  setSheetState(() => draftCategory = v),
                            ),
                            const SizedBox(height: 12),
                            Text('${draftFiltered.length} matches'),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        child: Row(
                          children: [
                            TextButton(
                              onPressed: () {
                                setState(() {
                                  _country = null;
                                  _language = null;
                                  _category = null;
                                  _updateDerived();
                                });
                                Navigator.of(ctx).pop();
                              },
                              child: const Text('Clear'),
                            ),
                            const Spacer(),
                            FilledButton(
                              onPressed: () {
                                setState(() {
                                  _country = draftCountry;
                                  _language = draftLanguage;
                                  _category = draftCategory;
                                  _updateDerived();
                                });
                                Navigator.of(ctx).pop();
                              },
                              child: const Text('Apply'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _addSource() async {
    final result = await showDialog<_NewSource>(
      context: context,
      builder: (ctx) => const _AddSourceDialog(),
    );
    if (result == null || !mounted) return;
    final source = LiveSource(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: result.name.trim().isEmpty ? result.url : result.name.trim(),
      type: result.type,
      url: result.url.trim(),
    );
    final state = context.read<AppState>();
    // Validate the source before saving it: fetch and parse it, and refuse
    // anything that is not an M3U playlist.
    try {
      final file = await _cacheFile(source.id);
      final fetched = await compute(_fetchLiveSource, <String, dynamic>{
        'url': source.url,
        'sourceId': source.id,
        'cachePath': file.path,
      });
      final channels = (fetched['channels'] is List)
          ? (fetched['channels'] as List)
              .whereType<Map>()
              .map((m) => LiveChannel.fromJson(Map<String, dynamic>.from(m)))
              .toList(growable: false)
          : const <LiveChannel>[];
      _sources = <LiveSource>[..._sources, source];
      _selectedSourceId = source.id;
      _channels = channels;
      _updateDerived();
      _lastFetch = DateTime.tryParse(fetched['fetchedAt']?.toString() ?? '');
      await state.setSetting(
        'liveSources',
        encodeLiveSources(_sources.where((s) => s.type != 'module').toList()),
      );
      await state.setSetting('liveSelectedSource', source.id);
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That link is not an M3U playlist')),
      );
    }
  }

  Future<void> _removeSource(LiveSource source) async {
    _sources = _sources.where((s) => s.id != source.id).toList();
    if (_selectedSourceId == source.id) {
      _selectedSourceId = _sources.isEmpty ? null : _sources.first.id;
    }
    _channels = const <LiveChannel>[];
    _sections = const <HomeSection>[];
    _updateDerived();
    _lastFetch = null;
    final state = context.read<AppState>();
    if (source.type != 'module') {
      await state.setSetting(
        'liveSources',
        encodeLiveSources(_sources.where((s) => s.type != 'module').toList()),
      );
    }
    if (_selectedSourceId != null) {
      await state.setSetting('liveSelectedSource', _selectedSourceId!);
    }
    if (mounted) setState(() {});
    if (_selectedSource != null) unawaited(_load(force: false));
  }

  Set<String> _favourites(BuildContext context) {
    final state = context.watch<AppState>();
    final raw = state.settings['liveFavourites'];
    if (raw == null || raw.trim().isEmpty) return <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.map((e) => e.toString()).toSet();
    } catch (_) {}
    return <String>{};
  }

  Future<void> _toggleFavourite(BuildContext context, String id) async {
    final state = context.read<AppState>();
    final set = _favourites(context);
    if (set.contains(id)) {
      set.remove(id);
    } else {
      set.add(id);
    }
    await state.setSetting('liveFavourites', jsonEncode(set.toList()));
    if (mounted) setState(() {});
  }

  Future<void> _playLastWatched(BuildContext context) async {
    final last = _lastWatched;
    if (last == null) return;
    if (!isLiveLastWatchedSourceAvailable(last, _sources)) {
      setState(() => _lastWatched = null);
      return;
    }
    LiveChannel? channel;
    for (final c in _channels) {
      if (c.id == last.resolvedChannelId ||
          (c.streamUrl != null && c.streamUrl == last.resolvedStreamUrl)) {
        channel = c;
        break;
      }
    }
    channel ??= LiveChannel(
        id: last.resolvedChannelId.isEmpty
            ? (last.resolvedStreamUrl.isEmpty
                ? last.resolvedSourceId
                : last.resolvedStreamUrl)
            : last.resolvedChannelId,
        name: last.name.isEmpty
            ? (last.resolvedStreamUrl.isEmpty ? 'Channel' : last.resolvedStreamUrl)
            : last.name,
        country: '',
        streamUrl: last.resolvedStreamUrl.isEmpty ? null : last.resolvedStreamUrl,
        source: last.resolvedSourceId,
      );
    unawaited(_playChannel(context, channel));
  }

  Future<void> _playChannel(BuildContext context, LiveChannel channel) async {
    final state = context.read<AppState>();
    // Remember this channel as the last watched one.
    final last = LastWatchedLiveChannel(
      sourceId: channel.source.isNotEmpty ? channel.source : (_selectedSourceId ?? ''),
      channelId: channel.id,
      streamUrl: channel.streamUrl,
      name: channel.name,
    );
    _lastWatched = last;
    final appState = context.read<AppState>();
    unawaited(appState.setSetting(
      'liveLastWatched',
      encodeLastWatchedLiveChannel(last),
    ));

    if (channel.streamUrl != null && channel.streamUrl!.isNotEmpty) {
      final module = InstalledModule(
        moduleId: 'live',
        name: 'Live TV',
        installPath: '',
        installedAt: DateTime.now(),
      );
      final item = MediaItem(
        id: channel.id,
        title: channel.name,
        poster: channel.logo,
        isLive: true,
      );
      final source = StreamSource(
        url: channel.streamUrl!,
        type: channel.streamUrl!.toLowerCase().contains('.m3u8')
            ? 'hls'
            : 'auto',
        quality: 'auto',
        headers: channel.headers,
      );
      final filtered = filterLiveChannels(
        _channels,
        country: _country,
        category: _category,
        query: _query,
      );
      final episodes = filtered
          .map((c) => Episode(
                id: c.id,
                title: c.name,
                thumbnail: c.logo,
                isLive: true,
              ))
          .toList(growable: false);
      final urlMap = <String, String>{
        for (final c in filtered)
          if (c.streamUrl != null && c.streamUrl!.isNotEmpty) c.id: c.streamUrl!,
      };
      final headerMap = <String, Map<String, String>>{
        for (final c in filtered)
          if (c.streamUrl != null && c.streamUrl!.isNotEmpty) c.id: c.headers,
      };
      final idx = filtered.indexWhere((c) => c.id == channel.id);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => NativePlayerScreen(
            module: module,
            item: item,
            source: source,
            episodes: episodes,
            episodeIndex: idx < 0 ? 0 : idx,
            liveStreamUrls: urlMap,
            liveStreamHeaders: headerMap,
          ),
        ),
      );
      return;
    }
    final module = state.installed.firstWhere(
      (m) => m.moduleId == channel.source,
      orElse: () => state.installed.isNotEmpty
          ? state.installed.first
          : InstalledModule(
              moduleId: 'live',
              name: 'Live TV',
              installPath: '',
              installedAt: DateTime.now(),
            ),
    );
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final runtime = await state.runtimeFor(module);
      final item = MediaItem(id: channel.id, title: channel.name, isLive: true);
      final sources = await runtime.sources(item);
      if (sources.isEmpty || !mounted) return;
      final filtered = filterLiveChannels(
        _channels,
        country: _country,
        category: _category,
        query: _query,
      );
      final episodes = filtered
          .map((c) => Episode(
                id: c.id,
                title: c.name,
                thumbnail: c.logo,
                isLive: true,
              ))
          .toList(growable: false);
      final idx = filtered.indexWhere((c) => c.id == channel.id);
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => NativePlayerScreen(
            module: module,
            item: item,
            source: sources.first,
            sources: sources,
            episodes: episodes,
            episodeIndex: idx < 0 ? 0 : idx,
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final favourites = _favourites(context);
    if (_favouriteIds != favourites) {
      _favouriteIds = favourites;
    }
    final filtered = _filtered.isEmpty && _channels.isNotEmpty
        ? filterLiveChannels(_channels,
            country: _country, category: _category, query: _query)
        : _filtered;
    final favChannels = _channels
        .where((c) => favourites.contains(c.id))
        .toList(growable: false);

    final Widget content;
    if (_sources.isEmpty) {
      content = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.live_tv_outlined, size: 56),
              const SizedBox(height: 12),
              const Text(
                'No live TV source yet',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const Text(
                'Add an iptv-org list by country or your own M3U link.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _addSource,
                child: const Text('Add source'),
              ),
            ],
          ),
        ),
      );
    } else if (_selectedSource?.type == 'module') {
      content = _buildModuleContent();
    } else {
      final visibleCount = _visibleCount.clamp(0, filtered.length);
      content = Column(
        children: [
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Row(
              children: [
                Expanded(
                  child: DropdownButton<LiveSource>(
                    isExpanded: true,
                    value: _selectedSource,
                    items: _sources
                        .map((s) => DropdownMenuItem<LiveSource>(
                              value: s,
                              child: Text(s.name),
                            ))
                        .toList(),
                    onChanged: (s) {
                      if (s == null) return;
                      setState(() {
                        _selectedSourceId = s.id;
                        _channels = const <LiveChannel>[];
                        _sections = const <HomeSection>[];
                        _loading = true;
                        _error = null;
                        _country = null;
                        _category = null;
                        _language = null;
                        _query = '';
                        _updateDerived();
                      });
                      unawaited(context
                          .read<AppState>()
                          .setSetting('liveSelectedSource', s.id));
                      unawaited(_load(force: false));
                    },
                  ),
                ),
                IconButton(
                  tooltip: 'Add source',
                  icon: const Icon(Icons.add),
                  onPressed: _addSource,
                ),
                if (_sources.length > 1)
                  IconButton(
                    tooltip: 'Remove source',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () {
                      final s = _selectedSource;
                      if (s != null) unawaited(_removeSource(s));
                    },
                  ),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _load(force: true),
              child: CustomScrollView(
                slivers: [
                  if (_lastWatched != null &&
                      isLiveLastWatchedSourceAvailable(_lastWatched, _sources))
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                        child: Card(
                          child: ListTile(
                            leading: const Icon(Icons.history),
                            title: const Text('Last watched'),
                            subtitle: Text(_lastWatched!.name),
                            trailing: const Icon(Icons.play_arrow),
                            onTap: () => _playLastWatched(context),
                          ),
                        ),
                      ),
                    ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: TextField(
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          hintText: 'Search channels',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (v) {
                          _searchDebounce?.cancel();
                          _searchDebounce = Timer(
                            const Duration(milliseconds: 250),
                            () {
                              if (!mounted) return;
                              setState(() {
                                _query = v;
                                _updateDerived();
                              });
                            },
                          );
                        },
                      ),
                    ),
                  ),
                  if (favChannels.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Favourites',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                            const SizedBox(height: 4),
                            SizedBox(
                              height: 90,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: favChannels.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(width: 8),
                                itemBuilder: (context, i) {
                                  final c = favChannels[i];
                                  return _ChannelTile(
                                    channel: c,
                                    favourite: true,
                                    onTap: () => _playChannel(context, c),
                                    onFavourite: () =>
                                        _toggleFavourite(context, c.id),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: Row(
                        children: [
                          Badge.count(
                            count: _activeFilterCount,
                            isLabelVisible: _activeFilterCount > 0,
                            child: FilledButton.tonalIcon(
                              onPressed: _openFilters,
                              icon: const Icon(Icons.filter_list),
                              label: const Text('Filters'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text('${filtered.length} matches'),
                        ],
                      ),
                    ),
                  ),
                  if (_loading && _channels.isEmpty)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: const VesperLoader(size: 72)),
                      ),
                    )
                  else if (_error != null && _channels.isEmpty)
                    SliverToBoxAdapter(
                      child: Center(child: Text(_error!)),
                    )
                  else if (filtered.isEmpty)
                    const SliverToBoxAdapter(
                      child: Center(child: Text('No channels found.')),
                    )
                  else
                    SliverGrid(
                      delegate: SliverChildBuilderDelegate(
                        (context, i) {
                          final c = filtered[i];
                          return RepaintBoundary(
                            child: _ChannelTile(
                              channel: c,
                              favourite: favourites.contains(c.id),
                              onTap: () => _playChannel(context, c),
                              onFavourite: () =>
                                  _toggleFavourite(context, c.id),
                            ),
                          );
                        },
                        childCount: visibleCount,
                      ),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        childAspectRatio: 1.4,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                      ),
                    ),
                  if (filtered.length > visibleCount)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Center(
                          child: FilledButton(
                            onPressed: () {
                              setState(() {
                                _visibleCount += 300;
                              });
                            },
                            child: Text(
                                'Show more (${filtered.length - visibleCount})'),
                          ),
                        ),
                      ),
                    ),
                  if (_error != null && _channels.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(_error!,
                            style: const TextStyle(color: Colors.orange)),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    return Material(type: MaterialType.transparency, child: content);
  }
}

class _NewSource {
  const _NewSource({required this.type, required this.url, required this.name});
  final String type;
  final String url;
  final String name;
}

class _AddSourceDialog extends StatefulWidget {
  const _AddSourceDialog();

  @override
  State<_AddSourceDialog> createState() => _AddSourceDialogState();
}

class _AddSourceDialogState extends State<_AddSourceDialog> {
  String _type = 'iptv-org';
  final _country = TextEditingController();
  final _url = TextEditingController();
  final _name = TextEditingController();

  @override
  void dispose() {
    _country.dispose();
    _url.dispose();
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add live TV source'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'iptv-org', label: Text('iptv-org')),
              ButtonSegment(value: 'm3u', label: Text('M3U URL')),
            ],
            selected: {_type},
            onSelectionChanged: (s) => setState(() => _type = s.first),
          ),
          const SizedBox(height: 12),
          if (_type == 'iptv-org')
            TextField(
              controller: _country,
              decoration: const InputDecoration(
                labelText: 'Country code',
                hintText: 'US',
              ),
            )
          else
            TextField(
              controller: _url,
              decoration: const InputDecoration(
                labelText: 'M3U URL',
                hintText: 'https://example.com/playlist.m3u',
              ),
            ),
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name (optional)'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final url = _type == 'iptv-org'
                ? 'https://iptv-org.github.io/iptv/countries/${_country.text.trim().toLowerCase()}.m3u'
                : _url.text.trim();
            if (url.trim().isEmpty) return;
            Navigator.of(context).pop(_NewSource(
              type: _type,
              url: url,
              name: _name.text.trim().isEmpty
                  ? (_type == 'iptv-org'
                      ? 'iptv-org ${_country.text.trim().toUpperCase()}'
                      : url)
                  : _name.text.trim(),
            ));
          },
          child: const Text('Add'),
        ),
      ],
    );
  }
}

class _ChannelTile extends StatelessWidget {
  const _ChannelTile({
    required this.channel,
    required this.favourite,
    required this.onTap,
    required this.onFavourite,
  });

  final LiveChannel channel;
  final bool favourite;
  final VoidCallback onTap;
  final VoidCallback onFavourite;

  @override
  Widget build(BuildContext context) {
    final letter = channel.name.trim().isEmpty
        ? '?'
        : channel.name.trim()[0].toUpperCase();
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (channel.logo != null && channel.logo!.isNotEmpty)
                    Image.network(
                      channel.logo!,
                      width: 32,
                      height: 32,
                      errorBuilder: (_, __, ___) => _letter(letter),
                    )
                  else
                    _letter(letter),
                  const Spacer(),
                  IconButton(
                    icon: Icon(favourite ? Icons.star : Icons.star_border),
                    onPressed: onFavourite,
                    iconSize: 18,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                channel.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
              ),
              Text(
                '${channel.country} · ${channel.categories.take(1).join()}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: Colors.white54),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _letter(String letter) => Container(
        width: 32,
        height: 32,
        alignment: Alignment.center,
        color: const Color(0xFF1a1a2e),
        child: Text(letter,
            style: const TextStyle(fontWeight: FontWeight.w700)),
      );
}

class _ModuleLiveRow extends StatelessWidget {
  const _ModuleLiveRow({
    required this.title,
    required this.items,
    required this.onItemTap,
  });

  final String title;
  final List<ContentItem> items;
  final void Function(ContentItem) onItemTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          SizedBox(
            height: 230,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final item = items[index];
                return PosterCard(
                  title: item.title,
                  imageUrl: item.poster,
                  width: 120,
                  onTap: () => onItemTap(item),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

Future<Map<String, dynamic>?> _readLiveCache(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    final raw = await file.readAsString();
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    return Map<String, dynamic>.from(decoded);
  } catch (_) {
    return null;
  }
}

Future<Map<String, dynamic>> _fetchLiveSource(Map<String, dynamic> args) async {
  final url = args['url'] as String;
  final sourceId = args['sourceId'] as String;
  final cachePath = args['cachePath'] as String;
  final resolved = await resolvePlaylistSource(url);
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 45),
  ));
  final resp = await dio.get(resolved, options: Options(responseType: ResponseType.plain));
  final body = resp.data.toString();
  final normalized = body.replaceFirst(RegExp(r'^\uFEFF'), '').trimLeft();
  if (!normalized.startsWith('#EXTM3U') || !normalized.contains('#EXTINF')) {
    throw Exception('That link is not an M3U playlist');
  }
  final channels = parseM3uPlaylist(body, source: sourceId);
  final fetchedAt = DateTime.now().toIso8601String();
  await File(cachePath).writeAsString(jsonEncode(<String, dynamic>{
    'cacheVersion': liveCacheVersion,
    'classifierVersion': classifierVersion,
    'fetchedAt': fetchedAt,
    'channels': channels.map((c) => c.toJson()).toList(),
  }));
  return <String, dynamic>{
    'fetchedAt': fetchedAt,
    'channels': channels.map((c) => c.toJson()).toList(),
  };
}
