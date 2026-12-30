/// Opens a Continue Watching row: load the saved episode, resolve the stored
/// plugin, and fall back to backup plugins with the same title, season and
/// episode. Keeps the saved resume position and never picks another episode.
library;

import 'dart:async';
import 'dart:convert';

import 'db/app_database.dart';
import 'feature_flags.dart';
import 'models.dart';
import 'title_matcher.dart';
import 'app_state.dart';

class ContinueWatchingOpenResult {
  const ContinueWatchingOpenResult({
    this.module,
    this.item,
    this.episode,
    this.source,
    this.sources = const <StreamSource>[],
    this.episodes = const <Episode>[],
    this.episodeIndex = 0,
    this.resumeMs = 0,
    this.usingLabel,
    this.primaryReason,
    this.error,
  });

  final InstalledModule? module;
  final MediaItem? item;
  final Episode? episode;
  final StreamSource? source;
  final List<StreamSource> sources;
  final List<Episode> episodes;
  final int episodeIndex;

  /// Saved playback position in milliseconds, passed to the player.
  final int resumeMs;
  final String? usingLabel;
  final String? primaryReason;

  /// User-facing reason when the row cannot be opened.
  final String? error;

  bool get ok => error == null && module != null && item != null && source != null;
}

const String kContinueWatchingMissingEpisode =
    'This episode is no longer in the saved source. Pick it from the episode list.';
const String kContinueWatchingWrongBackupTitle =
    'The backup source returned a different title, so it was not opened.';
const String kContinueWatchingNoStream =
    'No plugin returned a playable stream. Check the plugin or try another source.';

Future<ContinueWatchingOpenResult> prepareContinueWatchingOpen(
  AppState state,
  ContinueWatchingEntry entry, {
  Duration primaryTimeout = const Duration(seconds: 45),
}) async {
  final module = state.installed
          .where((m) => m.moduleId == entry.moduleId)
          .firstOrNull ??
      state.stremioModuleById(entry.moduleId);
  if (module == null) {
    return const ContinueWatchingOpenResult(
      error: 'Plugin not installed for this title.',
    );
  }
  MediaItem item;
  try {
    item = MediaItem.fromJson(
        jsonDecode(entry.payload ?? '{}') as Map<String, dynamic>);
  } on Object {
    item = MediaItem(id: entry.itemId, title: entry.title, poster: entry.poster);
  }
  Episode? episode;
  if (entry.episodeJson != null) {
    try {
      episode = Episode.fromJson(
          jsonDecode(entry.episodeJson!) as Map<String, dynamic>);
    } on Object {
      episode = null;
    }
  }
  try {
    // Backfill missing episode_json from the saved source, but never choose
    // a different episode when the saved one is gone.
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
              if (sameEpisode(e, entry.season!, entry.episodeNumber!)) {
                found = e;
                break;
              }
            }
          }
          if (found == null) {
            return const ContinueWatchingOpenResult(
              error: kContinueWatchingMissingEpisode,
            );
          }
          episode = found;
          // Only write back a real match, never a different episode.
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
      } on Object {
        // Keep going; a missing detail list does not block a saved episode.
      }
    } else {
      try {
        final runtime = await state.runtimeFor(module);
        final detail = await runtime.detail(item);
        episodes = detail.episodes;
      } on Object {
        // Next/previous episode list is optional.
      }
    }
    if (episode != null && episodes.isNotEmpty) {
      final idx = episodes.indexWhere((e) => e.id == episode!.id);
      if (idx >= 0) episodeIndex = idx;
    }

    var playModule = module;
    var playItem = item;
    var playEpisode = episode;
    var sources = await state
        .resolveStreams(module, item, episode)
        .timeout(
          primaryTimeout,
          onTimeout: () => const <StreamSource>[],
        );
    String? usingLabel;
    String? primaryReason;
    // The stored plugin failed: try the backup plugins in priority order.
    if (kPlaybackRoutingV2 && sources.isEmpty && state.backupPlugins) {
      final routed = await state.router.routeSources(
        item.title,
        episodeNumber: episode?.number ?? entry.episodeNumber,
        seasonNumber: episode?.season ?? entry.season,
        year: entry.subtitle == null
            ? null
            : int.tryParse(RegExp(r'(19|20)\d{2}')
                    .firstMatch(entry.subtitle!)
                    ?.group(0) ??
                ''),
        type: module.contentType,
        scope: state.downloadPluginScope,
      );
      if (routed != null && routed.sources.isNotEmpty) {
        final wanted = TitleIdentity.fromMediaItem(item, type: module.contentType);
        final got =
            TitleIdentity.fromMediaItem(routed.item, type: routed.module.contentType);
        if (!sameTitle(wanted, got)) {
          return const ContinueWatchingOpenResult(
            error: kContinueWatchingWrongBackupTitle,
          );
        }
        sources = routed.sources;
        playModule = routed.module;
        playItem = routed.item;
        // On a backup, use the backup's own exact episode (same season and
        // number), never the primary's episode id with the backup's sources.
        if (routed.episode != null) playEpisode = routed.episode;
        if (routed.usedFallback) {
          usingLabel = routed.label;
          primaryReason = routed.primaryReason;
        }
      }
    }
    if (sources.isEmpty) {
      return ContinueWatchingOpenResult(
        module: playModule,
        item: playItem,
        episode: playEpisode,
        error: kContinueWatchingNoStream,
      );
    }
    StreamSource chosen = sources.first;
    if (entry.lastQuality != null &&
        sources.any((s) => s.quality == entry.lastQuality)) {
      chosen = sources.firstWhere((s) => s.quality == entry.lastQuality);
    }
    return ContinueWatchingOpenResult(
      module: playModule,
      item: playItem,
      episode: playEpisode,
      source: chosen,
      sources: sources,
      episodes: episodes,
      episodeIndex: episodeIndex,
      resumeMs: entry.positionMs,
      usingLabel: usingLabel,
      primaryReason: primaryReason,
    );
  } on Object catch (error) {
    return ContinueWatchingOpenResult(error: error.toString());
  }
}
