import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/continue_watching_card_data.dart';
import '../core/telemetry.dart';
import '../core/feature_flags.dart';
import '../core/db/app_database.dart';
import '../core/models.dart';
import '../core/plugin/home_cache.dart';
import '../core/plugin/plugin.dart';
import '../core/plugin/plugin_manager.dart';
import 'detail_screen.dart';
import 'player_screen.dart';
import 'floating_plugin_switcher.dart';
import 'section_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'modules_screen.dart';
import 'widgets.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.isActive = true});

  final bool isActive;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  late final AnimationController _fade;
  late final Animation<double> _opacity;
  List<HomeSection> _sections = const <HomeSection>[];
  bool _loading = false;
  String? _error;
  int _loadToken = 0;

  PluginManager? _manager;
  String? _activeId;

  @override
  void initState() {
    super.initState();
    _fade = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      value: 1,
    );
    _opacity = _fade.drive(Tween<double>(begin: 0.4, end: 1));
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final m = context.read<PluginManager>();
    if (_manager != m) {
      _manager?.removeListener(_onManagerChanged);
      _manager = m;
      _manager!.addListener(_onManagerChanged);
      _activeId = m.active?.id;
    }
  }

  /// Reloads only when the active module actually changes. Reloading on every
  /// manager notification re-entered _load() while the previous load was still
  /// running, so the newest token always cancelled the one that would have
  /// produced content and Home never left its skeleton.
  void _onManagerChanged() {
    final next = _manager?.active?.id;
    if (next == _activeId) return;
    _activeId = next;
    // Render this plugin's stored rows in the same frame as the switch. Only
    // when nothing is stored do we show a skeleton; the refresh runs after.
    final cached = next == null ? null : HomeCache.peek(next);
    if (mounted) {
      setState(() {
        _sections = cached == null
            ? const <HomeSection>[]
            : List<HomeSection>.from(cached);
        _loading = cached == null;
        _error = null;
      });
      _fade.forward(from: 0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
  }

  @override
  void dispose() {
    _manager?.removeListener(_onManagerChanged);
    _fade.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final token = ++_loadToken;
    final manager = context.read<PluginManager>();
    final state = context.read<AppState>();
    unawaited(state.reloadContinueWatching());
    final activeId = manager.active?.id;
    var cached = activeId == null ? null : HomeCache.peek(activeId);
    if (cached == null && activeId != null && kHomeCacheV2) {
      // First build may beat AppState.init's prime in tests; make sure the
      // persisted rows are in memory before deciding to show a skeleton.
      await HomeCache.prime(state.db);
      if (!mounted) return;
      cached = HomeCache.peek(activeId);
    }
    if (!mounted) return;
    setState(() {
      if (cached != null) {
        _sections = List<HomeSection>.from(cached);
        _loading = false;
      } else {
        _loading = true;
      }
      _error = null;
    });
    final sections = await manager.loadSections();
    // Cache even when a switch has moved on: the rows are still the right rows
    // for this plugin, and discarding them would make the next visit reload.
    if (kHomeCacheV2 && activeId != null && sections.isNotEmpty) {
      await HomeCache.save(state.db, activeId, sections);
    }
    if (!mounted || token != _loadToken) return;
    setState(() {
      // A failed refresh keeps the cached rows on screen instead of blanking
      // them; the error is surfaced only when there is nothing to show.
      if (sections.isNotEmpty) _sections = sections;
      _loading = false;
      _error = manager.error;
    });
  }

  MediaItem _mediaFrom(ContentItem item) => MediaItem(
        id: item.id,
        title: item.title,
        poster: item.poster,
        subtitle: item.subtitle,
        payload: <String, dynamic>{'href': item.id, 'title': item.title},
      );

  void _openDetail(ContentItem item) {
    if (item.isLive) {
      unawaited(_openLive(item));
      return;
    }
    final state = context.read<AppState>();
    final manager = context.read<PluginManager>();
    final activeId = manager.active?.id;
    InstalledModule? module;
    for (final m in state.installed) {
      if (m.moduleId == activeId) {
        module = m;
        break;
      }
    }
    if (module == null) return;
    final target = module;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DetailScreen(module: target, item: _mediaFrom(item)),
      ),
    );
  }

  /// Live channels have no detail page: resolve the stream and start the
  /// player with every channel in the queue, so the Q menu lists them all.
  Future<void> _openLive(ContentItem channel) async {
    final state = context.read<AppState>();
    final manager = context.read<PluginManager>();
    final activeId = manager.active?.id;
    InstalledModule? module;
    for (final m in state.installed) {
      if (m.moduleId == activeId) {
        module = m;
        break;
      }
    }
    if (module == null) return;
    final target = module;
    final channels = <ContentItem>[
      for (final section in _sections)
        for (final item in section.items)
          if (item.isLive) item,
    ];
    final item = MediaItem(
      id: channel.id,
      title: channel.title,
      subtitle: channel.subtitle,
      poster: channel.poster,
      isLive: true,
      payload: <String, dynamic>{
        'href': channel.id,
        'title': channel.title,
        'isLive': true,
      },
    );
    final episodes = <Episode>[
      for (final c in channels)
        Episode(
          id: c.id,
          title: c.title,
          thumbnail: c.poster,
          isLive: true,
        ),
    ];
    var index = channels.indexWhere((c) => c.id == channel.id);
    if (index < 0) index = 0;
    var dialogOpen = false;
    if (mounted) {
      dialogOpen = true;
      unawaited(showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const _OpeningStreamDialog(),
      ));
    }
    void closeDialog() {
      if (!dialogOpen) return;
      dialogOpen = false;
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }

    try {
      final sources = await state
          .resolveStreams(target, item, null)
          .timeout(
            const Duration(seconds: 45),
            onTimeout: () => const <StreamSource>[],
          );
      closeDialog();
      if (!mounted) return;
      if (sources.isEmpty) {
        showSnack(
          context,
          'No plugin returned a playable stream for ${channel.title}.',
        );
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerScreen(
            module: target,
            item: item,
            source: sources.first,
            episodes: episodes.isEmpty ? null : episodes,
            episodeIndex: episodes.isEmpty ? null : index,
          ),
        ),
      );
    } on Object catch (error) {
      closeDialog();
      if (!mounted) return;
      showSnack(context, error.toString());
    } finally {
      closeDialog();
    }
  }

  Future<void> _saveItem(ContentItem item) async {
    final state = context.read<AppState>();
    final moduleId = context.read<PluginManager>().active?.id;
    if (moduleId == null) return;
    if (state.isSaved(moduleId, item.id)) {
      showSnack(context, '${item.title} is already in your library.');
      return;
    }
    await state.saveToLibrary(moduleId: moduleId, item: _mediaFrom(item));
    if (!mounted) return;
    showSnack(context, '${item.title} added to your library.');
  }

  Future<void> _openContinueWatching(ContinueWatchingEntry entry) async {
    final state = context.read<AppState>();
    final module = state.installed.where((m) => m.moduleId == entry.moduleId).firstOrNull;
    if (module == null) {
      showSnack(context, 'Plugin not installed for this title.');
      return;
    }
    MediaItem item;
    try {
      item = MediaItem.fromJson(
          jsonDecode(entry.payload ?? '{}') as Map<String, dynamic>);
    } on Exception catch (error) { debugPrint('home_screen: decode continue-watching item: $error');
      item = MediaItem(id: entry.itemId, title: entry.title, poster: entry.poster);
    }
    Episode? episode;
    if (entry.episodeJson != null) {
      try {
        episode = Episode.fromJson(
            jsonDecode(entry.episodeJson!) as Map<String, dynamic>);
      } on Exception catch (error) { debugPrint('home_screen: decode episode json: $error'); }
    }
    // Opening is a real wait (detail + stream), so show one honest state and
    // remove it before the player is pushed.
    var dialogOpen = false;
    if (mounted) {
      dialogOpen = true;
      unawaited(showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const _OpeningStreamDialog(),
      ));
    }
    void closeDialog() {
      if (!dialogOpen) return;
      dialogOpen = false;
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }

    try {
      // Backfill missing episode_json by loading details in the background.
      List<Episode> episodes = const <Episode>[];
      int episodeIndex = 0;
      if (episode == null) {
        try {
          final runtime = await state.runtimeFor(module);
          final detail = await runtime.detail(item);
          if (detail.episodes.isNotEmpty) {
            Episode? found;
            if (entry.episodeId != null && entry.episodeId!.isNotEmpty) {
              for (final e in detail.episodes) {
                if (e.id == entry.episodeId) {
                  found = e;
                  break;
                }
              }
            }
            if (found == null &&
                entry.season != null &&
                entry.episodeNumber != null) {
              for (final e in detail.episodes) {
                if (e.season == entry.season &&
                    e.number == entry.episodeNumber) {
                  found = e;
                  break;
                }
              }
            }
            if (found == null && entry.episodeNumber != null) {
              for (final e in detail.episodes) {
                if (e.number == entry.episodeNumber) {
                  found = e;
                  break;
                }
              }
            }
            found ??= detail.episodes.first;
            episode = found;
            // Write back to the row.
            unawaited(state.saveProgress(
              entry.moduleId,
              entry.itemId,
              entry.positionMs,
              entry.durationMs,
              episodeId: found.id,
              title: entry.title,
              subtitle: entry.subtitle,
              poster: entry.poster,
              payload: entry.payload,
              episodeJson: jsonEncode(found.toJson()),
              season: found.season,
              episodeNumber: found.number,
              lastQuality: entry.lastQuality,
              completed: entry.completed,
            ));
          }
          episodes = detail.episodes;
        } on Exception catch (error) { debugPrint('home_screen: load detail episodes: $error'); }
      } else {
        // Try to load episodes for next/prev without blocking too long.
        try {
          final runtime = await state.runtimeFor(module);
          final detail = await runtime.detail(item);
          episodes = detail.episodes;
          final idx = episodes.indexWhere((e) => e.id == episode!.id);
          if (idx >= 0) episodeIndex = idx;
        } on Exception catch (error) { debugPrint('home_screen: load detail episodes: $error'); }
      }
      if (episode != null) {
        final idx = episodes.indexWhere((e) => e.id == episode!.id);
        if (idx >= 0) episodeIndex = idx;
      }

      var playModule = module;
      var playItem = item;
      var sources = await state
          .resolveStreams(module, item, episode)
          .timeout(
            const Duration(seconds: 45),
            onTimeout: () => const <StreamSource>[],
          );
      String? usingLabel;
      String? primaryReason;
      // The stored plugin failed: try the backup plugins in priority order.
      if (kPlaybackRoutingV2 && sources.isEmpty && state.backupPlugins) {
        final routed = await state.router.routeSources(
          entry.title,
          episodeNumber: episode?.number ?? entry.episodeNumber,
          scope: state.downloadPluginScope,
        );
        if (routed != null && routed.sources.isNotEmpty) {
          sources = routed.sources;
          playModule = routed.module;
          playItem = routed.item;
          if (routed.usedFallback) {
            usingLabel = routed.label;
            primaryReason = routed.primaryReason;
          }
        }
      }
      if (!mounted) return;
      if (sources.isEmpty) {
        unawaited(Telemetry.recordPlaybackFailure(
          context: 'home',
          error: 'module returned no playable sources',
        ));
        closeDialog();
        showSnack(
          context,
          'No plugin returned a playable stream. Check the plugin or try '
          'another source.',
        );
        return;
      }
      StreamSource chosen = sources.first;
      if (entry.lastQuality != null &&
          sources.any((s) => s.quality == entry.lastQuality)) {
        chosen = sources.firstWhere((s) => s.quality == entry.lastQuality);
      }
      final samePlugin = playModule.moduleId == module.moduleId;
      closeDialog();
      if (usingLabel != null) {
        showSnack(
          context,
          'Using $usingLabel (primary failed: $primaryReason)',
        );
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerScreen(
            module: playModule,
            item: playItem,
            episode: samePlugin ? episode : null,
            source: chosen,
            episodes: samePlugin && episodes.isNotEmpty ? episodes : null,
            episodeIndex:
                samePlugin && episodes.isNotEmpty ? episodeIndex : null,
          ),
        ),
      );
      // Refresh row on return.
      if (mounted) {
        await state.reloadContinueWatching();
      }
    } on Object catch (error) {
      closeDialog();
      if (!mounted) return;
      showSnack(context, error.toString());
    } finally {
      closeDialog();
    }
  }

  void _openSection(HomeSection section) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SectionScreen(
          title: section.title,
          items: section.items,
          onItemTap: _openDetail,
        ),
      ),
    );
  }

  List<ContentItem> get _allItems =>
      _sections.expand((s) => s.items).toList(growable: false);

  List<ContentItem> get _featuredItems {
    if (_sections.isEmpty) return const <ContentItem>[];
    final out = <ContentItem>[];
    for (final item in _sections.first.items) {
      if (out.length >= 5) break;
      if (item.poster == null && item.backdrop == null) continue;
      out.add(item);
    }
    return out;
  }

  List<ContentItem> get _topTenItems {
    final all = _allItems;
    if (all.isEmpty) return const <ContentItem>[];
    return all.take(10).toList(growable: false);
  }

  Future<void> _openSourcePicker() async {
    final manager = context.read<PluginManager>();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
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
              const Text(
                'Installed plugins',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final plugin in manager.plugins)
                      ListTile(
                        leading: Icon(plugin.icon, color: Colors.white70),
                        title: Text(plugin.name),
                        trailing: plugin.id == manager.active?.id
                            ? const Icon(Icons.check, color: Color(0xFF2979FF))
                            : null,
                        onTap: () {
                          Navigator.of(ctx).pop();
                          unawaited(manager.select(plugin.id));
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final manager = context.watch<PluginManager>();

    // Re-load when the active plugin changes.
    // (Handled by listening below.)

    if (state.loadingCatalogue && state.snapshot == null) {
      return const Center(child: CircularProgressIndicator());
    }

    if (state.catalogueError != null && state.snapshot == null) {
      return EmptyState(
        icon: Icons.cloud_off,
        title: 'Catalogue unreachable',
        body: state.catalogueError!,
        action: FilledButton(
          onPressed: state.refreshCatalogue,
          child: const Text('Retry'),
        ),
      );
    }

    if (state.enabledModules.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        title: 'No module installed',
        body:             'Vesper ships no sources of its own. Open Modules, install a '
            'module from the catalogue, and Home will fill in from it.',
        action: FilledButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const ModulesScreen()),
          ),
          child: const Text('Open Modules'),
        ),
      );
    }

    final active = manager.active;
    final moduleId = active?.id;
    final hasSections = _sections.isNotEmpty;

    return Container(
      color: const Color(0xFF0B0C10),
      child: Stack(
      children: [
        FadeTransition(
          opacity: _opacity,
          child: RefreshIndicator(
          onRefresh: _load,
          child: CustomScrollView(
            controller: _scrollController,
            slivers: [
              if (_featuredItems.isNotEmpty)
                SliverToBoxAdapter(
                  child: _Hero(
                    items: _featuredItems,
                    active: active,
                    manager: manager,
                    state: state,
                    moduleId: moduleId,
                    onOpen: _openDetail,
                    onSave: _saveItem,
                    onOpenSourcePicker: _openSourcePicker,
                  ),
                ),
              if (_topTenItems.isNotEmpty)
                SliverToBoxAdapter(
                  child: _TopTenRow(
                    items: _topTenItems,
                    onItemTap: _openDetail,
                    isSaved: (item) =>
                        moduleId != null && state.isSaved(moduleId, item.id),
                    onSave: _saveItem,
                  ),
                ),
              if (kContinueWatchingRow && state.continueWatching.isNotEmpty)
                SliverToBoxAdapter(
                  child: _ContinueWatchingRow(
                    entries: state.continueWatching,
                    onOpen: _openContinueWatching,
                  ),
                ),
              if (_loading && !hasSections)
                const SliverToBoxAdapter(child: _SkeletonRows())
              else if (_error != null && !hasSections)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(
                    icon: Icons.error_outline,
                    title: 'Home could not load',
                    body: _error!,
                    action: FilledButton(
                      onPressed: _load,
                      child: const Text('Retry'),
                    ),
                  ),
                )
              else if (!hasSections)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(
                    icon: Icons.home_outlined,
                    title: 'Nothing on Home yet',
                    body: 'This module returned no home feed. '
                        'Try Search, or switch to another installed module.',
                    action: FilledButton(
                      onPressed: _load,
                      child: const Text('Retry'),
                    ),
                  ),
                )
              else ...[
                for (final section in _sections)
                  SliverToBoxAdapter(
                    child: _ContentRow(
                      title: section.title,
                      items: section.items,
                      onOpenFull: () => _openSection(section),
                      onItemTap: _openDetail,
                      isSaved: (item) =>
                          moduleId != null && state.isSaved(moduleId, item.id),
                      onSave: _saveItem,
                    ),
                  ),
              ],
              const SliverToBoxAdapter(child: SizedBox(height: 120)),
            ],
          ),
        ),
        ),
        if (hasSections)
          Positioned(
            top: 8,
            left: 0,
            right: 0,
            child: Center(
              child: Material(
                color: const Color(0xFFFF8C00),
                borderRadius: BorderRadius.circular(24),
                child: InkWell(
                  onTap: () => _scrollController.animateTo(
                    0,
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.easeOut,
                  ),
                  borderRadius: BorderRadius.circular(24),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.arrow_upward, color: Colors.white, size: 16),
                        SizedBox(width: 6),
                        Text(
                          'Back to top',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (widget.isActive)
          Positioned(
            right: 16,
            bottom: 16 + 72, // above bottom nav
            child: FloatingPluginSwitcher(
              scrollController: _scrollController,
              onOpenSettings: _openSettings,
            ),
          ),
      ],
    ),
    );
  }
}


/// The top banner. It shows one title from the first Home row at a time and
/// advances to the next every [_HeroCarouselState._dwell], or as soon as the
/// user swipes sideways.
class _HeroCarousel extends StatefulWidget {
  const _HeroCarousel({
    required this.items,
    required this.onOpen,
    required this.onSave,
  });

  final List<ContentItem> items;
  final void Function(ContentItem) onOpen;
  final void Function(ContentItem) onSave;

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  /// How long a slide stays before the next one arrives.
  static const Duration _dwell = Duration(seconds: 6);
  static const Duration _slide = Duration(milliseconds: 600);

  final PageController _controller = PageController();
  Timer? _timer;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _restartTimer();
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final listChanged = oldWidget.items.length != widget.items.length ||
        (widget.items.isNotEmpty &&
            (oldWidget.items.isEmpty ||
                oldWidget.items.first.id != widget.items.first.id));
    if (!listChanged) return;
    _index = 0;
    if (_controller.hasClients) _controller.jumpToPage(0);
    _restartTimer();
  }

  void _restartTimer() {
    _timer?.cancel();
    if (widget.items.length < 2) return;
    _timer = Timer.periodic(_dwell, (_) => _advance());
  }

  void _advance() {
    if (!mounted || widget.items.length < 2) return;
    final next = (_index + 1) % widget.items.length;
    if (!_controller.hasClients) {
      setState(() => _index = next);
      return;
    }
    _controller.animateToPage(
      next,
      duration: _slide,
      curve: Curves.easeInOutCubic,
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final height = MediaQuery.sizeOf(context).height * 0.6;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            controller: _controller,
            itemCount: items.length,
            onPageChanged: (value) {
              setState(() => _index = value);
              // Give the slide the user just landed on its full dwell time
              // instead of letting a pending tick cut it short.
              _restartTimer();
            },
            itemBuilder: (context, index) => _HeroSlide(
              item: items[index],
              onOpen: () => widget.onOpen(items[index]),
              onSave: () => widget.onSave(items[index]),
            ),
          ),
          Positioned(
            top: 12,
            left: 16,
            child: IconButton(
              icon: const Icon(Icons.search, color: Colors.white),
              onPressed: () {
                final activeId = context.read<PluginManager>().active?.id;
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => SearchScreen(
                      initialSelectedPlugins: activeId == null
                          ? null
                          : <String>{activeId},
                    ),
                  ),
                );
              },
            ),
          ),
          const Positioned(
            top: 12,
            right: 16,
            child: CircleAvatar(
              radius: 16,
              backgroundColor: Color(0xFF1C1E27),
              child: Icon(Icons.person, size: 18, color: Colors.white70),
            ),
          ),
          if (items.length > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 10,
              child: IgnorePointer(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < items.length; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        height: 5,
                        width: i == _index ? 16 : 5,
                        decoration: BoxDecoration(
                          color: i == _index
                              ? Colors.white
                              : Colors.white38,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _HeroSlide extends StatelessWidget {
  const _HeroSlide({
    required this.item,
    required this.onOpen,
    required this.onSave,
  });

  final ContentItem item;
  final VoidCallback onOpen;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final image = item.backdrop ?? item.poster;
    final meta = <String>[
      if (item.year != null) '${item.year}',
      ...item.genres.take(2),
      if (item.rating != null && item.rating! > 0)
        '★ ${item.rating!.toStringAsFixed(1)}',
    ];
    return GestureDetector(
      onTap: onOpen,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (image != null)
            Image.network(
              image,
              fit: BoxFit.cover,
              cacheWidth: 1080,
              errorBuilder: (_, __, ___) =>
                  Container(color: const Color(0xFF1C1E27)),
            )
          else
            Container(color: const Color(0xFF1C1E27)),
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x33000000),
                  Color(0x99000000),
                  Color(0xFF0B0C10),
                ],
                stops: [0.0, 0.5, 1.0],
              ),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 34,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(
                  meta.isEmpty ? (item.subtitle ?? '') : meta.join(' • '),
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _HeroAction(
                      icon: Icons.add,
                      label: 'My List',
                      onTap: onSave,
                    ),
                    const SizedBox(width: 10),
                    FilledButton.icon(
                      onPressed: onOpen,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Play'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                      ),
                    ),
                    const SizedBox(width: 10),
                    _HeroAction(
                      icon: Icons.info_outline,
                      label: 'Info',
                      onTap: onOpen,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroAction extends StatelessWidget {
  const _HeroAction({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 22),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11)),
        ],
      ),
    );
  }
}

class _ContinueWatchingRow extends StatefulWidget {
  const _ContinueWatchingRow({
    required this.entries,
    required this.onOpen,
  });
  final List<ContinueWatchingEntry> entries;
  final Future<void> Function(ContinueWatchingEntry) onOpen;

  @override
  State<_ContinueWatchingRow> createState() => _ContinueWatchingRowState();
}

class _ContinueWatchingRowState extends State<_ContinueWatchingRow> {
  int? _busyIndex;

  static Future<void> _showAll(
    BuildContext context,
    Future<void> Function(ContinueWatchingEntry) onOpen,
  ) async {
    final state = context.read<AppState>();
    final entries = await state.allContinueWatching();
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.7,
          child: ListView.builder(
            itemCount: entries.length,
            itemBuilder: (_, i) {
              final e = entries[i];
              return ListTile(
                title: Text(e.title),
                subtitle: Text(e.subtitle ?? ''),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onOpen(e);
                },
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(child: SectionHeader('Continue Watching')),
              if (widget.entries.length >= 20)
                TextButton(
                  onPressed: () => _showAll(context, widget.onOpen),
                  child: const Text('See all'),
                ),
            ],
          ),
          SizedBox(
            height: 150,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: widget.entries.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final entry = widget.entries[index];
                return _ContinueWatchingCard(
                  entry: entry,
                  busy: _busyIndex == index,
                  onTap: () async {
                    setState(() => _busyIndex = index);
                    try {
                      await widget.onOpen(entry);
                    } finally {
                      if (mounted) setState(() => _busyIndex = null);
                    }
                  },
                  onLongPress: () { _showSheet(context, entry, widget.onOpen); },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  static void _showSheet(
    BuildContext context,
    ContinueWatchingEntry entry,
    Future<void> Function(ContinueWatchingEntry) onOpen,
  ) {
    final state = context.read<AppState>();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(entry.title,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              if (entry.subtitle != null)
                Text(entry.subtitle!, style: const TextStyle(color: Colors.white54)),
              const SizedBox(height: 8),
              if (entry.poster != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.network(entry.poster!,
                      height: 120, width: double.infinity, fit: BoxFit.cover,
                      cacheWidth: 720,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: entry.durationMs <= 0
                    ? 0
                    : (entry.positionMs / entry.durationMs).clamp(0.0, 1.0),
              ),
              const SizedBox(height: 4),
              Text(
                'watched ${_fmt(entry.positionMs)} of ${_fmt(entry.durationMs)}',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      onOpen(entry);
                    },
                    child: const Text('Resume'),
                  ),
                  OutlinedButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      state.markWatched(entry.key);
                    },
                    child: const Text('Mark as watched'),
                  ),
                  OutlinedButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      state.hideFromContinueWatching(entry.key);
                    },
                    child: const Text('Remove'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _fmt(int ms) {
    final m = (ms / 60000).floor();
    final s = ((ms % 60000) / 1000).floor();
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

class _ContinueWatchingCard extends StatelessWidget {
  static Widget _placeholderTile(String title) {
    final letter = title.trim().isEmpty ? '?' : title.trim()[0].toUpperCase();
    return Container(
      color: const Color(0xFF1a1a2e),
      alignment: Alignment.center,
      child: Text(
        letter,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 32,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
  const _ContinueWatchingCard({
    required this.entry,
    required this.onTap,
    required this.onLongPress,
    this.busy = false,
  });
  final ContinueWatchingEntry entry;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final installed = state.installed.any((m) => m.moduleId == entry.moduleId);
    final cardData = continueWatchingCardData(
      title: entry.title,
      subtitle: entry.subtitle,
      season: entry.season,
      episodeNumber: entry.episodeNumber,
      positionMs: entry.positionMs,
      durationMs: entry.durationMs,
      thumbUrl: entry.thumbUrl,
      poster: entry.poster,
    );
    final imageUrl = cardData.imageUrl;
    return GestureDetector(
      onTap: installed && !busy ? onTap : null,
      onLongPress: onLongPress,
      child: SizedBox(
        width: 220,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (imageUrl != null && imageUrl.isNotEmpty)
                      Image.network(
                        imageUrl,
                        fit: BoxFit.cover,
                        cacheWidth: 660,
                        loadingBuilder: (context, child, progress) {
                          if (progress == null) return child;
                          return _placeholderTile(entry.title);
                        },
                        errorBuilder: (_, __, ___) => _placeholderTile(entry.title),
                      )
                    else
                      _placeholderTile(entry.title),
                    // bottom gradient
                    Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Colors.black87],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 8,
                      bottom: 24,
                      right: 8,
                      child: Text(
                        entry.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                          shadows: [Shadow(blurRadius: 4, color: Colors.black)],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 8,
                      bottom: 8,
                      child: Text(
                        [if (cardData.episodeLabel.isNotEmpty) cardData.episodeLabel, cardData.timeLeft]
                            .join(' · '),
                        style: const TextStyle(color: Colors.white70, fontSize: 10),
                      ),
                    ),
                    Positioned.fill(
                      child: Center(
                        child: busy
                            ? const SizedBox(
                                width: 28,
                                height: 28,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.play_circle_fill,
                                color: Colors.white70, size: 36),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: cardData.percent,
                        minHeight: 3,
                        backgroundColor: Colors.white24,
                      ),
                    ),
                    if (!installed)
                      Positioned.fill(
                        child: Container(
                          color: Colors.black54,
                          alignment: Alignment.center,
                          child: const Text('Plugin not installed',
                              style: TextStyle(color: Colors.white70, fontSize: 11)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContentRow extends StatelessWidget {
  const _ContentRow({
    required this.title,
    required this.items,
    required this.onOpenFull,
    required this.onItemTap,
    this.isSaved,
    this.onSave,
  });

  final String title;
  final List<ContentItem> items;
  final VoidCallback onOpenFull;
  final void Function(ContentItem) onItemTap;
  final bool Function(ContentItem)? isSaved;
  final void Function(ContentItem)? onSave;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'See all',
                  icon: const Icon(Icons.chevron_right,
                      color: Color(0xFFFF8C00), size: 22),
                  onPressed: onOpenFull,
                ),
              ],
            ),
          ),
          SizedBox(
            height: 260,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final item = items[index];
                final saved = isSaved?.call(item) ?? false;
                return SizedBox(
                  width: 120,
                  child: GestureDetector(
                    onTap: () => onItemTap(item),
                    child: Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: AspectRatio(
                            aspectRatio: 2 / 3,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (item.poster != null &&
                                    item.poster!.isNotEmpty)
                                  Image.network(
                                    item.poster!,
                                    fit: BoxFit.cover,
                                    cacheWidth: 360,
                                    errorBuilder: (_, __, ___) =>
                                        Container(
                                          color: const Color(0xFF1C1E27),
                                        ),
                                  )
                                else
                                  Container(
                                    color: const Color(0xFF1C1E27),
                                  ),
                                Container(
                                  decoration: const BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Colors.transparent,
                                        Colors.black87,
                                      ],
                                    ),
                                  ),
                                ),
                                Positioned(
                                  left: 8,
                                  right: 8,
                                  bottom: 8,
                                  child: Text(
                                    item.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                      shadows: [
                                        Shadow(
                                            blurRadius: 4,
                                            color: Colors.black),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          right: 6,
                          bottom: 34,
                          child: Material(
                            color: Colors.black54,
                            shape: const CircleBorder(),
                            child: IconButton(
                              tooltip: 'Add to Library',
                              iconSize: 16,
                              icon: Icon(
                                saved ? Icons.favorite : Icons.favorite_border,
                                color: saved
                                    ? const Color(0xFFFF8C00)
                                    : Colors.white,
                              ),
                              onPressed: onSave == null
                                  ? null
                                  : () => onSave!(item),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Hero extends StatefulWidget {
  const _Hero({
    required this.items,
    required this.active,
    required this.manager,
    required this.state,
    required this.moduleId,
    required this.onOpen,
    required this.onSave,
    required this.onOpenSourcePicker,
  });

  final List<ContentItem> items;
  final Plugin? active;
  final PluginManager manager;
  final AppState state;
  final String? moduleId;
  final void Function(ContentItem) onOpen;
  final void Function(ContentItem) onSave;
  final VoidCallback onOpenSourcePicker;

  @override
  State<_Hero> createState() => _HeroState();
}

class _HeroState extends State<_Hero> {
  final PageController _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _kind() {
    // Derive from module contentType via AppState.
    if (widget.moduleId == null) return 'Movies & TV';
    for (final m in widget.state.installed) {
      if (m.moduleId == widget.moduleId) {
        final c = m.contentType.toLowerCase();
        if (c == 'anime') return 'Anime';
        if (c == 'image') return 'Comics';
        return 'Movies & TV';
      }
    }
    return 'Movies & TV';
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final height = MediaQuery.sizeOf(context).height * 0.6;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            controller: _controller,
            itemCount: items.length,
            onPageChanged: (v) => setState(() => _index = v),
            itemBuilder: (context, i) {
              final item = items[i];
              final image = item.backdrop ?? item.poster;
              final saved = widget.moduleId != null &&
                  widget.state.isSaved(widget.moduleId!, item.id);
              return Stack(
                fit: StackFit.expand,
                children: [
                  if (image != null && image.isNotEmpty)
                    Image.network(
                      image,
                      fit: BoxFit.cover,
                      cacheWidth: 1080,
                      errorBuilder: (_, __, ___) =>
                          Container(color: const Color(0xFF1C1E27)),
                    )
                  else
                    Container(color: const Color(0xFF1C1E27)),
                  Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0x66000000),
                          Color(0xCC000000),
                          Color(0xFF0B0C10),
                        ],
                        stops: [0.0, 0.6, 1.0],
                      ),
                    ),
                  ),
                  // Top-left play button
                  Positioned(
                    top: 12,
                    left: 12,
                    child: Material(
                      color: Colors.black45,
                      shape: const CircleBorder(),
                      child: IconButton(
                        icon: const Icon(Icons.play_arrow, color: Colors.white),
                        onPressed: () => widget.onOpen(item),
                      ),
                    ),
                  ),
                  // Top-centre source pill
                  Positioned(
                    top: 12,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: GestureDetector(
                        onTap: widget.onOpenSourcePicker,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.black45,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                widget.active?.icon ?? Icons.extension,
                                size: 16,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '${widget.active?.name ?? 'Module'} (${_kind()})',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(Icons.keyboard_arrow_down,
                                  size: 16, color: Colors.white),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Title, chips, description, buttons
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 16,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          item.year != null
                              ? '${item.title} (${item.year})'
                              : item.title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (item.genres.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 32,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              shrinkWrap: true,
                              itemCount: item.genres.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(width: 6),
                              itemBuilder: (context, g) {
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: Colors.black45,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                        color: Colors.white54, width: 1),
                                  ),
                                  child: Text(
                                    item.genres[g],
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                        if (item.subtitle != null &&
                            item.subtitle!.trim().isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            item.subtitle!,
                            textAlign: TextAlign.center,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            FilledButton.icon(
                              onPressed: () => widget.onOpen(item),
                              icon: const Icon(Icons.play_arrow),
                              label: const Text('Watch'),
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.white,
                                foregroundColor: Colors.black,
                                shape: const StadiumBorder(),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Material(
                              color: Colors.black45,
                              shape: const CircleBorder(),
                              child: IconButton(
                                icon: Icon(
                                  saved
                                      ? Icons.bookmark
                                      : Icons.bookmark_border,
                                  color: Colors.white,
                                ),
                                onPressed: () => widget.onSave(item),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
          if (items.length > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 4,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < items.length; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      height: 6,
                      width: i == _index ? 18 : 6,
                      decoration: BoxDecoration(
                        color: i == _index
                            ? const Color(0xFFFF8C00)
                            : Colors.white38,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _TopTenRow extends StatelessWidget {
  const _TopTenRow({
    required this.items,
    required this.onItemTap,
    required this.isSaved,
    required this.onSave,
  });

  final List<ContentItem> items;
  final void Function(ContentItem) onItemTap;
  final bool Function(ContentItem) isSaved;
  final void Function(ContentItem) onSave;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 20,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF8C00),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                const Text(
                  'Top 10 Today',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 260,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final item = items[index];
                final saved = isSaved(item);
                final number = index + 1;
                return SizedBox(
                  width: 120,
                  child: GestureDetector(
                    onTap: () => onItemTap(item),
                    child: Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: AspectRatio(
                            aspectRatio: 2 / 3,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (item.poster != null &&
                                    item.poster!.isNotEmpty)
                                  Image.network(
                                    item.poster!,
                                    fit: BoxFit.cover,
                                    cacheWidth: 360,
                                    errorBuilder: (_, __, ___) =>
                                        Container(
                                          color: const Color(0xFF1C1E27),
                                        ),
                                  )
                                else
                                  Container(
                                    color: const Color(0xFF1C1E27),
                                  ),
                                Container(
                                  decoration: const BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Colors.transparent,
                                        Colors.black87,
                                      ],
                                    ),
                                  ),
                                ),
                                Positioned(
                                  left: 8,
                                  right: 8,
                                  bottom: 8,
                                  child: Text(
                                    item.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                      shadows: [
                                        Shadow(
                                            blurRadius: 4,
                                            color: Colors.black),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          left: 4,
                          bottom: 4,
                          child: Text(
                            '$number',
                            style: TextStyle(
                              fontSize: 64,
                              fontWeight: FontWeight.w900,
                              foreground: Paint()
                                ..style = PaintingStyle.stroke
                                ..strokeWidth = 3
                                ..color = Colors.yellow,
                            ),
                          ),
                        ),
                        Positioned(
                          right: 6,
                          bottom: 34,
                          child: Material(
                            color: Colors.black54,
                            shape: const CircleBorder(),
                            child: IconButton(
                              tooltip: 'Add to Library',
                              iconSize: 16,
                              icon: Icon(
                                saved ? Icons.favorite : Icons.favorite_border,
                                color: saved
                                    ? const Color(0xFFFF8C00)
                                    : Colors.white,
                              ),
                              onPressed: () => onSave(item),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _SkeletonRows extends StatelessWidget {
  const _SkeletonRows();
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: List.generate(
          3,
          (_) => Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Container(
              height: 200,
              decoration: BoxDecoration(
                color: const Color(0xFF1C1E27),
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown while Continue Watching resolves the stored episode and its stream.
class _OpeningStreamDialog extends StatelessWidget {
  const _OpeningStreamDialog();

  @override
  Widget build(BuildContext context) {
    return const PopScope(
      canPop: false,
      child: Dialog(
        backgroundColor: Color(0xFF1A1B22),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 16),
              Text(
                'Finding the stream…',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
