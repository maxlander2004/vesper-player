import 'dart:async';

import '../app_state.dart';
import '../db/app_database.dart';
import '../models.dart';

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
  });

  final InstalledModule module;
  final MediaItem item;
  final List<StreamSource> sources;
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
    Duration timeout,
  ) async {
    final items = await _search(module, query, timeout);
    ({MediaItem item, double score})? best;
    for (final item in items) {
      if (item.title.trim().isEmpty) continue;
      final score = titleSimilarity(query, item.title);
      if (best == null || score > best.score) {
        best = (item: item, score: score);
      }
    }
    // Reject a result that shares almost nothing with the title: a backup
    // plugin's unrelated result must not silently replace the requested show.
    if (best == null || best.score < 0.25) return null;
    return best;
  }

  /// Resolves the best title match across plugins.
  Future<PluginMatch?> routeTitle(
    String query, {
    String scope = 'primary',
  }) async {
    lastAttempts = const <PluginAttempt>[];
    final ordered = state.pluginsByPriority;
    if (ordered.isEmpty) return null;
    final primary = firstPlugin(scope: scope) ?? ordered.first;
    final attempts = <PluginAttempt>[];
    var primaryReason = '';
    try {
      final result = await _tryModule(primary, query, primaryTimeout);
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
        final result = await _tryModule(module, query, backupTimeout);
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
    String scope = 'primary',
  }) async {
    final match = await routeTitle(query, scope: scope);
    if (match == null) {
      // No module plugin answered: try the enabled Stremio stream add-ons.
      final stremio = await state.routeStremioSources(
        query,
        episodeNumber: episodeNumber,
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
    try {
      final runtime = await state.runtimeFor(match.module).timeout(primaryTimeout);
      final detail = await runtime.detail(match.item).timeout(primaryTimeout);
      Episode? episode;
      if (episodeNumber != null) {
        episode = detail.episodes
            .where((e) => e.number == episodeNumber)
            .firstOrNull;
      }
      final sources = await runtime
          .sources(match.item, episode: episode)
          .timeout(primaryTimeout);
      if (sources.isEmpty) {
        final stremio = await state.routeStremioSources(
          query,
          episodeNumber: episodeNumber,
          scope: scope,
        );
        if (stremio != null) return stremio;
      }
      return RoutedSources(
        module: match.module,
        item: match.item,
        sources: sources,
        usedFallback: match.usedFallback,
        primaryReason: match.primaryReason,
        attempts: match.attempts,
      );
    } on Object catch (error) {
      return RoutedSources(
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

/// Token-overlap title similarity in [0, 1], with a containment bonus so
/// "One Piece" matches "One Piece (1999)".
double titleSimilarity(String a, String b) {
  String norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final na = norm(a);
  final nb = norm(b);
  if (na.isEmpty || nb.isEmpty) return 0;
  if (na == nb) return 1;
  final ta = na.split(' ').where((t) => t.isNotEmpty).toSet();
  final tb = nb.split(' ').where((t) => t.isNotEmpty).toSet();
  if (ta.isEmpty || tb.isEmpty) return 0;
  final shared = ta.intersection(tb).length;
  final union = ta.union(tb).length;
  var score = union == 0 ? 0.0 : shared / union;
  if (na.contains(nb) || nb.contains(na)) {
    score = (score + 0.35).clamp(0.0, 1.0);
  }
  return score;
}
