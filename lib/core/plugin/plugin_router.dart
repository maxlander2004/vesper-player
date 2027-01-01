import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_state.dart';
import '../db/app_database.dart';
import '../models.dart';
import '../title_matcher.dart';
import '../media_helpers.dart';
import '../module/module_runtime.dart';

/// How one plugin answered a routed request.
class PluginAttempt {
  const PluginAttempt({
    required this.module,
    required this.ok,
    this.reason = '',
  });

  final InstalledModule module;
  final bool ok;
  final String reason;

  String get label => moduleDisplayName(module.name, version: module.version);
}

/// A title matched by a plugin, plus where it came from.
class PluginMatch {
  const PluginMatch({
    required this.module,
    required this.item,
    required this.usedFallback,
    required this.primaryReason,
    required this.attempts,
  });

  final InstalledModule module;
  final MediaItem item;
  final bool usedFallback;

  /// Why the primary plugin did not serve this title.
  final String primaryReason;

  final List<PluginAttempt> attempts;

  String get label => moduleDisplayName(module.name, version: module.version);
}

/// A source list resolved through the router.
class RoutedSources {
  const RoutedSources({
    required this.module,
    required this.item,
    required this.sources,
    required this.usedFallback,
    required this.primaryReason,
    required this.attempts,
    this.episode,
  });

  final InstalledModule module;
  final MediaItem item;
  final List<StreamSource> sources;
  /// The exact episode that answered (season and number matched), when the
  /// request named one.
  final Episode? episode;
  final bool usedFallback;
  final String primaryReason;
  final List<PluginAttempt> attempts;

  String get label => moduleDisplayName(module.name, version: module.version);
}

/// Routes a title across the primary and backup plugins.
///
/// 1. Ask the primary plugin first, with its own timeout.
/// 2. If it fails or returns nothing, ask the backup plugins in parallel, in
///    the user's priority order, each with its own timeout.
/// 3. Pick the closest title match, preferring it from the primary when both
///    answer.
///
/// Used by download start; the same class can be used by search and
/// detail-open without changing their call sites to a different API.
class PluginRouter {
  PluginRouter(this.state);

  final AppState state;

  static const Duration primaryTimeout = Duration(seconds: 8);
  static const Duration backupTimeout = Duration(seconds: 8);

  /// The attempts from the most recent [routeTitle] call, so a caller can show
  /// every plugin's own failure reason when all of them fail.
  List<PluginAttempt> lastAttempts = const <PluginAttempt>[];

  /// The plugin that should be asked first for a download in [scope]
  /// (`primary` or `secondary`).
  InstalledModule? firstPlugin({String scope = 'primary'}) {
    final ordered = state.pluginsByPriority;
    if (ordered.isEmpty) return null;
    if (scope == 'secondary') {
      return ordered.firstWhere(
        (m) => state.isSecondaryModule(m.moduleId),
        orElse: () => ordered.first,
      );
    }
    return ordered.firstWhere(
      (m) => !state.isSecondaryModule(m.moduleId),
      orElse: () => ordered.first,
    );
  }

  Future<List<MediaItem>> _search(
    InstalledModule module,
    String query,
    Duration timeout,
  ) async {
    final runtime = await state.runtimeFor(module).timeout(timeout);
    return runtime.search(query).timeout(timeout);
  }

  /// Finds the best match for [query] on [module], or null when the plugin
  /// throws, times out or returns no close-enough result.
  Future<({MediaItem item, double score})?> _tryModule(
    InstalledModule module,
    String query,
    Duration timeout, {
    int? year,
    String? type,
  }) async {
    final items = await _search(module, cleanModuleQuery(query), timeout);
    final wanted = TitleIdentity(
      title: stripYearFromTitle(query),
      year: year ?? yearFromTitle(query),
      type: type,
    );
    ({MediaItem item, double score})? best;
    for (final item in items) {
      if (item.title.trim().isEmpty) continue;
      final candidate = TitleIdentity.fromMediaItem(item, type: type);
      if (!sameTitle(wanted, candidate)) continue;
      final score = (wanted.year != null && candidate.year == wanted.year) ? 1.0 : 0.9;
      if (best == null || score > best.score) {
        best = (item: item, score: score);
      }
    }
    return best;
  }

  /// Resolves the best title match across plugins.
  Future<PluginMatch?> routeTitle(
    String query, {
    String scope = 'primary',
    int? year,
    String? type,
  }) async {
    lastAttempts = const <PluginAttempt>[];
    final ordered = state.pluginsByPriority;
    if (ordered.isEmpty) return null;
    final primary = firstPlugin(scope: scope) ?? ordered.first;
    final attempts = <PluginAttempt>[];
    var primaryReason = '';
    try {
      final result = await _tryModule(primary, query, primaryTimeout, year: year, type: type);
      if (result != null) {
        attempts.add(PluginAttempt(module: primary, ok: true));
        return PluginMatch(
          module: primary,
          item: result.item,
          usedFallback: false,
          primaryReason: '',
          attempts: attempts,
        );
      }
      primaryReason = 'no close match';
      attempts.add(PluginAttempt(
        module: primary,
        ok: false,
        reason: primaryReason,
      ));
    } on Object catch (error) {
      primaryReason = shortReason(error);
      attempts.add(PluginAttempt(
        module: primary,
        ok: false,
        reason: primaryReason,
      ));
    }

    lastAttempts = List<PluginAttempt>.unmodifiable(attempts);
    if (!state.backupPlugins) return null;

    final backups = ordered
        .where((m) => m.moduleId != primary.moduleId)
        .toList(growable: false);
    if (backups.isEmpty) return null;

    final futures = backups.map((module) async {
      try {
        final result = await _tryModule(module, query, backupTimeout, year: year, type: type);
        return (
          module: module,
          result: result,
          reason: result == null ? 'no close match' : '',
        );
      } on Object catch (error) {
        return (module: module, result: null, reason: shortReason(error));
      }
    }).toList(growable: false);

    final results = await Future.wait(futures);
    for (final r in results) {
      attempts.add(PluginAttempt(
        module: r.module,
        ok: r.result != null,
        reason: r.reason,
      ));
    }
    lastAttempts = List<PluginAttempt>.unmodifiable(attempts);
    ({InstalledModule module, MediaItem item, double score})? best;
    for (final r in results) {
      final result = r.result;
      if (result == null) continue;
      if (best == null || result.score > best.score) {
        best = (module: r.module, item: result.item, score: result.score);
      }
    }
    if (best == null) return null;
    return PluginMatch(
      module: best.module,
      item: best.item,
      usedFallback: true,
      primaryReason: primaryReason,
      attempts: attempts,
    );
  }

  /// Resolves playable sources for [query] with an optional episode number,
  /// falling back across plugins when the primary has nothing.
  Future<RoutedSources?> routeSources(
    String query, {
    int? episodeNumber,
    int? seasonNumber,
    int? year,
    String? type,
    String scope = 'primary',
  }) async {
    final match = await routeTitle(query, scope: scope, year: year, type: type);
    if (match == null) {
      // No module plugin answered: try the enabled Stremio stream add-ons.
      final stremio = await state.routeStremioSources(
        query,
        episodeNumber: episodeNumber,
        seasonNumber: seasonNumber,
        year: year,
        type: type,
        scope: scope,
      );
      if (stremio != null) return stremio;
      final primary = firstPlugin(scope: scope);
      if (primary == null) return null;
      return RoutedSources(
        module: primary,
        item: MediaItem(id: query, title: query),
        sources: const <StreamSource>[],
        usedFallback: true,
        primaryReason: 'all plugins failed',
        attempts: lastAttempts,
      );
    }
    RoutedSources result;
    try {
      result = await _sourcesForMatch(
        match,
        query,
        episodeNumber: episodeNumber,
        seasonNumber: seasonNumber,
        scope: scope,
      );
    } on Object catch (error) {
      result = RoutedSources(
        module: match.module,
        item: match.item,
        sources: const <StreamSource>[],
        usedFallback: match.usedFallback,
        primaryReason: match.primaryReason.isEmpty
            ? shortReason(error)
            : match.primaryReason,
        attempts: match.attempts,
      );
    }
    if (result.sources.isNotEmpty) return result;

    // The matched plugin had no stream for this title or episode. Ask the
    // other enabled plugins, in priority order, with the same title, year,
    // type, season and episode. A backup must match the exact episode.
    if (state.backupPlugins) {
      final backups = state.pluginsByPriority
          .where((m) => m.moduleId != match.module.moduleId)
          .toList(growable: false);
      for (final module in backups) {
        try {
          final timeout = backupTimeout;
          final backupMatch = await _tryModule(
            module,
            query,
            timeout,
            year: year,
            type: type,
          );
          if (backupMatch == null) continue;
          final backup = await _sourcesForMatch(
            PluginMatch(
              module: module,
              item: backupMatch.item,
              usedFallback: true,
              primaryReason: result.primaryReason,
              attempts: lastAttempts,
            ),
            query,
            episodeNumber: episodeNumber,
            seasonNumber: seasonNumber,
            scope: scope,
          );
          if (backup.sources.isNotEmpty) return backup;
        } on Object {
          // Try the next backup module.
        }
      }
    }

    final stremio = await state.routeStremioSources(
      query,
      episodeNumber: episodeNumber,
      seasonNumber: seasonNumber,
      year: year,
      type: type,
      scope: scope,
    );
    if (stremio != null) return stremio;
    return result;
  }

  Future<RoutedSources> _sourcesForMatch(
    PluginMatch match,
    String query, {
    int? episodeNumber,
    int? seasonNumber,
    required String scope,
  }) async {
    final timeout = timeoutFor(match.module);
    final runtime = await state.runtimeFor(match.module).timeout(timeout);
    // Obtain Cloudflare clearance for this module if its host needs a check,
    /// so the detail request includes the clearance cookies and user agent.
    final needsCF = match.module.siteUrl.isNotEmpty
        && Uri.tryParse(match.module.siteUrl)?.host.isNotEmpty ?? false;
    final clearance = needsCF
        ? await state.ensureCloudflareClearance(
            match.module.siteUrl, userAction: false)
        : null;
    final detail = clearance != null
        ? await runtime.detail(match.item,
            cookies: clearance.cookies, userAgent: clearance.userAgent)
            .timeout(timeout)
        : await runtime.detail(match.item).timeout(timeout);
    if (episodeNumber != null) {
      return _withEpisodeSources(
        query: query,
        match: match,
        detail: detail,
        episodeNumber: episodeNumber,
        seasonNumber: seasonNumber,
        runtime: runtime,
      );
    }
    final sources = await runtime
        .sources(match.item, episode: null)
        .timeout(timeout);
    return RoutedSources(
      module: match.module,
      item: match.item,
      sources: sources,
      usedFallback: match.usedFallback,
      primaryReason: match.primaryReason,
      attempts: match.attempts,
    );
  }

  Duration timeoutFor(InstalledModule module) {
    try {
      final file = File('${module.installPath}/module.json');
      if (file.existsSync()) {
        final json = jsonDecode(file.readAsStringSync());
        if (json is Map) {
          final ms = json['timeoutMs'] ?? json['timeout_ms'];
          final value = ms is num ? ms.toInt() : int.tryParse('${ms ?? ''}');
          if (value != null && value > 0) return Duration(milliseconds: value);
        }
      }
    } on Object {
      // Fall back to the bridge limit.
    }
    return const Duration(seconds: 120);
  }

  Future<RoutedSources> _withEpisodeSources({
    required String query,
    required PluginMatch match,
    required MediaDetail detail,
    required int episodeNumber,
    int? seasonNumber,
    required ModuleRuntime runtime,
  }) async {
    final episode = detail.episodes
        .where((e) =>
            e.number == episodeNumber &&
            (seasonNumber == null || sameEpisode(e, seasonNumber, episodeNumber)))
        .firstOrNull;
    if (episode == null) {
      return RoutedSources(
        module: match.module,
        item: match.item,
        sources: const <StreamSource>[],
        usedFallback: match.usedFallback,
        primaryReason: seasonNumber == null
            ? 'no episode $episodeNumber'
            : 'no episode S${seasonNumber}E$episodeNumber',
        attempts: match.attempts,
        episode: null,
      );
    }
    final sources = await runtime
        .sources(match.item, episode: episode)
        .timeout(timeoutFor(match.module));
    return RoutedSources(
      module: match.module,
      item: match.item,
      sources: sources,
      usedFallback: match.usedFallback,
      primaryReason: match.primaryReason,
      attempts: match.attempts,
      episode: episode,
    );
  }
}

/// A short, user-facing reason for a plugin failure. Never "HTTP 0".
String shortReason(Object error) {
  if (error is TimeoutException) return 'timed out';
  final text = error.toString();
  final lower = text.toLowerCase();
  if (lower.contains('timeout') || lower.contains('timed out')) {
    return 'timed out';
  }
  if (lower.contains('socket') ||
      lower.contains('connection') ||
      lower.contains('unreachable') ||
      lower.contains('handshake')) {
    return 'connection failed';
  }
  if (lower.contains('403')) return 'blocked (403)';
  if (lower.contains('404')) return 'not found (404)';
  final trimmed = text.replaceFirst('Exception: ', '').trim();
  return trimmed.length <= 80 ? trimmed : '${trimmed.substring(0, 80)}…';
}

/// Backwards-compatible score: 1 when identities match, otherwise 0.
double titleSimilarity(String a, String b, {int? yearA, int? yearB, String? typeA, String? typeB}) {
  return titlesSame(a, b, yearA: yearA, yearB: yearB, typeA: typeA, typeB: typeB) ? 1.0 : 0.0;
}
