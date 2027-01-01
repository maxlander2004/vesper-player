import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/deep_link.dart';
import '../core/db/app_database.dart';
import '../core/models.dart';
import '../core/audio/audio_language.dart';
import '../core/audio/cross_module_audio.dart';
import '../core/title_matcher.dart';
import '../core/media_helpers.dart';
import '../core/module/module_runtime.dart';
import '../core/module/network_health.dart';
import '../core/plugin/plugin_router.dart';
import '../core/plugin/stremio_quality.dart';
import 'modules_screen.dart';
import '../core/downloads/size_probe.dart';
import '../core/downloads/hls_variant_choice.dart';
import '../core/downloads/free_space.dart';
import '../core/feature_flags.dart';
import 'downloads_screen.dart';
import 'player_screen.dart';
import 'native_player_screen.dart';
import 'image_reader_screen.dart';
import '../core/format.dart';
import '../core/downloads/subtitle_helpers.dart';
import 'widgets.dart';

/// Reads the quality opt-in when an AppState provider is present; picker unit
/// tests mount the sheet without one and keep the default 480p–1080p window.
bool _showAllStremioQualities(BuildContext context) {
  try {
    return context.read<AppState>().showStremioAllQualities;
  } on Object {
    return false;
  }
}

class DetailScreen extends StatefulWidget {
  const DetailScreen({
    super.key,
    required this.module,
    required this.item,
    this.onOpenPlayer,
  });

  final InstalledModule module;
  final MediaItem item;

  /// Test seam: when set, Play hands the built player screen to this callback
  /// instead of pushing a native player route.
  final void Function(NativePlayerScreen screen)? onOpenPlayer;

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  MediaDetail? _detail;
  bool? _hasStream;
  bool _loading = true;
  bool _busy = false;
  String? _busyLabel;
  String? _error;
  String? _errorHost;
  String? _errorReason;
  List<String> _images = const <String>[];
  bool _selectionMode = false;
  final Set<String> _selectedEpisodeIds = <String>{};
  int _selectedSeason = 0;
  int _rangeIndex = 0;
  bool _overviewExpanded = false;
  String? _dragAnchorId;
  bool _externalEpisodes = false;
  String _audioValue = 'Original Audio';
  List<String> get _audioOptions => const ['Original Audio'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load({bool force = false}) async {
    if (force) {
      final host = _errorHost ?? hostFromText(_error ?? '');
      if (host != null) HostHealth.clear(host);
    }
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
      _errorHost = null;
      _errorReason = null;
    });
    final state = context.read<AppState>();
    await state.ensureSourcesLoaded();
    if (!mounted) return;
    var attempt = 0;
    while (true) {
      try {
        final runtime = await state.runtimeFor(widget.module);
        final detail = await runtime.detail(widget.item);
        List<String> images = const <String>[];
        try {
          images = await runtime.images(widget.item);
        } on Object {
          images = const <String>[];
        }
        if (!mounted) return;
        setState(() {
          _detail = detail;
          _images = images;
          _loading = false;
          _hasStream = null;
          if (detail.episodes.isNotEmpty) {
            final s = detail.episodes.first.season;
            _selectedSeason = s <= 0 ? 1 : s;
          } else {
            _selectedSeason = 1;
          }
        });
        unawaited(_checkStream());
        // Warm the first episode while the user reads the page, so Play does
        // not pay for the resolve.
        if (detail.episodes.isNotEmpty) {
          unawaited(state.resolveStreams(
            widget.module,
            widget.item,
            detail.episodes.first,
          ));
        }
        return;
      } on ModuleRuntimeException catch (error) {
        final raw = error.message;
        final host = hostFromText(raw) ?? _errorHost;
        final reason = raw.contains('HTTP 0')
            ? (host != null
                ? (HostHealth.reasonFor(host) ?? 'Cannot reach the server')
                : 'Cannot reach the server')
            : raw;
        if (host != null) HostHealth.record(host, reason);
        NetworkRequestLog.add(widget.module.name, host ?? '', reason);
        // One automatic retry for connection errors.
        if (attempt == 0 && isConnectionErrorText(reason)) {
          attempt++;
          await Future<void>.delayed(const Duration(seconds: 1));
          continue;
        }
        if (!mounted) return;
        setState(() {
          _error = raw;
          _errorHost = host;
          _errorReason = reason;
          _loading = false;
        });
        return;
      } on Object catch (error) {
        final raw = error.toString();
        final host = hostFromText(raw);
        if (!mounted) return;
        setState(() {
          _error = raw;
          _errorHost = host;
          _errorReason = raw;
          _loading = false;
        });
        return;
      }
    }
  }

  Future<void> _tryAnotherSource() async {
    final state = context.read<AppState>();
    final wanted = TitleIdentity.fromMediaItem(
      widget.item,
      type: widget.module.contentType,
    );
    final query = cleanModuleQuery(stripYearFromTitle(widget.item.title));
    final candidates = <({InstalledModule module, MediaItem item})>[];
    for (final m in state.enabledModules
        .where((m) => m.moduleId != widget.module.moduleId)) {
      try {
        final items = await state.withRuntime(m, (r) => r.search(query));
        for (final item in items) {
          final candidate = TitleIdentity.fromMediaItem(
            item,
            type: m.contentType,
          );
          if (sameTitleExact(wanted, candidate)) {
            candidates.add((module: m, item: item));
          }
        }
      } on Exception catch (error) {
        debugPrint('detail_screen: search backup module: $error');
      }
    }
    if (!mounted) return;
    if (candidates.isEmpty) {
      showSnack(context, 'No other source found for this title.');
      return;
    }
    final picked = candidates.length == 1
        ? candidates.first
        : await showModalBottomSheet<({InstalledModule module, MediaItem item})>(
            context: context,
            showDragHandle: true,
            builder: (sheetContext) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text('Choose the exact title'),
                  ),
                  for (final c in candidates)
                    ListTile(
                      title: Text(c.item.title),
                      subtitle: Text([
                        if (TitleIdentity.fromMediaItem(c.item).year != null)
                          '${TitleIdentity.fromMediaItem(c.item).year}',
                        c.module.contentType,
                        c.module.name,
                      ].join(' · ')),
                      onTap: () => Navigator.of(sheetContext).pop(c),
                    ),
                ],
              ),
            ),
          );
    if (picked == null || !mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => DetailScreen(module: picked.module, item: picked.item),
      ),
    );
  }

  Future<void> _checkConnection() async {
    final host = _errorHost;
    if (host == null || host.isEmpty) {
      showSnack(context, 'No host to diagnose.');
      return;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _ConnectionDiagnosisSheet(host: host),
    );
  }

  Future<void> _copyDetails() async {
    final text =
        'Module: ${widget.module.name}\nHost: ${_errorHost ?? ''}\nReason: ${_errorReason ?? _error ?? ''}\nDetails: ${_error ?? ''}';
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showSnack(context, 'Details copied.');
  }

  Future<void> _checkModuleUpdates() async {
    final state = context.read<AppState>();
    await state.refreshCatalogue();
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ModulesScreen()),
    );
  }

  // ---- helpers ----

  List<int> get _seasons {
    final detail = _detail;
    if (detail == null) return const [];
    final set = <int>{};
    for (final e in detail.episodes) {
      set.add(e.season <= 0 ? 1 : e.season);
    }
    final list = set.toList()..sort();
    return list.isEmpty ? const [1] : list;
  }

  List<Episode> _seasonEpisodes(int season) {
    final detail = _detail;
    if (detail == null) return const [];
    return detail.episodes
        .where((e) => (e.season <= 0 ? 1 : e.season) == season)
        .toList();
  }

  bool _hasRanges(List<Episode> eps) => eps.length > 50;

  List<Episode> _visibleEpisodes(MediaDetail detail) {
    final seasonEps = _seasonEpisodes(_selectedSeason);
    if (!_hasRanges(seasonEps)) return seasonEps;
    final start = _rangeIndex * 50;
    final end = (start + 50).clamp(0, seasonEps.length);
    if (start >= seasonEps.length) return const [];
    return seasonEps.sublist(start, end);
  }

  List<String> _rangeLabels(List<Episode> eps) {
    if (eps.length <= 50) return const [];
    final count = (eps.length / 50).ceil();
    final labels = <String>[];
    for (var i = 0; i < count; i++) {
      final s = i * 50 + 1;
      final e = ((i + 1) * 50).clamp(0, eps.length);
      labels.add('$s-$e');
    }
    return labels;
  }

  DownloadEntry? _downloadEntryFor(Episode episode) {
    final state = context.read<AppState>();
    for (final e in state.downloadList) {
      if (e.episodeId.isNotEmpty && e.episodeId == episode.id &&
          e.itemId == widget.item.id) {
        return e;
      }
    }
    for (final e in state.downloadList) {
      if (e.episodeId.isEmpty &&
          e.itemId == widget.item.id &&
          e.moduleId == widget.module.moduleId) {
        return e;
      }
    }
    final key = '${widget.module.moduleId}:${widget.item.id}:${episode.id}';
    for (final e in state.downloadList) {
      if (e.key == key || e.key.startsWith('$key')) return e;
    }
    return null;
  }

  bool _isUnavailable(Episode episode) {
    final e = _downloadEntryFor(episode);
    if (e == null) return false;
    return e.status == 'done' ||
        e.status == 'queued' ||
        e.status == 'preparing' ||
        e.status == 'running' ||
        e.status == 'paused';
  }

  Future<void> _checkStream() async {
    final detail = _detail;
    if (detail == null) return;
    final state = context.read<AppState>();
    bool ok;
    if (isAccountGatedName(widget.module.name, id: widget.module.moduleId)) {
      ok = false;
    } else {
      try {
        final sources = await state
            .resolveStreams(widget.module, widget.item, null)
            .timeout(const Duration(seconds: 6));
        ok = sources.isNotEmpty &&
            !sources.any(streamSourceNeedsAccount);
      } on TimeoutException {
        // A slow source is not a failed source: leave the answer unknown so
        // the title stays usable.
        if (!mounted) return;
        setState(() => _hasStream = null);
        return;
      } catch (_) {
        if (!mounted) return;
        setState(() => _hasStream = null);
        return;
      }
    }
    if (!mounted) return;
    setState(() => _hasStream = ok);
  }

  String _episodeCountText(int count) =>
      count == 1 ? '1 episode' : '$count episodes';

  /// A module may report a movie as a series with one episode. Keep it a
  /// movie in that case and show its real runtime instead of "1 episode".
  bool _isMovieDetail(MediaDetail detail) {
    final isByType = widget.module.contentType.toLowerCase() == 'movie' ||
        (_payloadType(detail.item)?.toLowerCase() == 'movie');
    // If the module returned episodes, it's a series regardless of type.
    final hasEpisodes = detail.episodes.isNotEmpty;
    // Only treat as movie if type says movie AND no episodes returned.
    return isByType && !hasEpisodes;
}

  String _detailCountText(MediaDetail detail) {
    final isMovie = widget.module.contentType.toLowerCase() == 'movie' ||
        (_payloadType(detail.item)?.toLowerCase() == 'movie');
    if (isMovie && detail.episodes.length <= 1) {
      final label = movieRuntimeLabel(_payloadMap(detail.item));
      if (label != null && label.isNotEmpty) return label;
      return 'film';
    }
    if (detail.episodes.isEmpty) return 'film';
    return _episodeCountText(detail.episodes.length);
  }

  String _episodeNumberLabel(Episode episode, int fallback) {
    if (episode.number > 0) return '${episode.number}';
    return '$fallback';
  }

  String _displayTitle(Episode episode, int fallbackNumber) {
    var t = episode.title.trim();
    final code = RegExp(r'^S\d+E\d+$', caseSensitive: false).hasMatch(t) ||
        t == episode.label;
    final generic = code ||
        t.isEmpty ||
        RegExp(r'season\s*\d+\s*$', caseSensitive: false).hasMatch(t) ||
        t.toLowerCase() == widget.item.title.trim().toLowerCase();
    if (generic) {
      return 'Episode ${episode.number > 0 ? episode.number : fallbackNumber}';
    }
    return t;
  }

  DownloadEntry? _entryFor(Episode episode) {
    final state = context.read<AppState>();
    // Match by the fields the download service actually persists, so a row
    // found here is the same row the Downloads tab and the notification use.
    // Variant/dub suffixes on the key no longer hide the running download.
    for (final e in state.downloadList) {
      if (e.episodeId.isNotEmpty && e.episodeId == episode.id &&
          e.itemId == widget.item.id &&
          (e.moduleId == widget.module.moduleId ||
              e.moduleId == (e.chosenPluginId ?? e.moduleId))) {
        return e;
      }
    }
    // Movies reported as a single episode often store an empty episode id.
    for (final e in state.downloadList) {
      if (e.episodeId.isEmpty &&
          e.itemId == widget.item.id &&
          e.moduleId == widget.module.moduleId) {
        return e;
      }
    }
    final key = '${widget.module.moduleId}:${widget.item.id}:${episode.id}';
    for (final e in state.downloadList) {
      if (e.key == key || e.key.startsWith('$key')) return e;
    }
    return null;
  }

  /// Live download state for one episode row.
  String _episodeStatus(DownloadEntry? entry) {
    if (entry == null) return 'Not downloaded';
    final percent =
        entry.bytesTotal > 0 ? ' ${(entry.progress * 100).round()}%' : '';
    switch (entry.status) {
      case 'done':
        return 'Downloaded';
      case 'queued':
        return 'Queued';
      case 'preparing':
        return 'Starting…';
      case 'running':
        return 'Downloading$percent';
      case 'paused':
        return 'Paused$percent';
      case 'failed':
        return 'Download failed · tap to retry';
      case 'canceled':
        return 'Not downloaded';
    }
    return 'Not downloaded';
  }

  // ---- play/download (unchanged logic) ----

  /// Resolves through the shared cache: a Play followed by a Download (or a
  /// warm-up) reuses one module answer instead of asking twice.
  ///
  /// When the primary plugin exposes at most one distinct quality, aggregate
  /// streams from up to two other installed copies of the same plugin (same
  /// family) so the source sheet can offer every quality the title has.
  Future<List<StreamSource>> _sourcesWithRetry(
    MediaItem item,
    Episode? episode,
  ) async {
    final state = context.read<AppState>();
    await state.ensureSourcesLoaded();
    var primary = await state
        .resolveStreams(widget.module, item, episode)
        .timeout(const Duration(seconds: 120),
            onTimeout: () => const <StreamSource>[]);
    primary = primary.where((s) => !isUnplayableLink(s.url)).toList(growable: false);
    final distinctQualities = primary
        .map((s) => s.quality.trim().toLowerCase())
        .where((q) => q.isNotEmpty)
        .toSet();
    if (distinctQualities.length > 1) return primary;
    // Candidate modules: same family, enabled, not the current one.
    final candidates = state.installed
        .where((m) =>
            m.enabled &&
            m.moduleId != widget.module.moduleId &&
            (m.familyId.isNotEmpty
                ? m.familyId == widget.module.familyId
                : m.name == widget.module.name))
        .take(2)
        .toList(growable: false);
    if (candidates.isEmpty) return primary;
    final aggregated = List<StreamSource>.from(primary);
    final seen = aggregated.map((s) => s.url).toSet();
    for (final mod in candidates) {
      try {
        final extra = await state
            .resolveStreams(mod, item, episode)
            .timeout(const Duration(seconds: 8));
        for (final s in extra) {
          if (seen.add(s.url)) aggregated.add(s);
        }
      } on Exception catch (error) { debugPrint('detail_screen: resolve backup streams: $error');
        // Ignore a failing backup copy; the primary answer still stands.
      }
    }
    return aggregated;
  }

  Future<void> _play(Episode? episode) async {
    final state = context.read<AppState>();
    setState(() {
      _busy = true;
      _busyLabel = 'Finding the stream…';
    });
    if (isAccountGatedName(widget.module.name, id: widget.module.moduleId)) {
      setState(() => _busy = false);
      showSnack(context, accountGatedMessage(widget.module.name));
      return;
    }
    try {
      var playModule = widget.module;
      var playItem = widget.item;
      String? routedLabel;
      String? routedReason;
      RoutedSources? routed;
      final isMovie = _detail != null && _isMovieDetail(_detail!);
      Episode? playEpisode = isMovie ? null : episode;
      var stillTimer = Timer(const Duration(seconds: 12), () {
        if (mounted && _busy) setState(() => _busyLabel = 'Still trying…');
      });
      List<StreamSource> rawSources;
      try {
        rawSources = await _sourcesWithRetry(widget.item, episode).timeout(
          const Duration(seconds: 130),
          onTimeout: () => const <StreamSource>[],
        );
      } finally {
        stillTimer.cancel();
      }
      // The active plugin produced nothing: try the backup plugins in the
      // user's priority order and say which one answered.
      if (kPlaybackRoutingV2 &&
          rawSources.isEmpty &&
          state.backupPlugins &&
          mounted) {
        routed = await state.router.routeSources(
          _detail?.title ?? widget.item.title,
          episodeNumber: episode?.number,
          seasonNumber: episode?.season,
          year: _detail?.year ?? _yearFromPayload(widget.item),
          type: widget.module.contentType,
          scope: state.downloadPluginScope,
        );
        if (routed != null && routed.sources.isNotEmpty) {
          rawSources = routed.sources;
          playModule = routed.module;
          playItem = routed.item;
          if (routed.episode != null) playEpisode = routed.episode;
          if (routed.usedFallback) {
            routedLabel = routed.label;
            routedReason = routed.primaryReason;
          }
        }
      }
      if (!mounted) return;
      setState(() => _busy = false);
      // Stream guard: refuse a stream whose title does not match the opened
      // title (e.g. a backup module that returned a different film). Throw
      // the stream away and fall through to the no-stream message instead of
      // ever sending the wrong movie to the player.
      if (routed != null &&
          playItem.id != widget.item.id &&
          !streamTitlesMatch(
            widget.item.title,
            playItem.title,
            openedYear: _detail?.year ?? _yearFromPayload(widget.item),
            streamYear: _yearFromPayload(playItem),
            openedType: widget.module.contentType,
            streamType: routed.module.contentType,
          )) {
        rawSources = const <StreamSource>[];
      }
      if (rawSources.any(streamSourceNeedsAccount)) {
        final moduleName = moduleDisplayName(
          widget.module.name,
          version: widget.module.version,
        );
        showSnack(context, accountGatedMessage(moduleName));
        return;
      }
      if (rawSources.isEmpty) {
        final detailTitle = _detail?.title ?? widget.item.title;
        final moduleName = moduleDisplayName(
          widget.module.name,
          version: widget.module.version,
        );
        showSnack(
          context,
          noStreamMessage(
            moduleName,
            detailTitle,
            season: episode?.season,
            episode: episode?.number,
          ),
        );
        return;
      }
      final sources = List<StreamSource>.from(rawSources)
        ..sort((a, b) {
          final aFailed =
              state.failedPlaybackHosts.contains(Uri.tryParse(a.url)?.host);
          final bFailed =
              state.failedPlaybackHosts.contains(Uri.tryParse(b.url)?.host);
          if (aFailed != bFailed) return aFailed ? 1 : -1;
          if (state.dataSaver) {
            final qa =
                int.tryParse(a.quality.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
            final qb =
                int.tryParse(b.quality.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
            if (qa != qb) return qa.compareTo(qb); // lower first
          }
          return 0;
        });
      StreamSource? chosen;
      if (state.askSourceBeforePlay) {
        chosen =
            (await _pickSource(
              sources,
              episodeLabel: episode?.title,
            ))?.source;
      } else {
        // Parallel probe: pick first passing candidate, up to 4 at a time.
        chosen = await _resolveWinner(sources);
      }
      if (chosen == null || !mounted) return;
      final picked = chosen;
      final epIndex =
          episode == null ? 0 : (_detail?.episodes.indexOf(episode) ?? 0);
      if (routedLabel != null && mounted) {
        showSnack(
          context,
          'Playing from $routedLabel (plugin failed: $routedReason)',
        );
      }
      final player = NativePlayerScreen(
        module: playModule,
        item: playItem,
        episode: playEpisode,
        source: picked,
        sources: sources,
        sourceIndex: sources.indexOf(picked),
        episodes: (isMovie || playModule.moduleId != widget.module.moduleId)
            ? null
            : _detail?.episodes,
        episodeIndex:
            playModule.moduleId == widget.module.moduleId ? epIndex : null,
      );
      if (widget.onOpenPlayer != null) {
        widget.onOpenPlayer!(player);
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => player),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showSnack(context, error.toString());
    }
  }

  Future<ProbeResult> _probeSource(StreamSource source, {String? episodeId}) {
    final label = [source.quality, source.serverName]
        .where((s) => s != null && s.toString().trim().isNotEmpty)
        .join(' ');
    return SourceInfoService.instance.info(SourceProbeRequest(
      url: source.url,
      headers: source.headers,
      isHls: source.isHls,
      label: label,
      quality: source.quality,
      pluginId: widget.module.moduleId,
      pageUrl: widget.item.id,
      episodeId: episodeId,
      audio: source.audio,
    ));
  }

  Future<StreamSource?> _resolveWinner(List<StreamSource> sources) async {
    if (sources.isEmpty) return null;
    // Test up to 4 at a time, best-ranked first.
    final candidates = sources.take(8).toList();
    final results = <StreamSource, ProbeResult>{};
    // Process in chunks of 4.
    for (var i = 0; i < candidates.length; i += 4) {
      final chunk = candidates.sublist(i, (i + 4).clamp(0, candidates.length));
      final probed = await Future.wait(chunk.map((s) async {
        try {
          final r = await _probeSource(s);
          return (s, r);
        } on Exception catch (error) { debugPrint('detail_screen: probe source: $error');
          return (s, null);
        }
      }));
      for (final (s, r) in probed) {
        if (r != null) results[s] = r;
      }
      // First server that really answers with media wins.
      for (final s in chunk) {
        final r = results[s];
        if (r != null && r.ok) {
          return s;
        }
      }
    }
    // Fall back to first source if none passed.
    return sources.first;
  }

  Future<List<StreamSource>> _expandSources(List<StreamSource> sources) async {
    final allowAllHls = _showAllStremioQualities(context);
    final expanded = <StreamSource>[];
    for (final source in sources) {
      if (!source.isHls) {
        expanded.add(source);
        continue;
      }
      // Fetch master playlist to list REAL variants.
      try {
        final dio = Dio();
        final resp = await dio.get<String>(
          source.url,
          options: Options(
            responseType: ResponseType.plain,
            headers: source.headers,
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        final text = resp.data ?? '';
        if (text.contains('#EXT-X-STREAM-INF')) {
          final allVariants = parseHlsVariants(text);
          final allowedVariants = allVariants
              .where((v) =>
                  isQualityAllowed(v.height, allowOutOfRange: allowAllHls))
              .toList(growable: false);
          final variants =
              allowedVariants.isEmpty ? allVariants : allowedVariants;
          final base = resp.realUri.toString();
          if (variants.isNotEmpty) {
            for (final v in variants) {
              final resolved = _resolveUrl(base, v.uri);
              expanded.add(StreamSource(
                url: resolved,
                type: source.type,
                quality: v.qualityLabel,
                headers: source.headers,
                subtitles: source.subtitles,
                streamType: source.streamType,
                contentType: source.contentType,
                serverName: source.serverName,
                language: source.language,
                requiresHeaders: source.requiresHeaders,
                audio: source.audio,
              ));
            }
            continue;
          }
        }
        // Single media playlist: one row.
        expanded.add(source);
      } on Exception catch (error) { debugPrint('detail_screen: expand HLS variants: $error');
        expanded.add(source);
      }
    }
    return expanded;
  }

  String _resolveUrl(String base, String reference) {
    if (reference.startsWith('http://') || reference.startsWith('https://')) {
      return reference;
    }
    return Uri.parse(base).resolve(reference).toString();
  }

  /// Opens the source sheet. With [kDownloadStartV2] every row's probe is
  /// created once and starts immediately, so scrolling or rebuilding never
  /// restarts it and no row can spin forever.
  Future<_SourceChoice?> _pickSource(
    List<StreamSource> sources, {
    int maxBytes = 0,
    String? episodeLabel,
    String? episodeId,
    DownloadMatchInfo? matchInfo,
  }) async {
    if (sources.isEmpty) return null;
    if (!kDownloadStartV2) {
      final legacy = await _pickSourceLegacy(sources, maxBytes: maxBytes);
      return legacy == null ? null : _SourceChoice(source: legacy);
    }
    final state = context.read<AppState>();
    return showModalBottomSheet<_SourceChoice>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SourcePickerSheet(
        sources: sources,
        pluginId: widget.module.moduleId,
        defaultQuality: state.defaultQuality,
        pageUrl: widget.item.id,
        episodeId: episodeId,
        episodeLabel: episodeLabel,
        autoPopSingleQuality: false,
        matchInfo: matchInfo,
      ),
    );
  }

  Future<StreamSource?> _pickSourceLegacy(
    List<StreamSource> sources, {
    int maxBytes = 0,
  }) async {
    final expanded = await _expandSources(sources);
    if (!mounted) return null;
    return showModalBottomSheet<StreamSource>(
      context: context,
      showDragHandle: true,
      builder: (context) => ListView.builder(
        shrinkWrap: true,
        itemCount: expanded.length,
        itemBuilder: (context, index) {
          final source = expanded[index];
          return FutureBuilder<ProbeResult>(
            future: _probeSource(source),
            builder: (context, snapshot) {
              final probe = snapshot.data;
              final loading = snapshot.connectionState != ConnectionState.done;
              final total = probe?.total ?? 0;
              String sizeText;
              if (loading) {
                sizeText = '…';
              } else if (total <= 0) {
                sizeText = source.isHls
                    ? 'Size unavailable - ${probe?.source ?? 'unknown'}'
                    : 'Unknown size';
              } else {
                sizeText =
                    '${probe!.isEstimate ? '~' : ''}${formatBytes(total)}';
              }
              final showTryAnyway = !loading && total <= 0;
              return ListTile(
                leading: loading
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: const VesperLoader(size: 24),
                      )
                    : Icon(
                        source.isHls ? Icons.hd_outlined : Icons.movie_outlined,
                      ),
                title: Text(
                  '${source.quality.isEmpty ? 'auto' : source.quality}  ·  $sizeText',
                ),
                subtitle: Text(
                  (source.serverName != null && source.serverName!.isNotEmpty)
                      ? source.serverName!
                      : (source.isHls ? 'HLS stream' : 'Direct file'),
                ),
                trailing: showTryAnyway
                    ? TextButton(
                        onPressed: () => Navigator.of(context).pop(source),
                        child: const Text('Try anyway'),
                      )
                    : null,
                onTap: () => Navigator.of(context).pop(source),
              );
            },
          );
        },
      ),
    );
  }

  /// Confirms there is room for a download before it is queued. An unknown
  /// size is never blocked silently: the user sees the free space and chooses.
  Future<bool> _confirmSpace(int estimatedBytes) async {
    final state = context.read<AppState>();
    int? free;
    try {
      final root = await state.downloads.downloadRoot();
      free = await freeBytesOn(root.path);
    } on Object {
      free = null;
    }
    final freeText =
        free == null ? 'free space unknown' : '${formatBytes(free)} free';
    if (estimatedBytes > 0 && free != null && estimatedBytes <= free) {
      return true;
    }
    if (!mounted) return false;
    final title =
        estimatedBytes <= 0 ? 'Size unknown' : 'Not enough free space';
    final body = estimatedBytes <= 0
        ? 'Size unknown. $freeText. Continue?'
        : 'This download may need about ${formatBytes(estimatedBytes)}, but '
            'only $freeText. Continue?';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _downloadEpisode(Episode episode) async {
    final state = context.read<AppState>();
    final key = '${widget.module.moduleId}:${widget.item.id}:${episode.id}';
    DownloadEntry? existing;
    for (final e in state.downloadList) {
      if (e.key == key) {
        existing = e;
        break;
      }
    }
    if (existing != null &&
        (existing.status == 'queued' ||
            existing.status == 'preparing' ||
            existing.status == 'running' ||
            existing.status == 'paused' ||
            existing.status == 'done')) {
      if (!mounted) return;
      final msg = existing.status == 'done'
          ? 'Already downloaded'
          : 'Already in your downloads';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          action: SnackBarAction(
            label: 'View',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                    builder: (_) => const DownloadsScreen()),
              );
            },
          ),
        ),
      );
      return;
    }
    if (!await state.ensureDownloadLocation(context) || !mounted) return;
    setState(() {
      _busy = true;
      _busyLabel = 'Preparing download…';
    });
    try {
      await state.ensureSourcesLoaded();
      var sources = await _sourcesWithRetry(widget.item, episode);
      String? chosenPluginId;
      MediaItem queueItem = widget.item;
      String? routedLabel;
      String? routedReason;
      RoutedSources? routed;
      // Primary produced nothing: ask the backup plugins for the same title.
      if (sources.isEmpty && state.backupPlugins) {
        routed = await state.router.routeSources(
          _detail?.title ?? widget.item.title,
          episodeNumber: episode.number,
          seasonNumber: episode.season,
          year: _detail?.year ?? _yearFromPayload(widget.item),
          type: widget.module.contentType,
          scope: state.downloadPluginScope,
        );
        if (routed != null && routed.sources.isNotEmpty) {
          sources = routed.sources;
          chosenPluginId = routed.module.moduleId;
          queueItem = routed.item;
          if (routed.usedFallback) {
            routedLabel = routed.label;
            routedReason = routed.primaryReason;
          }
        }
      }
      if (!mounted) return;
      setState(() => _busy = false);
      if (sources.isEmpty) {
        final detailTitle = _detail?.title ?? widget.item.title;
        final moduleName = moduleDisplayName(
          widget.module.name,
          version: widget.module.version,
        );
        showSnack(
          context,
          noStreamMessage(
            moduleName,
            detailTitle,
            season: episode?.season,
            episode: episode?.number,
          ),
        );
        return;
      }
      final detailTitle = _detail?.title ?? widget.item.title;
      // Stream guard: refuse a download whose source title differs from the
      // opened title.
      if (routed != null &&
          queueItem.id != widget.item.id &&
          !streamTitlesMatch(
            detailTitle,
            queueItem.title,
            openedYear: _detail?.year ?? _yearFromPayload(widget.item),
            streamYear: _yearFromPayload(queueItem),
            openedType: widget.module.contentType,
            streamType: routed.module.contentType,
          )) {
        final moduleName = moduleDisplayName(
          routed.module.name,
          version: routed.module.version,
        );
        showSnack(
          context,
          wrongTitleMessage(moduleName, queueItem.title),
        );
        return;
      }
      final detailYear = _detail?.year ?? _yearFromPayload(widget.item);
      final detailType = widget.module.contentType;
      final detailRuntime = runtimeMinutesFromPayload(
        _payloadMap(widget.item),
      );
      final sourceTitle = queueItem.title;
      final sourceYear = _yearFromPayload(queueItem);
      final sourceType = _payloadType(queueItem);
      final sourceRuntime = runtimeMinutesFromPayload(_payloadMap(queueItem));
      final matchInfo = DownloadMatchInfo(
        detailTitle: detailTitle,
        detailYear: detailYear,
        detailType: detailType,
        detailRuntimeMinutes: detailRuntime,
        sourceTitle: sourceTitle,
        sourceYear: sourceYear,
        sourceType: sourceType,
        sourceRuntimeMinutes: sourceRuntime,
        sourceLabel: routedLabel,
      );
      _SourceChoice? choice;
      choice = await _pickSource(
        sources,
        episodeLabel: episode.title,
        episodeId: episode.id,
        matchInfo: matchInfo,
      );
      if (choice == null || !mounted) return;
      final reason = choice.variant?.reason ?? '';
      if (reason.isNotEmpty) {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Quality not available'),
            content: Text('$reason\n\nDownload the closest available quality instead?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Download'),
              ),
            ],
          ),
        );
        if (proceed != true || !mounted) return;
      }
      if (!await _confirmSpace(choice.probe?.total ?? 0) || !mounted) return;
      // Decide whether this source needs an extra English audio track.
      final defaultLang = state.preferredAudioLang.isEmpty ? 'en' : state.preferredAudioLang;
      String? originalLang;
      final payload = _payloadMap(queueItem);
      for (final key in const ['original_language', 'originalLanguage', 'language']) {
        final v = payload[key]?.toString().trim();
        if (v != null && v.isNotEmpty) {
          originalLang = v;
          break;
        }
      }
      if ((originalLang == null || originalLang.isEmpty) &&
          (choice.source.audio.toLowerCase() == 'sub') &&
          (choice.source.language ?? '').trim().isNotEmpty) {
        originalLang = choice.source.language;
      }
      String? extraAudioUrl;
      if (shouldOfferExtraAudio(
        streamLanguage: choice.source.language,
        originalLanguage: originalLang,
        defaultLanguage: defaultLang,
        audio: choice.source.audio,
      )) {
        final titleKey = _detail?.title ?? widget.item.title;
        var answer = await state.audioChoiceForTitle(titleKey);
        if (answer == null) {
          if (!mounted) return;
          final langName = choice.source.language?.trim().isNotEmpty == true
              ? choice.source.language!.trim()
              : 'this source';
          final add = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text('This source is $langName only. Add English audio?'),
              content: const Text('This uses extra data.'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('No thanks'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text('Add'),
                ),
              ],
            ),
          );
          answer = (add == true) ? 'yes' : 'no';
          await state.setAudioChoice(titleKey, answer);
        }
        if (answer == 'yes') {
          final found = await CrossModuleAudioService(state).findSource(
            currentModule: widget.module,
            item: queueItem,
            episode: episode,
            currentSource: choice.source,
            targetLanguage: defaultLang,
          );
          if (found != null) {
            extraAudioUrl = found.url;
          } else {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('No English audio found for this title.'),
                ),
              );
            }
          }
        }
      }
      // Block DRM sources before queueing: no job should be created for a
      // locked stream.
      final probe = await SourceInfoService.instance.info(
        SourceProbeRequest(
          url: choice.source.url,
          headers: choice.source.headers,
          isHls: choice.source.isHls,
          label: choice.source.quality,
          quality: choice.source.quality,
          pluginId: widget.module.moduleId,
          pageUrl: widget.item.id,
          episodeId: episode.id,
          audio: choice.source.audio,
        ),
      );
      if (probe.drm) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('This source is DRM locked and cannot be downloaded.'),
            ),
          );
        }
        return;
      }
      await state.queueDownload(
        moduleId: chosenPluginId ?? widget.module.moduleId,
        itemId: '${queueItem.id}:${episode.id}${choice.source.isDub ? ':dub' : ''}',
        libraryItemId: queueItem.id,
        episodeId: episode.id,
        season: episode.season,
        episodeNumber: episode.number,
        audio: choice.source.audio,
        title: '${_detail?.title ?? widget.item.title} - ${episode.title}${choice.source.isDub ? ' · Dub' : ''}',
        source: choice.source,
        poster: _detail?.backdrop ?? widget.item.poster,
        payload: jsonEncode(queueItem.toJson()),
        probe: choice.probe,
        altSources: choice.alternates,
        chosenPluginId: chosenPluginId,
        quality: choice.variant?.label ?? choice.source.quality,
        variantUri: choice.variant?.uri,
        variantHeight: choice.variant?.height,
        variantBandwidth: choice.variant?.bandwidth,
        variantReason: choice.variant?.reason,
        audioUri: extraAudioUrl ?? choice.audioUri,
      );
      if (routedLabel != null && mounted) {
        showSnack(
          context,
          'Playing from $routedLabel (primary failed: $routedReason)',
        );
      }
      if (!mounted) return;
      showSnack(context, 'Queued ${episode.title}.');
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showSnack(context, shortDownloadReason(error));
    }
  }

  Map<String, dynamic> _payloadMap(MediaItem item) {
    if (item.payload.isEmpty) return const <String, dynamic>{};
    return Map<String, dynamic>.from(item.payload);
  }

  int? _yearFromPayload(MediaItem item) {
    final payload = _payloadMap(item);
    for (final key in const ['year', 'releaseDate', 'release_date']) {
      final value = payload[key]?.toString() ?? '';
      final match = RegExp(r'(19|20)\d{2}').firstMatch(value);
      if (match != null) return int.tryParse(match.group(0)!);
    }
    final subtitle = item.subtitle ?? '';
    final match = RegExp(r'(19|20)\d{2}').firstMatch(subtitle);
    return match == null ? null : int.tryParse(match.group(0)!);
  }

  String? _payloadType(MediaItem item) {
    final payload = _payloadMap(item);
    final type = (payload['type'] ?? payload['contentType'] ?? '').toString().trim();
    if (type.isNotEmpty) return type;
    return item.payload.isEmpty ? null : null;
  }

  Future<void> _downloadAll() => _downloadBulk(_detail?.episodes ?? const []);

  Future<void> _downloadSeason(int season) {
    final episodes = (_detail?.episodes ?? const <Episode>[])
        .where((e) => (e.season <= 0 ? 1 : e.season) == season)
        .toList(growable: false);
    return _downloadBulk(episodes);
  }

  Future<void> _downloadSelected() {
    final detail = _detail;
    if (detail == null) return Future.value();
    final selected = detail.episodes
        .where((e) => _selectedEpisodeIds.contains(e.id))
        .toList();
    return _downloadBulk(selected);
  }

  /// Qualities a bulk download steps through, low to high.
  static const List<int> _qualityLadder = <int>[320, 480, 720, 1080];

  /// Picks the source that matches the requested quality.
  ///
  /// Heights compare as numbers, so `320` matches `320p`. When that quality is
  /// not offered, the next quality up the ladder is taken (320 → 480 → 720 →
  /// 1080) until a source is found. A source is only skipped when the episode
  /// has no such quality at all.
  StreamSource _sourceForQuality(List<StreamSource> sources, String quality) {
    final target = quality.trim().toLowerCase();
    if (target != 'auto' && target != 'best') {
      for (final source in sources) {
        if (source.quality.trim().toLowerCase() == target) return source;
      }
      final wanted = parseRequestedHeight(quality);
      if (wanted > 0) {
        final upTheLadder = <int>[
          wanted,
          ..._qualityLadder.where((height) => height > wanted),
        ];
        for (final height in upTheLadder) {
          for (final source in sources) {
            if (parseLabelHeight(source.quality) == height) return source;
          }
        }
      }
      // Text-only labels such as "HD-720" still match, but a bitrate label
      // such as 1320kbps must not look like a 320p pick.
      for (final source in sources) {
        final label = source.quality.toLowerCase();
        if (!label.contains('kbps') && label.contains(target)) return source;
      }
    }
    for (final source in sources) {
      if (source.isHls) return source;
    }
    return sources.first;
  }

  /// Bulk downloads must fetch the variant the user picked. When an HLS master
  /// is the only source and no source names a height, list its real variants
  /// so the requested quality can be honoured.
  Future<({List<StreamSource> sources, bool expanded, bool unverified})>
      _expandForQuality(
    List<StreamSource> sources,
    String quality,
  ) async {
    final target = quality.trim().toLowerCase();
    if (target == 'auto' || target == 'best') {
      return (sources: sources, expanded: false, unverified: false);
    }
    if (sources.any((s) => parseLabelHeight(s.quality) > 0)) {
      return (sources: sources, expanded: false, unverified: false);
    }
    if (!sources.any((s) => s.isHls)) {
      // No heights and no master to expand: cannot verify the quality.
      return (sources: sources, expanded: false, unverified: true);
    }
    final expanded = await _expandSources(sources);
    final foundHeight = expanded.any((s) => parseLabelHeight(s.quality) > 0);
    if (!foundHeight) {
      // Expansion found no heights: fall back to the original sources and
      // report the episode as unverified instead of silently continuing.
      return (sources: sources, expanded: false, unverified: true);
    }
    return (sources: expanded, expanded: true, unverified: false);
  }

  Future<String?> _chooseBulkQuality(int count) async {
    final preset = context.read<AppState>().defaultQuality;
    const choices = <String>['smallest', '320', '480', '720', '1080', 'auto'];
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 2),
              child: Text(
                'Download quality',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                'One choice for all $count episodes. Episodes without that '
                'quality use the next quality up.',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 12.5),
              ),
            ),
            const SizedBox(height: 4),
            for (final q in choices)
              ListTile(
                title: Text(q == 'smallest'
                    ? 'Smallest (data saver)'
                    : (q == 'auto' ? 'Best available' : '${q}p')),
                subtitle: q == preset ? const Text('Default') : null,
                trailing: q == preset
                    ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary)
                    : null,
                onTap: () => Navigator.of(context).pop(q),
              ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }

  Future<List<(Episode, List<StreamSource>, InstalledModule, MediaItem)>>
      _resolveSourcesParallel(
    List<Episode> episodes,
    int limit,
  ) async {
    final state = context.read<AppState>();
    final results =
        List<(Episode, List<StreamSource>, InstalledModule, MediaItem)>.generate(
      episodes.length,
      (i) => (episodes[i], const <StreamSource>[], widget.module, widget.item),
    );
    if (episodes.isEmpty) return results;
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final index = next++;
        if (index >= episodes.length) return;
        final episode = episodes[index];
        var sources = await _sourcesWithRetry(widget.item, episode);
        var useModule = widget.module;
        var useItem = widget.item;
        if (sources.isEmpty && state.backupPlugins) {
          final routed = await state.router.routeSources(
            _detail?.title ?? widget.item.title,
            episodeNumber: episode.number,
            seasonNumber: episode.season,
            year: _detail?.year ?? _yearFromPayload(widget.item),
            type: widget.module.contentType,
            scope: state.downloadPluginScope,
          );
          if (routed != null && routed.sources.isNotEmpty) {
            final wanted = TitleIdentity.fromMediaItem(widget.item,
                type: widget.module.contentType);
            final got =
                TitleIdentity.fromMediaItem(routed.item, type: routed.module.contentType);
            if (sameTitleExact(wanted, got)) {
              sources = routed.sources;
              useModule = routed.module;
              useItem = routed.item;
            }
          }
        }
        results[index] = (episode, sources, useModule, useItem);
      }
    }

    await Future.wait(List<Future<void>>.generate(
      limit.clamp(1, episodes.length),
      (_) => worker(),
    ));
    return results;
  }

  /// One or two sources to queue for an episode: the original audio, the
  /// English dub, or both (two rows, one suffix each). Falls back to whatever
  /// the plugin returned when the requested version is not offered.
  List<({StreamSource source, String titleSuffix, String keySuffix})>
      _audioVariants(List<StreamSource> sources, String quality, String mode) {
    if (!kDownloadAudioV2 || sources.isEmpty) {
      return [
        (
          source: _sourceForQuality(sources, quality),
          titleSuffix: '',
          keySuffix: ''
        ),
      ];
    }
    final dub = sources.where((s) => s.audio == 'dub').toList();
    final original = sources.where((s) => s.audio != 'dub').toList();
    final originalSource =
        _sourceForQuality(original.isEmpty ? sources : original, quality);
    final dubSource = dub.isEmpty ? null : _sourceForQuality(dub, quality);
    switch (mode) {
      case 'dub':
        return [
          (
            source: dubSource ?? originalSource,
            titleSuffix: '',
            keySuffix: '',
          ),
        ];
      case 'both':
        if (dubSource == null) {
          return [
            (source: originalSource, titleSuffix: '', keySuffix: ''),
          ];
        }
        return [
          (
            source: originalSource,
            titleSuffix: ' · Original',
            keySuffix: '',
          ),
          (source: dubSource, titleSuffix: ' · Dub', keySuffix: ':dub'),
        ];
      default:
        return [
          (source: originalSource, titleSuffix: '', keySuffix: ''),
        ];
    }
  }

  Future<void> _downloadBulk(List<Episode> episodes) async {
    final detail = _detail;
    final state = context.read<AppState>();
    if (detail == null || episodes.isEmpty) return;
    if (!await state.ensureDownloadLocation(context) || !mounted) return;

    final quality = await _chooseBulkQuality(episodes.length);
    if (quality == null || !mounted) return;
    await state.setSetting('defaultQuality', quality);
    if (!mounted) return;
    if (!await _confirmSpace(0) || !mounted) return;

    setState(() {
      _busy = true;
      _busyLabel = 'Preparing downloads…';
    });
    var queued = 0;
    var skipped = 0;
    var already = 0;
    try {
      // Skip rows already in the queue, then resolve the rest in parallel (four
      // at a time). Nothing is probed here: sources are inserted immediately and
      // the pump prepares each one, respecting the concurrency setting.
      final pending = <Episode>[];
      for (final episode in episodes) {
        final key = '${widget.module.moduleId}:${widget.item.id}:${episode.id}';
        final exists = state.downloadList.any((e) =>
            e.key == key &&
            (e.status == 'queued' ||
                e.status == 'running' ||
                e.status == 'preparing' ||
                e.status == 'paused' ||
                e.status == 'done'));
        if (exists) {
          already++;
        } else {
          pending.add(episode);
        }
      }
      final resolved = await _resolveSourcesParallel(
        pending,
        kDownloadStartV2 ? 4 : 1,
      );
      final wantedHeight = parseRequestedHeight(quality);
      var switched = 0;
      var unverified = 0;
      for (final (episode, rawSources, sourceModule, sourceItem) in resolved) {
        if (rawSources.isEmpty) {
          skipped++;
          continue;
        }
        final expansion = await _expandForQuality(rawSources, quality);
        final sources = expansion.sources;
        var episodeUnverified = expansion.unverified;
        for (final variant
            in _audioVariants(sources, quality, state.downloadAudio)) {
          final chosen = variant.source;
          final chosenHeight = parseLabelHeight(chosen.quality);
          // Retries must not swap in a bigger file than the one asked for.
          final alternates = sources
              .where((s) => s.url != chosen.url)
              .where((s) =>
                  chosenHeight <= 0 ||
                  (parseLabelHeight(s.quality) > 0 &&
                      parseLabelHeight(s.quality) <= chosenHeight))
              .take(5)
              .toList(growable: false);
          if (wantedHeight > 0 &&
              chosenHeight > 0 &&
              chosenHeight != wantedHeight) {
            switched++;
          }
          if (chosenHeight <= 0) episodeUnverified = true;
          try {
            await state.queueDownload(
              moduleId: sourceModule.moduleId,
              itemId: '${sourceItem.id}:${episode.id}${variant.keySuffix}',
              libraryItemId: sourceItem.id,
              episodeId: episode.id,
              season: episode.season,
              episodeNumber: episode.number,
              audio: chosen.audio,
              title: '${detail.title} - ${episode.title}${variant.titleSuffix}',
              source: chosen,
              poster: detail.backdrop ?? sourceItem.poster,
              payload: jsonEncode(sourceItem.toJson()),
              quality: quality == 'smallest'
                  ? 'smallest'
                  : (chosenHeight > 0
                      ? '${chosenHeight}p'
                      : (chosen.quality.trim().isNotEmpty
                          ? chosen.quality.trim()
                          : 'unverified')),
              altSources: alternates,
              variantUri:
                  expansion.expanded && chosen.isHls ? chosen.url : null,
              variantHeight: chosenHeight > 0 ? chosenHeight : null,
            );
            queued++;
          } on StateError {
            already++;
          }
        }
        if (episodeUnverified) unverified++;
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _selectedEpisodeIds.clear();
        _selectionMode = false;
      });
      final label = quality == 'auto' ? 'best available' : '${quality}p';
      final switchedNote = switched > 0
          ? ' ${switched == 1 ? 'One episode' : '$switched episodes'} had no $label; '
              'the next quality up was used.'
          : '';
      showSnack(
        context,
        queued == 0 && already > 0
            ? '$already already downloaded.'
            : 'Queued $queued episodes at $label.'
                '$switchedNote'
                '${skipped > 0 ? ' $skipped had no source.' : ''}'
                '${unverified > 0 ? ' $unverified unverified.' : ''}'
                '${already > 0 ? ' $already already downloaded or queued.' : ''}',
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showSnack(context, error.toString());
    }
  }

  void _toggleSelectMode() {
    setState(() {
      _selectionMode = !_selectionMode;
      if (!_selectionMode) _selectedEpisodeIds.clear();
      if (_selectionMode) _dragAnchorId = null;
    });
  }

  void _selectAllVisible(List<Episode> visible) {
    setState(() {
      final available = visible.where((e) => !_isUnavailable(e)).toList();
      final allSelected = available.isNotEmpty &&
          available.every((e) => _selectedEpisodeIds.contains(e.id));
      if (allSelected) {
        for (final e in available) {
          _selectedEpisodeIds.remove(e.id);
        }
      } else {
        for (final e in available) {
          _selectedEpisodeIds.add(e.id);
        }
      }
    });
  }

  void _invertVisible(List<Episode> visible) {
    setState(() {
      for (final e in visible) {
        if (_isUnavailable(e)) continue;
        if (_selectedEpisodeIds.contains(e.id)) {
          _selectedEpisodeIds.remove(e.id);
        } else {
          _selectedEpisodeIds.add(e.id);
        }
      }
    });
  }

  void _selectNotDownloaded(List<Episode> visible) {
    setState(() {
      for (final e in visible) {
        if (_isUnavailable(e)) continue;
        _selectedEpisodeIds.add(e.id);
      }
    });
  }

  void _selectRangeDialog(List<Episode> visible) {
    if (visible.isEmpty) return;
    int start = 0;
    int end = visible.length - 1;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Select range'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButton<int>(
                value: start,
                items: List.generate(
                  visible.length,
                  (i) => DropdownMenuItem(value: i, child: Text('${i + 1}')),
                ),
                onChanged: (v) => setD(() => start = v ?? 0),
              ),
              DropdownButton<int>(
                value: end,
                items: List.generate(
                  visible.length,
                  (i) => DropdownMenuItem(value: i, child: Text('${i + 1}')),
                ),
                onChanged: (v) => setD(() => end = v ?? visible.length - 1),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final lo = start < end ? start : end;
                final hi = start < end ? end : start;
                setState(() {
                  for (var i = lo; i <= hi; i++) {
                    final e = visible[i];
                    if (!_isUnavailable(e)) _selectedEpisodeIds.add(e.id);
                  }
                });
                Navigator.pop(ctx);
              },
              child: const Text('Select'),
            ),
          ],
        ),
      ),
    );
  }

  void _selectToHere(Episode target, List<Episode> visible) {
    final ids = visible.map((e) => e.id).toList();
    final anchorIdx = _dragAnchorId == null ? -1 : ids.indexOf(_dragAnchorId!);
    final targetIdx = ids.indexOf(target.id);
    if (anchorIdx < 0 || targetIdx < 0) {
      setState(() => _dragAnchorId = target.id);
      return;
    }
    final lo = anchorIdx < targetIdx ? anchorIdx : targetIdx;
    final hi = anchorIdx < targetIdx ? targetIdx : anchorIdx;
    setState(() {
      for (var i = lo; i <= hi; i++) {
        final e = visible[i];
        if (!_isUnavailable(e)) _selectedEpisodeIds.add(e.id);
      }
      _dragAnchorId = target.id;
    });
  }

  // ---- build ----

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (!state.detailsV2) return _buildLegacy(context, state);

    final saved = state.isSaved(widget.module.moduleId, widget.item.id);
    final detail = _detail;

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) {
          setState(() {
            _selectionMode = false;
            _selectedEpisodeIds.clear();
          });
        }
      },
      child: Scaffold(
        appBar: _selectionMode
            ? null
            : AppBar(
                title: Text(widget.item.title,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                actions: [
                  IconButton(
                    tooltip: 'Share link',
                    icon: const Icon(Icons.share_outlined),
                    onPressed: () async {
                      final link = DeepLink.item(
                        widget.module.moduleId,
                        widget.item.id,
                        title: widget.item.title,
                      ).toUrl();
                      await Clipboard.setData(ClipboardData(text: link));
                      if (!context.mounted) return;
                      showSnack(context, 'Link copied: $link');
                    },
                  ),
                  IconButton(
                    tooltip: saved ? 'Remove from library' : 'Save to library',
                    icon: Icon(saved ? Icons.bookmark : Icons.bookmark_border),
                    onPressed: () async {
                      if (saved) {
                        final entry = state.library.firstWhere(
                          (e) =>
                              e.key ==
                              '${widget.module.moduleId}:${widget.item.id}',
                        );
                        await state.removeFromLibrary(entry);
                      } else {
                        await state.saveToLibrary(
                          moduleId: widget.module.moduleId,
                          item: widget.item,
                        );
                      }
                    },
                  ),
                ],
              ),
        body: Stack(
          children: [
            if (_loading)
              const Center(child: const VesperLoader(size: 72))
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: _ModuleErrorCard(
                  host: _errorHost,
                  reason: _errorReason ?? _error!,
                  details: _error!,
                  onRetry: () => _load(force: true),
                  onTryAnother: _tryAnotherSource,
                  onCheckConnection: _checkConnection,
                  onCopy: _copyDetails,
                  onCheckUpdates: _checkModuleUpdates,
                ),
              )
            else if (detail == null)
              const SizedBox.shrink()
            else
              _buildV2Body(context, state, detail),
            if (_busy)
              Positioned.fill(
                child: Container(
                  color: Theme.of(context)
                      .colorScheme
                      .scrim
                      .withValues(alpha: 0.54),
                  alignment: Alignment.center,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const VesperLoader(size: 72),
                      const SizedBox(height: 12),
                      Text(
                        _busyLabel ?? 'Loading…',
                        style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7)),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        bottomNavigationBar: _selectionMode
            ? SafeArea(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    border: Border(top: BorderSide(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.12))),
                  ),
                  child: Row(
                    children: [
                      FilledButton.icon(
                        onPressed: _busy || _selectedEpisodeIds.isEmpty
                            ? null
                            : _downloadSelected,
                        icon: const Icon(Icons.download),
                        label: Text('Download ${_selectedEpisodeIds.length}'),
                      ),
                      const Spacer(),
                    ],
                  ),
                ),
              )
            : null,
      ),
    );
  }

  Widget _buildV2Body(
      BuildContext context, AppState state, MediaDetail detail) {
    return _buildVegaBody(context, state, detail);
  }

  Widget _buildVegaBody(
      BuildContext context, AppState state, MediaDetail detail) {
    final visible = _visibleEpisodes(detail);
    final seasonEps = _seasonEpisodes(_selectedSeason);
    final rangeLabels = _rangeLabels(seasonEps);
    final isMovie = _isMovieDetail(detail);
    final showEpisodes = !isMovie && detail.episodes.isNotEmpty;

    String playLabel = 'Play';
    final cw = state.continueWatching
        .where((e) =>
            e.moduleId == widget.module.moduleId && e.itemId == widget.item.id)
        .toList();
    if (cw.isNotEmpty) {
      final e = cw.first;
      final s = e.season ?? 1;
      final n = e.episodeNumber ?? 1;
      playLabel = 'Continue S${s}E${n.toString().padLeft(2, '0')}';
    } else if (detail.episodes.isNotEmpty && !isMovie) {
      final first = detail.episodes.first;
      final s = first.season <= 0 ? 1 : first.season;
      final n = first.number > 0 ? first.number : 1;
      playLabel = 'Play S${s}E${n.toString().padLeft(2, '0')}';
    }

    final allVisibleAvailable =
        visible.where((e) => !_isUnavailable(e)).toList();
    final allSelected = allVisibleAvailable.isNotEmpty &&
        allVisibleAvailable.every((e) => _selectedEpisodeIds.contains(e.id));

    final payload = _payloadMap(detail.item);
    final rating = _ratingText(payload);
    final chips = _infoChips(detail, payload);
    final cast = _castList(payload);
    final awards = _awardsLine(payload);

    return CustomScrollView(
      slivers: [
        if (_selectionMode)
          SliverAppBar(
            pinned: true,
            leading: IconButton(
              icon: const Icon(Icons.close),
              onPressed: () => setState(() {
                _selectionMode = false;
                _selectedEpisodeIds.clear();
              }),
            ),
            title: Text('${_selectedEpisodeIds.length} selected'),
            actions: [
              TextButton(
                onPressed: () => _selectAllVisible(visible),
                child: Text(allSelected ? 'Deselect all' : 'Select all'),
              ),
            ],
          ),
        // Full-bleed backdrop
        SliverToBoxAdapter(
          child: SizedBox(
            height: 300,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (detail.backdrop != null && detail.backdrop!.isNotEmpty)
                  Image.network(
                    detail.backdrop!,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => _placeholder(),
                  )
                else
                  _placeholder(),
                Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black],
                    ),
                  ),
                ),
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Text(
                          detail.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (rating != null) ...[
                        const SizedBox(width: 8),
                        Text(
                          rating,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (chips.isNotEmpty)
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final c in chips)
                        Chip(
                          label: Text(c),
                          backgroundColor:
                              Theme.of(context).colorScheme.surfaceContainerHighest,
                        ),
                    ],
                  ),
                if (awards != null && awards.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    awards,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
                      fontSize: 12.5,
                    ),
                  ),
                ],
                if (cast.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Cast',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final name in cast)
                        Chip(
                          label: Text(name),
                          backgroundColor: Colors.primaries[
                              name.hashCode.abs() % Colors.primaries.length],
                          labelStyle: const TextStyle(color: Colors.white),
                        ),
                    ],
                  ),
                ],
                if (detail.overview != null && detail.overview!.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text(
                        'Synopsis',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          moduleDisplayName(widget.module.name),
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).colorScheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: Icon(state.isSaved(widget.module.moduleId, widget.item.id)
                            ? Icons.bookmark
                            : Icons.bookmark_border),
                        onPressed: () {},
                      ),
                      PopupMenuButton<String>(
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'share', child: Text('Share')),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      detail.overview!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.8),
                        height: 1.45,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                ],
                if (showEpisodes) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text(
                        'Episodes',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                      const Spacer(),
                      OutlinedButton(
                        onPressed: () => setState(() => _externalEpisodes = !_externalEpisodes),
                        child: Text('External'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _audioValue,
                          decoration: const InputDecoration(labelText: 'Audio'),
                          items: _audioOptions
                              .map((a) => DropdownMenuItem(value: a, child: Text(a)))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) setState(() => _audioValue = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          value: _selectedSeason,
                          decoration: const InputDecoration(labelText: 'Season'),
                          items: _seasons
                              .map((s) => DropdownMenuItem(value: s, child: Text('Season $s')))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) setState(() {
                              _selectedSeason = v;
                              _rangeIndex = 0;
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                  if (_seasons.length > 1 || _hasRanges(seasonEps)) ...[
                    const SizedBox(height: 8),
                  ],
                ],
              ],
            ),
          ),
        ),
        if (showEpisodes) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _downloadAll,
                    icon: const Icon(Icons.download),
                    label: const Text('Download all'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _toggleSelectMode,
                    icon: Icon(_selectionMode ? Icons.close : Icons.checklist),
                    label: Text(_selectionMode ? 'Cancel' : 'Select'),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (showEpisodes)
          SliverList.builder(
            itemCount: visible.length,
            itemBuilder: (ctx, i) {
              final episode = visible[i];
              final fallbackNumber = i + 1 + (_rangeIndex * 50);
              final numLabel = _episodeNumberLabel(episode, fallbackNumber);
              final title = _displayTitle(episode, fallbackNumber);
              final entry = _downloadEntryFor(episode);
              final unavailable = _isUnavailable(episode);
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: ListTile(
                    tileColor: Colors.white.withValues(alpha: 0.08),
                    leading: _selectionMode
                        ? Checkbox(
                            value: _selectedEpisodeIds.contains(episode.id) || unavailable,
                            onChanged: unavailable
                                ? null
                                : (v) {
                                    setState(() {
                                      if (v == true) {
                                        _selectedEpisodeIds.add(episode.id);
                                      } else {
                                        _selectedEpisodeIds.remove(episode.id);
                                      }
                                    });
                                  },
                          )
                        : Text(
                            numLabel.padLeft(2, '0'),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                    title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: _selectionMode
                        ? null
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _roundBlueButton(Icons.play_arrow, () => _play(episode)),
                              const SizedBox(width: 8),
                              _roundBlueButton(Icons.download, () => _downloadEpisode(episode)),
                            ],
                          ),
                    onTap: _busy
                        ? null
                        : _selectionMode
                            ? (unavailable
                                ? null
                                : () => setState(() {
                                      if (_selectedEpisodeIds.contains(episode.id)) {
                                        _selectedEpisodeIds.remove(episode.id);
                                      } else {
                                        _selectedEpisodeIds.add(episode.id);
                                      }
                                    }))
                            : () => _play(episode),
                  ),
                ),
              );
            },
          ),
        if (!showEpisodes)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: FilledButton.icon(
                onPressed: _busy ? null : () => _play(null),
                icon: const Icon(Icons.play_arrow),
                label: Text(playLabel),
              ),
            ),
          ),
        SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  Widget _roundBlueButton(IconData icon, VoidCallback onPressed) {
    return InkWell(
      onTap: onPressed,
      child: Container(
        width: 36,
        height: 36,
        decoration: const BoxDecoration(color: Colors.blue, shape: BoxShape.circle),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    );
  }


  Map<String, dynamic> _payload(MediaDetail detail) => _payloadMap(detail.item);

  String? _ratingText(Map<String, dynamic> payload) {
    for (final key in const ['rating', 'vote_average', 'imdbRating', 'tmdbRating', 'score']) {
      final raw = payload[key];
      if (raw == null) continue;
      final text = raw.toString().trim();
      if (text.isEmpty) continue;
      final num = double.tryParse(text);
      if (num != null) {
        final value = num > 10 ? num / 10 : num;
        return '${value.toStringAsFixed(1)}/10';
      }
      return text;
    }
    return null;
  }

  List<String> _infoChips(MediaDetail detail, Map<String, dynamic> payload) {
    final chips = <String>[];
    for (final key in const ['country', 'countries', 'origin_country']) {
      final raw = payload[key];
      if (raw == null) continue;
      final text = raw is List ? raw.join(', ') : raw.toString().trim();
      if (text.isNotEmpty) { chips.add(text); break; }
    }
    final yearText = payload['years']?.toString().trim() ??
        payload['yearRange']?.toString().trim();
    if (yearText != null && yearText.isNotEmpty) {
      chips.add(yearText);
    } else if (detail.year != null) {
      chips.add('${detail.year}');
    }
    final runtime = formatRuntimeMinutes(runtimeMinutesFromPayload(payload));
    if (runtime.isNotEmpty) chips.add(runtime);
    final genres = payload['genres'] ?? payload['genre'];
    if (genres is List) {
      for (final g in genres) {
        final t = g.toString().trim();
        if (t.isNotEmpty) chips.add(t);
      }
    } else if (genres is String && genres.trim().isNotEmpty) {
      for (final part in genres.split(RegExp(r'[,/]'))) {
        final t = part.trim();
        if (t.isNotEmpty) chips.add(t);
      }
    }
    return chips;
  }

  List<String> _castList(Map<String, dynamic> payload) {
    final raw = payload['cast'] ?? payload['actors'] ?? payload['stars'];
    if (raw is List) return raw.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
    if (raw is String && raw.trim().isNotEmpty) {
      return raw.split(RegExp(r'[,/]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    }
    return const [];
  }

  String? _awardsLine(Map<String, dynamic> payload) {
    for (final key in const ['awards', 'award']) {
      final raw = payload[key];
      if (raw == null) continue;
      final text = raw.toString().trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  Widget _placeholder() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF1a1a2e), Color(0xFF16213e)],
        ),
      ),
    );
  }

  // ---- legacy build ----

  Widget _buildLegacy(BuildContext context, AppState state) {
    final saved = state.isSaved(widget.module.moduleId, widget.item.id);
    final detail = _detail;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.item.title,
            maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: saved ? 'Remove from library' : 'Save to library',
            icon: Icon(saved ? Icons.bookmark : Icons.bookmark_border),
            onPressed: () async {
              if (saved) {
                final entry = state.library.firstWhere(
                  (e) => e.key == '${widget.module.moduleId}:${widget.item.id}',
                );
                await state.removeFromLibrary(entry);
              } else {
                await state.saveToLibrary(
                  moduleId: widget.module.moduleId,
                  item: widget.item,
                );
              }
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.only(bottom: 28),
            children: [
              if (detail?.backdrop != null)
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Image.network(
                    detail!.backdrop!,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.item.title,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      [
                        if (detail?.year != null) '${detail?.year}',
                        moduleDisplayName(widget.module.name),
                        if (detail != null)
                          _detailCountText(detail!),
                      ].join('  ·  '),
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 12.5),
                    ),
                    if (detail?.overview != null &&
                        detail!.overview!.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        detail.overview!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
                          height: 1.45,
                          fontSize: 13.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (_hasStream == false)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(
                    noStreamMessage(
                      moduleDisplayName(
                        widget.module.name,
                        version: widget.module.version,
                      ),
                      _detail?.title ?? widget.item.title,
                    ),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 13,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: const VesperLoader(size: 72)),
                )
              else if (_error != null)
                _ModuleErrorCard(
                  host: _errorHost,
                  reason: _errorReason ?? _error!,
                  details: _error!,
                  onRetry: () => _load(force: true),
                  onTryAnother: _tryAnotherSource,
                  onCheckConnection: _checkConnection,
                  onCopy: _copyDetails,
                  onCheckUpdates: _checkModuleUpdates,
                )
              else if (detail == null || detail.episodes.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: FilledButton.icon(
                    onPressed: (_busy || _hasStream == false)
                        ? null
                        : () => _play(null),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Play'),
                  ),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed:
                            _busy ? null : () => _play(detail.episodes.first),
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('Play first'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _downloadAll,
                        icon: const Icon(Icons.download_outlined),
                        label: const Text('Download all'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _downloadSeason(_selectedSeason),
                        icon: const Icon(Icons.download_outlined),
                        label: const Text('Download season'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _toggleSelectMode,
                        icon: Icon(
                            _selectionMode ? Icons.close : Icons.checklist),
                        label: Text(_selectionMode ? 'Cancel' : 'Select'),
                      ),
                    ],
                  ),
                ),
                if (_selectionMode) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        TextButton(
                          onPressed: () => setState(() {
                            if (_selectedEpisodeIds.length ==
                                detail.episodes.length) {
                              _selectedEpisodeIds.clear();
                            } else {
                              _selectedEpisodeIds
                                ..clear()
                                ..addAll(detail.episodes.map((e) => e.id));
                            }
                          }),
                          child: Text(
                            _selectedEpisodeIds.length == detail.episodes.length
                                ? 'Deselect all'
                                : 'Select all',
                          ),
                        ),
                        FilledButton.icon(
                          onPressed: _busy || _selectedEpisodeIds.isEmpty
                              ? null
                              : _downloadSelected,
                          icon: const Icon(Icons.download),
                          label:
                              Text('Download (${_selectedEpisodeIds.length})'),
                        ),
                      ],
                    ),
                  ),
                ],
                ..._seasonGroups(detail.episodes),
              ],
              const SizedBox(height: 10),
            ],
          ),
          if (_busy)
            Positioned.fill(
              child: Container(
                color: Theme.of(context)
                    .colorScheme
                    .scrim
                    .withValues(alpha: 0.54),
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const VesperLoader(size: 72),
                    const SizedBox(height: 12),
                    Text(
                      _busyLabel ?? 'Loading…',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _seasonGroups(List<Episode> episodes) {
    final groups = <int, List<int>>{};
    for (var i = 0; i < episodes.length; i++) {
      final season = episodes[i].season <= 0 ? 1 : episodes[i].season;
      groups.putIfAbsent(season, () => <int>[]).add(i);
    }
    final widgets = <Widget>[];
    final showSeasonHeaders = groups.length > 1;
    for (final season in (groups.keys.toList()..sort())) {
      if (showSeasonHeaders) {
        widgets.add(SectionHeader('Season $season'));
        widgets.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => _downloadSeason(season),
              icon: const Icon(Icons.download_outlined),
              label: Text('Download season $season'),
            ),
          ),
        );
      }
      for (final index in groups[season]!) {
        final episode = episodes[index];
        widgets.add(
          ListTile(
            dense: true,
            leading: _selectionMode
                ? Checkbox(
                    value: _selectedEpisodeIds.contains(episode.id),
                    onChanged: (value) {
                      setState(() {
                        if (value == true) {
                          _selectedEpisodeIds.add(episode.id);
                        } else {
                          _selectedEpisodeIds.remove(episode.id);
                        }
                      });
                    },
                  )
                : SizedBox(
                    width: 34,
                    child: Text(
                      episode.label,
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.38)),
                    ),
                  ),
            title: Text(_displayTitle(episode, 0)),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _episodeStatus(_entryFor(episode)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6)),
                ),
                if (episode.overview != null && episode.overview!.isNotEmpty)
                  Text(
                    episode.overview!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.38)),
                  ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Download',
                  icon: const Icon(Icons.download_outlined, size: 20),
                  onPressed: _busy ? null : () => _downloadEpisode(episode),
                ),
                const Icon(Icons.play_circle_outline),
              ],
            ),
            onTap: _busy
                ? null
                : _selectionMode
                    ? () => setState(() {
                          if (_selectedEpisodeIds.contains(episode.id)) {
                            _selectedEpisodeIds.remove(episode.id);
                          } else {
                            _selectedEpisodeIds.add(episode.id);
                          }
                        })
                    : () => _play(episode),
          ),
        );
      }
    }
    return widgets;
  }
}

/// What the picker hands back: the chosen source, the size the picker already
/// measured (so queuing never probes again) and the other servers for fallback.
class _SourceChoice {
  const _SourceChoice({
    required this.source,
    this.probe,
    this.alternates = const <StreamSource>[],
    this.variant,
    this.audioUri,
  });

  final StreamSource source;
  final ProbeResult? probe;
  final List<StreamSource> alternates;
  final VariantChoice? variant;
  final String? audioUri;
}

class _PickerRow {
  _PickerRow(this.id, this.source);

  final int id;
  final StreamSource source;
  bool loading = true;
  String? masterText;
  String? masterBase;
  final Map<String, StreamSource> sourcesByQuality = <String, StreamSource>{};
  final Map<String, Future<ProbeResult>> probesByQuality =
      <String, Future<ProbeResult>>{};
  final Map<String, ProbeResult?> resultsByQuality = <String, ProbeResult?>{};
  List<String> qualities = const <String>[];
  String? error;

  bool get pending => loading;

  ProbeResult? resultFor(String quality) => resultsByQuality[quality];
}

/// One row of the redesigned download sheet: a quality, its size and the
/// server row that would start it.
class _QualityEntry {
  const _QualityEntry({
    required this.quality,
    required this.row,
    required this.probe,
    required this.total,
    required this.isEstimate,
    required this.loading,
    required this.available,
    this.notVerified = false,
    this.audioTag,
    this.drm = false,
  });

  final String quality;
  final _PickerRow row;
  final ProbeResult? probe;
  final int total;
  final bool isEstimate;
  final bool loading;
  final bool available;
  final bool notVerified;
  final String? audioTag;
  final bool drm;
}

class SourcePickerSheet extends StatefulWidget {
  const SourcePickerSheet({
    super.key,
    required this.sources,
    required this.pluginId,
    required this.defaultQuality,
    this.pageUrl,
    this.episodeId,
    this.episodeLabel,
    this.directQualityPicker = kDirectQualityPicker,
    this.autoPopSingleQuality = false,
    this.matchInfo,
  });

  final List<StreamSource> sources;
  final String pluginId;
  final String defaultQuality;
  final String? pageUrl;
  final String? episodeId;
  /// Episode label shown in the title, for example "Episode 1".
  final String? episodeLabel;
  /// Test/feature override for the direct quality picker. Defaults to the
  /// global flag so production behaviour is unchanged.
  final bool directQualityPicker;
  /// Whether a single distinct quality auto-starts. Defaults to true.
  final bool autoPopSingleQuality;
  /// Optional title/year/type/runtime check shown before download.
  final DownloadMatchInfo? matchInfo;

  @override
  State<SourcePickerSheet> createState() => _SourcePickerSheetState();
}

class _SourcePickerSheetState extends State<SourcePickerSheet> {
  final List<_PickerRow> _rows = <_PickerRow>[];
  int _nextRowId = 0;
  bool _settled = false;
  int? _recommendedId;
  bool _autoPopped = false;
  String _audioMode = 'original';
  bool _showServers = false;

  @override
  void initState() {
    super.initState();
    _loadRows();
  }

  Future<void> _loadRows() async {
    final prepared = <_PickerRow>[];
    final seen = <String>{};
    for (final source in widget.sources) {
      final key = await _dedupeKey(source);
      if (!seen.add(key)) continue;
      prepared.add(_PickerRow(_nextRowId++, source));
    }
    if (!mounted) return;
    setState(() {
      _rows
        ..clear()
        ..addAll(prepared);
      _settled = false;
      _recommendedId = null;
    });
    for (final row in _rows) {
      unawaited(_prepareRow(row));
    }
  }

  Future<String> _dedupeKey(StreamSource source) async {
    // Merge only the exact same URL. Two different servers on one host can
    // expose the same quality ladder and are still two separate sources.
    return source.url.trim();
  }

  Future<void> _prepareRow(_PickerRow row) async {
    final source = row.source;
    final allowAllHls = _showAllStremioQualities(context);
    try {
      if (source.isHls) {
        final dio = Dio(BaseOptions(
          connectTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 6),
          followRedirects: true,
        ));
        final response = await dio.get<String>(
          source.url,
          options: Options(
            responseType: ResponseType.plain,
            headers: source.headers,
            validateStatus: (status) => status != null && status < 500,
          ),
        );
        final text = response.data ?? '';
        if (text.contains('#EXT-X-STREAM-INF')) {
          final allVariants = parseHlsVariants(text);
          final allowedVariants = allVariants
              .where((v) =>
                  isQualityAllowed(v.height, allowOutOfRange: allowAllHls))
              .toList(growable: false);
          final variants =
              allowedVariants.isEmpty ? allVariants : allowedVariants;
          final base = response.realUri.toString();
          row.masterText = text;
          row.masterBase = base;
          if (variants.isNotEmpty) {
            final qualities = <String>[];
            for (final variant in variants) {
              final quality = variant.qualityLabel;
              final resolved = _resolveVariantUrl(base, variant.uri);
              row.sourcesByQuality[quality] = StreamSource(
                url: resolved,
                type: source.type,
                quality: quality,
                headers: source.headers,
                subtitles: source.subtitles,
                streamType: source.streamType,
                contentType: source.contentType,
                serverName: source.serverName,
                language: source.language,
                requiresHeaders: source.requiresHeaders,
                audio: source.audio,
              );
              row.probesByQuality[quality] = SourceInfoService.instance.info(
                SourceProbeRequest(
                  url: source.url,
                  headers: source.headers,
                  isHls: true,
                  label: [quality, source.serverName]
                      .where((s) => s != null && s.trim().isNotEmpty)
                      .join(' '),
                  quality: quality,
                  pluginId: widget.pluginId,
                  pageUrl: widget.pageUrl,
                  episodeId: widget.episodeId,
                  audio: source.audio,
                ),
              );
              qualities.add(quality);
            }
            row.qualities = qualities;
          }
        }
      }
      if (row.qualities.isEmpty) {
        final quality =
            source.quality.trim().isEmpty ? 'auto' : source.quality.trim();
        row.qualities = <String>[quality];
        row.sourcesByQuality[quality] = source;
        row.probesByQuality[quality] = _probeSource(source);
      }
      for (final quality in row.qualities) {
        try {
          var result = await row.probesByQuality[quality]!;
          if (!result.ok) {
            // Retry the probe once before giving up on this quality.
            final source = row.sourcesByQuality[quality];
            if (source != null) {
              try {
                result = await _probeSource(source);
              } on Object {
                // Keep the original failed result.
              }
            }
          }
          row.resultsByQuality[quality] = result;
        } on Exception catch (error) { debugPrint('detail_screen: probe quality: $error');
          row.resultsByQuality[quality] = null;
        }
      }
    } on Exception catch (error) { debugPrint('detail_screen: parse source qualities: $error');
      final quality =
          source.quality.trim().isEmpty ? 'auto' : source.quality.trim();
      row.qualities = <String>[quality];
      row.sourcesByQuality[quality] = source;
      row.probesByQuality[quality] = _probeSource(source);
      try {
        var result = await row.probesByQuality[quality]!;
        if (!result.ok) {
          final source = row.sourcesByQuality[quality];
          if (source != null) {
            try {
              result = await _probeSource(source);
            } on Object {
              // Keep the original failed result.
            }
          }
        }
        row.resultsByQuality[quality] = result;
      } on Exception catch (error) { debugPrint('detail_screen: probe quality: $error');
        row.resultsByQuality[quality] = null;
      }
    } finally {
      if (mounted) {
        setState(() => row.loading = false);
        _checkSettled();
      }
    }
  }

  Future<ProbeResult> _probeSource(StreamSource source) {
    final label = [source.quality, source.serverName]
        .where((s) => s != null && s.trim().isNotEmpty)
        .join(' ');
    return SourceInfoService.instance.info(
      SourceProbeRequest(
        url: source.url,
        headers: source.headers,
        isHls: source.isHls,
        label: label,
        quality: source.quality,
        pluginId: widget.pluginId,
        pageUrl: widget.pageUrl,
        episodeId: widget.episodeId,
        audio: source.audio,
      ),
    );
  }

  void _checkSettled() {
    if (!mounted) return;
    final pending = _rows.any((row) => row.pending);
    if (pending) {
      if (_settled) setState(() => _settled = false);
      return;
    }
    if (_settled) return;
    setState(() {
      _settled = true;
      final ok = _rows
          .where((row) => row.qualities.any((q) => row.resultFor(q)?.ok == true))
          .toList();
      final target = widget.defaultQuality.toLowerCase();
      _PickerRow? recommended;
      if (target != 'auto' && target != 'best') {
        for (final row in ok) {
          if (row.qualities.any((q) =>
              q.toLowerCase() == target || q.toLowerCase().contains(target))) {
            recommended = row;
            break;
          }
        }
      }
      if (recommended == null) {
        final sized = ok
            .where((row) => row.qualities
                .any((q) => row.resultFor(q)?.hasSize == true))
            .toList();
        final pool = sized.isEmpty ? ok : sized;
        if (pool.isNotEmpty) recommended = pool.first;
      }
      _recommendedId = recommended?.id;
      final sorted = <_PickerRow>[
        ..._rows.where((row) =>
            row.qualities.any((q) => row.resultFor(q)?.ok == true)),
        ..._rows.where((row) =>
            !row.qualities.any((q) => row.resultFor(q)?.ok == true)),
      ];
      _rows
        ..clear()
        ..addAll(sorted);
    });
    if (widget.directQualityPicker && widget.autoPopSingleQuality && !_autoPopped) {
      final distinct = _distinctQualityCount();
      if (distinct <= 1 && _rows.isNotEmpty) {
        _autoPopped = true;
        final q = _rows.first.qualities.isEmpty
            ? 'auto'
            : _rows.first.qualities.first;
        final row = _bestRowFor(q) ?? _rows.first;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _startQuality(row, q);
        });
      }
    }
  }

  String _qualitySizeText(_PickerRow row, String quality) {
    final probe = row.resultFor(quality);
    if (probe == null) return row.loading ? '...' : 'Size unknown';
    if (!probe.ok) return probe.reason.isEmpty ? 'Unavailable' : probe.reason;
    if (!probe.hasSize) return 'Size unknown';
    return probe.sizeLabel;
  }

  bool _isDefaultQuality(String quality) {
    final target = widget.defaultQuality.toLowerCase();
    final q = quality.toLowerCase();
    if (target == 'auto' || target == 'best' || target.isEmpty) return false;
    // Bitrate labels such as 1320kbps must not masquerade as a 320p pick.
    if (q.contains('kbps')) return false;
    final targetHeight = parseRequestedHeight(widget.defaultQuality);
    final labelHeight = parseLabelHeight(quality);
    if (targetHeight > 0) {
      if (labelHeight > 0) return labelHeight == targetHeight;
      // Labels without a parseable height (e.g. "HD-1080") still match by text.
      final targetNum = target.replaceAll(RegExp(r'[^0-9]'), '');
      return targetNum.isNotEmpty && q.contains(targetNum);
    }
    return q == target || q.contains(target);
  }

  VariantChoice? _variantFor(_PickerRow row, String quality) {
    final text = row.masterText;
    if (text == null || text.trim().isEmpty) return null;
    return chooseVariant(text, quality);
  }

  void _startQuality(_PickerRow row, String quality) {
    final source = row.sourcesByQuality[quality] ?? row.source;
    final probe = row.resultFor(quality);
    final variant = _variantFor(row, quality);
    String? audioUri;
    final master = row.masterText;
    if (variant != null &&
        master != null &&
        variant.audioGroupId != null &&
        variant.audioGroupId!.isNotEmpty) {
      audioUri = resolveAudioUri(
        master,
        variant.audioGroupId,
        preferredLanguage: context.read<AppState>().preferredAudioLang,
      );
    }
    Navigator.of(context).pop(
      _SourceChoice(
        source: source,
        probe: probe,
        alternates: _alternatesFor(row),
        variant: variant,
        audioUri: audioUri,
      ),
    );
  }

  List<StreamSource> _alternatesFor(_PickerRow chosen) => _rows
      .where((row) => row.id != chosen.id)
      .map((row) {
        final defaultQuality = row.qualities.firstWhere(
          _isDefaultQuality,
          orElse: () => row.qualities.isEmpty ? '' : row.qualities.first,
        );
        return row.sourcesByQuality[defaultQuality] ?? row.source;
      })
      .take(5)
      .toList(growable: false);

  bool get _hasBothAudioVersions =>
      _rows.any((r) => r.source.audio == 'dub') &&
      _rows.any((r) => r.source.audio == 'sub');

  bool get _anySubtitles => _rows.any((r) => r.source.subtitles.isNotEmpty);

  @override
  Widget build(BuildContext context) {
    if (!widget.directQualityPicker) return _buildLegacySheet(context);
    return _buildQualitySheet(context);
  }

  /// The sheet before the quality redesign. Kept unchanged for
  /// `kDirectQualityPicker == false`.
  Widget _buildLegacySheet(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    final grouped = kDownloadAudioV2 && _hasBothAudioVersions;
    final subRows = _rows.where((r) => r.source.audio == 'sub').toList();
    final dubRows = _rows.where((r) => r.source.audio == 'dub').toList();
    final otherRows = _rows
        .where((r) => r.source.audio != 'sub' && r.source.audio != 'dub')
        .toList();
    final directQualities = widget.directQualityPicker ? _directQualities() : const <String>[];
    final children = <Widget>[
      if (widget.directQualityPicker && directQualities.isNotEmpty) ...[
        for (final q in directQualities)
          _buildDirectQualityTile(q),
      ] else if (grouped) ...[
        _groupHeader('Original (Japanese) · English subtitles'),
        ...subRows.map(_buildRow),
        _groupHeader('English dub'),
        ...dubRows.map(_buildRow),
        if (otherRows.isNotEmpty) _groupHeader('Other sources'),
        ...otherRows.map(_buildRow),
      ] else
        ..._rows.map(_buildRow),
      if (kSubtitleObjectsV2 && !_anySubtitles)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
          child: Text(
            'No subtitles from this server.',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 12),
          ),
        ),
    ];
    return SafeArea(
      child: SizedBox(
        height: height * 0.62,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Choose a source',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Sizes load as each server answers. '
                    '${(widget.directQualityPicker ? directQualities.length : _distinctQualityCount()) > 1
                        ? 'Tap a quality to start.'
                        : 'Tap to start.'}',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 12),
                  ),
                ],
              ),
            ),
            Expanded(child: ListView(children: children)),
          ],
        ),
      ),
    );
  }

  String get _sheetTitle {
    final label = widget.episodeLabel?.trim() ?? '';
    return label.isEmpty ? 'Download' : 'Download $label';
  }

  String _sizesSubtitle(List<_QualityEntry> entries) {
    if (entries.any((e) => e.loading)) {
      return 'Sizes load as each quality answers.';
    }
    if (entries.any((e) => !e.available || e.total <= 0)) {
      return 'Some sizes are unknown.';
    }
    if (entries.any((e) => e.isEstimate)) {
      return 'Sizes are estimates until the download starts.';
    }
    return 'Sizes are final.';
  }

  Widget _buildQualitySheet(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.6;
    final entries = _qualityEntries();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_sheetTitle, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 2),
                  Text(
                    _sizesSubtitle(entries),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (_qualityEntries().isNotEmpty &&
                      _qualityEntries().every((e) => e.drm)) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Every source for this title is DRM locked.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: Colors.orangeAccent,
                      ),
                    ),
                  ],
                  if (widget.matchInfo != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Source matched: ${widget.matchInfo!.sourceTitle ?? ''}'
                      '${widget.matchInfo!.sourceYear == null || (widget.matchInfo!.sourceTitle ?? '').contains('${widget.matchInfo!.sourceYear}') ? '' : ' (${widget.matchInfo!.sourceYear})'}'
                      '${widget.matchInfo!.sourceType == null ? '' : ' · ${widget.matchInfo!.sourceType}'}'
                      '${formatRuntimeMinutes(widget.matchInfo!.sourceRuntimeMinutes).isEmpty ? '' : ' · ${formatRuntimeMinutes(widget.matchInfo!.sourceRuntimeMinutes)}'}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    if (downloadTitleWarning(widget.matchInfo!) != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        downloadTitleWarning(widget.matchInfo!)!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.orangeAccent,
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
            if (kDownloadAudioV2 && _hasBothAudioVersions) _audioControl(),
            Flexible(
              child: _showServers
                  ? ListView(
                      shrinkWrap: true,
                      children: [for (final row in _rows) _buildRow(row)],
                    )
                  : ListView(
                      shrinkWrap: true,
                      children: [
                        for (final entry in entries)
                          _buildQualityTile(entry, entries),
                        if (kSubtitleObjectsV2 && !_anySubtitles)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
                            child: Text(
                              'No subtitles from this server.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
            if (_hasMultipleServers)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () =>
                        setState(() => _showServers = !_showServers),
                    child: Text(
                      _showServers ? 'Back to qualities' : 'Other servers',
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _groupHeader(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
        child: Text(
          text,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
        ),
      );

  int _distinctQualityCount() {
    final seen = <String>{};
    for (final row in _rows) {
      for (final q in row.qualities) {
        seen.add(q);
      }
    }
    return seen.length;
  }

  List<String> _directQualities() {
    final seen = <String>{};
    final out = <String>[];
    for (final row in _rows) {
      for (final q in row.qualities) {
        if (seen.add(q)) out.add(q);
      }
    }
    // Sort numerically ascending, "auto" last.
    int rank(String q) {
      final n = int.tryParse(q.replaceAll(RegExp(r'[^0-9]'), ''));
      if (n == null) return 1 << 30;
      return n;
    }
    out.sort((a, b) {
      final aAuto = a.toLowerCase() == 'auto';
      final bAuto = b.toLowerCase() == 'auto';
      if (aAuto != bAuto) return aAuto ? 1 : -1;
      return rank(a).compareTo(rank(b));
    });
    return out;
  }

  _PickerRow? _bestRowFor(String quality) {
    _PickerRow? recommended;
    for (final row in _rows) {
      if (!row.qualities.contains(quality)) continue;
      final probe = row.resultFor(quality);
      if (probe?.ok == true) {
        recommended ??= row;
        if (row.id == _recommendedId) return row;
      } else {
        recommended ??= row;
      }
    }
    if (recommended != null) return recommended;
    for (final r in _rows) {
      if (r.qualities.contains(quality)) return r;
    }
    return _rows.isEmpty ? null : _rows.first;
  }

  /// Only the legacy sheet (kDirectQualityPicker off) calls this.
  Widget _buildDirectQualityTile(String quality) {
    final row = _bestRowFor(quality);
    if (row == null) return const SizedBox.shrink();
    final size = _qualitySizeText(row, quality);
    final isDefault = _isDefaultQuality(quality);
    final loading = row.loading;
    return ListTile(
      leading: loading
          ? const SizedBox(
              width: 22,
              height: 22,
              child: const VesperLoader(size: 24),
            )
          : Icon(
              row.source.isHls ? Icons.hd_outlined : Icons.movie_outlined,
            ),
      title: Text(
        quality.toLowerCase() == 'auto'
            ? 'Download best available'
            : 'Download ${quality.toLowerCase().endsWith('p') ? quality : '${quality}p'}',
        style: TextStyle(
          fontWeight: isDefault ? FontWeight.w700 : FontWeight.normal,
        ),
      ),
      subtitle: Text(
        (isDefault ? 'Default · ' : '') + size,
        style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 12),
      ),
      trailing: isDefault
          ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary)
          : null,
      onTap: loading ? null : () => _startQuality(row, quality),
    );
  }

  bool get _hasMultipleServers {
    final qualities = <String>{};
    for (final row in _rows) {
      qualities.addAll(row.qualities);
    }
    for (final quality in qualities) {
      if (_rows.where((r) => r.qualities.contains(quality)).length > 1) {
        return true;
      }
    }
    return false;
  }

  Widget _audioControl() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'original', label: Text('Original')),
          ButtonSegment(value: 'dub', label: Text('Dub')),
          ButtonSegment(value: 'both', label: Text('Both')),
        ],
        selected: <String>{_audioMode},
        showSelectedIcon: false,
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll<Size>(Size(0, 48)),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        onSelectionChanged: (selection) {
          if (selection.isEmpty) return;
          setState(() => _audioMode = selection.first);
        },
      ),
    );
  }

  List<_PickerRow> get _visibleRows {
    if (!(kDownloadAudioV2 && _hasBothAudioVersions)) return _rows;
    switch (_audioMode) {
      case 'dub':
        return _rows
            .where((r) => r.source.audio == 'dub')
            .toList(growable: false);
      case 'both':
        return _rows;
      default:
        return _rows
            .where((r) => r.source.audio != 'dub')
            .toList(growable: false);
    }
  }

  List<_QualityEntry> _qualityEntries() {
    final rows = _visibleRows;
    final qualities = <String>[];
    for (final row in rows) {
      for (final q in row.qualities) {
        if (!qualities.contains(q)) qualities.add(q);
      }
    }
    qualities.sort(_compareQuality);
    final out = <_QualityEntry>[];
    for (final q in qualities) {
      final matches = rows.where((r) => r.qualities.contains(q)).toList();
      if (matches.isEmpty) continue;
      final row = _bestRowIn(matches, q);
      final probe = row.resultFor(q);
      final notVerified = probe != null && !probe.ok && !row.loading;
      var loading = row.loading && probe == null;
      var available = probe == null || probe.ok == true || notVerified;
      var total = probe?.hasSize == true ? probe!.total : 0;
      var estimate = probe?.isEstimate ?? false;
      String? audioTag;
      if (kDownloadAudioV2 && _hasBothAudioVersions) {
        if (_audioMode == 'both') {
          final sub = _rowForAudio(rows, q, 'sub');
          final dub = _rowForAudio(rows, q, 'dub');
          final subProbe = sub?.resultFor(q);
          final dubProbe = dub?.resultFor(q);
          available = (subProbe == null || subProbe.ok == true) ||
              (dubProbe == null || dubProbe.ok == true);
          loading = (sub?.loading ?? false) || (dub?.loading ?? false);
          total = (subProbe?.hasSize == true ? subProbe!.total : 0) +
              (dubProbe?.hasSize == true ? dubProbe!.total : 0);
          estimate = (subProbe?.isEstimate ?? false) ||
              (dubProbe?.isEstimate ?? false);
          audioTag = 'Sub + Dub';
        } else {
          final audio = row.source.audio;
          if (audio == 'sub') audioTag = 'Sub';
          if (audio == 'dub') audioTag = 'Dub';
        }
      }
      if (!loading && !available) continue;
      out.add(_QualityEntry(
        quality: q,
        row: row,
        probe: probe,
        total: total,
        isEstimate: estimate,
        loading: loading,
        available: available,
        notVerified: notVerified,
        audioTag: audioTag,
        drm: probe?.drm ?? false,
      ));
    }
    return out;
  }

  _PickerRow _bestRowIn(List<_PickerRow> rows, String quality) {
    _PickerRow? fallback;
    for (final row in rows) {
      if (!row.qualities.contains(quality)) continue;
      if (row.resultFor(quality)?.ok == true) {
        if (row.id == _recommendedId) return row;
        fallback ??= row;
      } else {
        fallback ??= row;
      }
    }
    return fallback ?? rows.first;
  }

  _PickerRow? _rowForAudio(
    List<_PickerRow> rows,
    String quality,
    String audio,
  ) {
    for (final row in rows) {
      if (row.source.audio == audio && row.qualities.contains(quality)) {
        return row;
      }
    }
    return null;
  }

  int _qualityRank(String quality) {
    final lower = quality.toLowerCase();
    if (lower == 'auto' || lower == 'best') return -1;
    return int.tryParse(lower.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
  }

  int _compareQuality(String a, String b) {
    final ra = _qualityRank(a);
    final rb = _qualityRank(b);
    if (ra < 0 && rb >= 0) return 1;
    if (rb < 0 && ra >= 0) return -1;
    return ra.compareTo(rb);
  }

  String _qualityLabel(String quality) {
    final trimmed = quality.trim();
    if (trimmed.isEmpty) return 'Quality unknown';
    return trimmed;
  }

  String _entrySizeText(_QualityEntry entry) {
    if (entry.notVerified) return 'Not verified';
    if (!entry.available) return 'Unavailable';
    if (entry.drm) return 'DRM locked';
    if (entry.total <= 0) return 'Quality unknown';
    return '${entry.isEstimate ? '~' : ''}${formatBytes(entry.total)}';
  }

  String? _tagFor(_QualityEntry entry, List<_QualityEntry> all) {
    if (_isDefaultQuality(entry.quality)) return 'Default';
    final sized = all.where((e) => e.available && e.total > 0).toList();
    if (sized.length > 1) {
      final smallest = sized.reduce((a, b) => a.total <= b.total ? a : b);
      if (smallest.quality == entry.quality) return 'Smallest';
    }
    final ranked = all.where((e) => e.available).toList();
    if (ranked.length > 1) {
      final best = ranked.reduce(
          (a, b) => _qualityRank(a.quality) >= _qualityRank(b.quality) ? a : b);
      if (best.quality == entry.quality) return 'Best quality';
    }
    return null;
  }

  Widget _sizeChip(_QualityEntry entry) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (entry.loading) {
      return Container(
        width: 64,
        height: 14,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(4),
        ),
      );
    }
    final muted = !entry.available || entry.total <= 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color:
            muted ? scheme.surfaceContainerHighest : scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        _entrySizeText(entry),
        style: theme.textTheme.labelSmall?.copyWith(
          color: muted ? scheme.onSurfaceVariant : scheme.onSecondaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _tagChip(String text) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDefault = text == 'Default';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: isDefault
            ? scheme.primary.withValues(alpha: 0.14)
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          color: isDefault ? scheme.primary : scheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildQualityTile(_QualityEntry entry, List<_QualityEntry> all) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tag = _tagFor(entry, all);
    final tags = <String>[
      if (tag != null) tag,
      if (entry.audioTag != null) entry.audioTag!,
    ];
    final semantics = [
      _qualityLabel(entry.quality),
      _entrySizeText(entry),
      ...tags,
    ].join(', ');
    return Semantics(
      label: semantics,
      button: true,
      enabled: entry.available,
      excludeSemantics: true,
      child: ListTile(
        selected: _isDefaultQuality(entry.quality),
        selectedTileColor: scheme.primary.withValues(alpha: 0.12),
        enabled: entry.available,
        minVerticalPadding: 10,
        title: Row(
          children: [
            Expanded(
              child: Text(
                _qualityLabel(entry.quality),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: entry.available ? null : scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 12),
            _sizeChip(entry),
          ],
        ),
        subtitle: tags.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [for (final t in tags) _tagChip(t)],
                ),
              ),
        onTap: entry.available
            ? () => _startQuality(entry.row, entry.quality)
            : null,
      ),
    );
  }

  Widget _buildRow(_PickerRow row) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final host = Uri.tryParse(row.source.url)?.host ?? '';
    final number = row.id + 1;
    final recommended = _settled && _recommendedId == row.id;
    final pending = row.pending;
    final failed = !pending &&
        row.qualities.isNotEmpty &&
        row.qualities.every((q) => row.resultFor(q)?.ok == false);
    final qualitySpans = <InlineSpan>[];
    for (var i = 0; i < row.qualities.length; i++) {
      final q = row.qualities[i];
      final size = _qualitySizeText(row, q);
      final isDefault = _isDefaultQuality(q);
      qualitySpans.add(TextSpan(
        text: '$q $size',
        style: TextStyle(
          color: isDefault ? scheme.primary : scheme.onSurfaceVariant,
          fontWeight: isDefault ? FontWeight.w700 : FontWeight.normal,
          fontSize: 12,
        ),
        recognizer: TapGestureRecognizer()
          ..onTap = () => _startQuality(row, q),
      ));
      if (i < row.qualities.length - 1) {
        qualitySpans.add(TextSpan(
          text: ' · ',
          style: TextStyle(color: scheme.outline, fontSize: 12),
        ));
      }
    }
    return ListTile(
      key: ValueKey<int>(row.id),
      leading: pending
          ? const SizedBox(
              width: 22,
              height: 22,
              child: const VesperLoader(size: 24),
            )
          : Icon(
              failed
                  ? Icons.error_outline
                  : (row.source.isHls
                      ? Icons.hd_outlined
                      : Icons.movie_outlined),
              color: failed ? Theme.of(context).colorScheme.error : null,
            ),
      title: Text(
        'Source $number · ${host.isEmpty ? "source" : host}',
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text.rich(TextSpan(children: qualitySpans)),
          if (row.qualities.any(
            (q) => (_variantFor(row, q)?.reason ?? '').isNotEmpty,
          ))
            Text(
              row.qualities
                  .map((q) => _variantFor(row, q)?.reason ?? '')
                  .where((r) => r.isNotEmpty)
                  .toSet()
                  .join(' · '),
              style: TextStyle(color: scheme.tertiary, fontSize: 11),
            ),
          if (host.isNotEmpty)
            Text(
              host + _subtitleBadge(row.source),
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
            ),
        ],
      ),
      trailing: pending
          ? null
          : recommended
              ? Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    'Recommended',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              : (row.qualities.any((q) => row.resultFor(q)?.hasSize == true)
                  ? const Icon(Icons.chevron_right)
                  : null),
      onTap: () {
        final chosenQuality = row.qualities.firstWhere(
          _isDefaultQuality,
          orElse: () => row.qualities.isEmpty ? '' : row.qualities.first,
        );
        final source = row.sourcesByQuality[chosenQuality] ?? row.source;
        final probe = row.resultFor(chosenQuality);
        Navigator.of(context).pop(
          _SourceChoice(
            source: source,
            probe: probe,
            alternates: _alternatesFor(row),
            variant: _variantFor(row, chosenQuality),
          ),
        );
      },
    );
  }

  String _subtitleBadge(StreamSource source) {
    if (!kSubtitleObjectsV2) return '';
    final codes = <String>[];
    for (final sub in source.subtitles) {
      var code = sub.language.trim().toLowerCase();
      if (code.isEmpty) code = guessSubtitleLanguage(sub.url);
      if (code.isEmpty) continue;
      final short = code.length <= 3 ? code.toUpperCase() : code;
      if (!codes.contains(short)) codes.add(short);
    }
    if (codes.isEmpty) return '';
    return ' · ${codes.take(3).join(', ')} subs';
  }
}

String _resolveVariantUrl(String base, String reference) {
  if (reference.startsWith('http://') || reference.startsWith('https://')) {
    return reference;
  }
  return Uri.parse(base).resolve(reference).toString();
}

class _ModuleErrorCard extends StatelessWidget {
  const _ModuleErrorCard({
    required this.host,
    required this.reason,
    required this.details,
    required this.onRetry,
    required this.onTryAnother,
    required this.onCheckConnection,
    required this.onCopy,
    required this.onCheckUpdates,
  });

  final String? host;
  final String reason;
  final String details;
  final VoidCallback onRetry;
  final VoidCallback onTryAnother;
  final VoidCallback onCheckConnection;
  final VoidCallback onCopy;
  final VoidCallback onCheckUpdates;

  @override
  Widget build(BuildContext context) {
    final titleHost = (host == null || host!.isEmpty) ? 'this source' : host!;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.cloud_off, size: 18, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    "Can't reach $titleHost",
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              reason,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonal(
                  onPressed: onRetry,
                  child: const Text('Retry'),
                ),
                OutlinedButton(
                  onPressed: onTryAnother,
                  child: const Text('Try another source'),
                ),
                OutlinedButton(
                  onPressed: onCheckConnection,
                  child: const Text('Check connection'),
                ),
                OutlinedButton(
                  onPressed: onCopy,
                  child: const Text('Copy details'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ConnectionDiagnosisSheet extends StatefulWidget {
  const _ConnectionDiagnosisSheet({required this.host});
  final String host;

  @override
  State<_ConnectionDiagnosisSheet> createState() =>
      _ConnectionDiagnosisSheetState();
}

class _ConnectionDiagnosisSheetState extends State<_ConnectionDiagnosisSheet> {
  ConnectionDiagnosis? _result;
  bool _running = true;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    final r = await diagnoseHost(widget.host);
    if (!mounted) return;
    setState(() {
      _result = r;
      _running = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Connection diagnosis',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              widget.host,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 12),
            ),
            const SizedBox(height: 12),
            if (_running)
              const Center(child: const VesperLoader(size: 72))
            else ...[
              for (final step in result!.steps)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        step.ok ? Icons.check_circle : Icons.cancel,
                        size: 16,
                        color: step.ok
                            ? Theme.of(context).colorScheme.tertiary
                            : Theme.of(context).colorScheme.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              step.name,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              step.detail,
                              style: TextStyle(
                                fontSize: 11,
                                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                result.conclusion,
                style: const TextStyle(fontSize: 12.5, height: 1.4),
              ),
            ],
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}
