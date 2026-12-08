import 'dart:async';

import '../app_state.dart';
import '../db/app_database.dart';
import '../format.dart';
import '../models.dart';
import '../plugin/plugin.dart';
import 'size_probe.dart';

/// One source's probe result inside a diagnostics run.
class SourceProbeReport {
  const SourceProbeReport({required this.source, this.result, this.error = ''});

  final StreamSource source;
  final ProbeResult? result;

  /// Set when the probe itself threw instead of returning a classified result.
  final String error;

  String get host {
    final probed = result?.host ?? '';
    if (probed.isNotEmpty) return probed;
    return Uri.tryParse(source.url)?.host ?? '';
  }

  String get status => result?.status ?? 'unreachable';
  String get reason => result?.reason ?? (error.isEmpty ? 'Probe failed' : error);
  bool get ok => result?.ok ?? false;
  int get bytes => result?.total ?? 0;
  bool get isEstimate => result?.isEstimate ?? false;
  int get elapsedMs => result?.elapsedMs ?? 0;
  bool get isHls => source.isHls;

  String get quality => source.quality.trim().isEmpty ? 'auto' : source.quality.trim();
  String get server => (source.serverName ?? '').trim();

  /// Known size only; empty when the probe could not determine one. Reason
  /// already carries "Size unknown" in that case, so the two never stack.
  String get size => bytes > 0
      ? (result?.sizeLabel ?? '${isEstimate ? '~' : ''}${formatBytes(bytes)}')
      : '';

  /// Human line used by both the screen and the pasted report. Never includes
  /// the full URL, which can carry an expiring token: only the host.
  String get summary {
    final parts = <String>[
      quality,
      if (server.isNotEmpty) server,
      if (host.isNotEmpty) host,
      isHls ? 'HLS' : 'file',
      if (size.isNotEmpty) size,
    ];
    final detail = reason.trim();
    if (ok) {
      final tail = <String>[
        if (detail.isNotEmpty) detail else if (bytes <= 0) 'size unknown',
        if (elapsedMs > 0) '$elapsedMs ms',
      ];
      return [parts.join(' · '), ...tail].join(' · ');
    }
    final profile = result?.profileIndex;
    return [
      parts.join(' · '),
      status,
      if (detail.isNotEmpty) detail,
      if (profile != null) 'profile $profile',
      if (elapsedMs > 0) '$elapsedMs ms',
    ].join(' · ');
  }

  String get reportLine => '${ok ? '[OK]  ' : '[FAIL]'} $summary';
}

/// Every source one installed plugin returned for its representative title,
/// plus any failure that stopped the plugin from producing sources at all.
class PluginSourceDiagnostics {
  const PluginSourceDiagnostics({
    required this.pluginId,
    required this.name,
    this.version = '',
    this.itemTitle = '',
    this.episodeLabel = '',
    this.sources = const <SourceProbeReport>[],
    this.error = '',
    this.elapsedMs = 0,
  });

  final String pluginId;
  final String name;
  final String version;
  final String itemTitle;
  final String episodeLabel;
  final List<SourceProbeReport> sources;
  final String error;
  final int elapsedMs;

  int get okCount => sources.where((s) => s.ok).length;
  int get failedCount => sources.length - okCount;
  bool get hasFailure => error.isNotEmpty || failedCount > 0;
}

/// One pasteable report covering every installed plugin.
class SourceDiagnosticsReport {
  SourceDiagnosticsReport({
    required this.generatedAt,
    List<PluginSourceDiagnostics>? plugins,
    this.elapsedMs = 0,
  }) : plugins = plugins ?? <PluginSourceDiagnostics>[];

  final DateTime generatedAt;
  final List<PluginSourceDiagnostics> plugins;
  int elapsedMs;

  int get sourceCount => plugins.fold(0, (sum, p) => sum + p.sources.length);
  int get okCount => plugins.fold(0, (sum, p) => sum + p.okCount);
  int get failedPluginCount => plugins.where((p) => p.error.isNotEmpty).length;

  String toText() {
    final buffer = StringBuffer()
      ..writeln('Vesper source diagnostics')
      ..writeln('generated: ${generatedAt.toIso8601String()}')
      ..writeln(
        'plugins: ${plugins.length}'
        '${failedPluginCount > 0 ? ' ($failedPluginCount failed)' : ''}'
        ' · sources: $sourceCount ($okCount OK, ${sourceCount - okCount} not OK)'
        '${elapsedMs > 0 ? ' · $elapsedMs ms' : ''}',
      )
      ..writeln('probe: SourceInfoService, fresh (cache bypassed), '
          '8 s deadline per source')
      ..writeln();

    if (plugins.isEmpty) {
      buffer.writeln('No installed plugins.');
      return buffer.toString();
    }

    for (final plugin in plugins) {
      buffer.writeln('== ${plugin.name} (${plugin.pluginId})'
          '${plugin.version.isEmpty ? '' : ' v${plugin.version}'}');
      if (plugin.itemTitle.isNotEmpty) {
        buffer.writeln(
          'item: ${plugin.itemTitle}'
          '${plugin.episodeLabel.isEmpty ? '' : ' · ${plugin.episodeLabel}'}',
        );
      }
      if (plugin.error.isNotEmpty) {
        buffer.writeln('error: ${plugin.error}'
            '${plugin.elapsedMs > 0 ? ' (${plugin.elapsedMs} ms)' : ''}');
      } else if (plugin.sources.isEmpty) {
        buffer.writeln('error: plugin returned no sources');
      } else {
        buffer.writeln(
          'sources: ${plugin.sources.length} '
          '(${plugin.okCount} OK, ${plugin.failedCount} not OK)',
        );
        for (final source in plugin.sources) {
          buffer.writeln('  ${source.reportLine}');
        }
      }
      buffer.writeln();
    }
    return buffer.toString();
  }
}

typedef _Pick = ({
  MediaItem item,
  Episode? episode,
  List<StreamSource> sources,
});

/// Drives one diagnostics run: for each installed plugin it loads a
/// representative title from Home, asks the module for its sources, and probes
/// every source through [SourceInfoService] with the cache bypassed.
class SourceDiagnosticsRunner {
  SourceDiagnosticsRunner(this.state);

  final AppState state;

  static const Duration _homeTimeout = Duration(seconds: 40);
  static const Duration _detailTimeout = Duration(seconds: 20);
  static const Duration _sourcesTimeout = Duration(seconds: 20);
  static const Duration _pluginTimeout = Duration(seconds: 100);

  /// Runs every installed plugin in turn. [isCancelled] is checked between
  /// plugins so leaving the screen stops the run instead of probing on.
  Future<SourceDiagnosticsReport> run({
    void Function(String pluginName)? onPluginStart,
    void Function(PluginSourceDiagnostics result)? onPluginDone,
    bool Function()? isCancelled,
  }) async {
    final startedAt = DateTime.now();
    final report = SourceDiagnosticsReport(generatedAt: startedAt);
    for (final module in List<InstalledModule>.from(state.installed)) {
      if (isCancelled?.call() ?? false) break;
      onPluginStart?.call(module.name);
      final result = await _runPlugin(module);
      report.plugins.add(result);
      onPluginDone?.call(result);
    }
    report.elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
    return report;
  }

  /// Probes a single installed module. Reusable by health surfaces that need
  /// per-module status without running the whole diagnostics report.
  Future<PluginSourceDiagnostics> probeModule(InstalledModule module) =>
      _runPlugin(module);

  Future<PluginSourceDiagnostics> _runPlugin(InstalledModule module) async {
    final stopwatch = Stopwatch()..start();
    _Pick pick;
    try {
      pick = await state
          .withRuntime(module, (runtime) async {
            final sections = await runtime.homeSections().timeout(_homeTimeout);
            ContentItem? item;
            for (final section in sections) {
              if (section.items.isNotEmpty) {
                item = section.items.first;
                break;
              }
            }
            if (item == null) {
              throw StateError('No home items returned');
            }
            final media = MediaItem(
              id: item.id,
              title: item.title,
              subtitle: item.subtitle,
              poster: item.poster,
              payload: <String, dynamic>{
                'href': item.id,
                'title': item.title,
              },
            );
            Episode? episode;
            try {
              final detail = await runtime.detail(media).timeout(_detailTimeout);
              if (detail.episodes.isNotEmpty) episode = detail.episodes.first;
            } on Object {
              // Movies and some modules have no detail step; sources still work.
            }
            List<StreamSource> sources;
            try {
              sources = await runtime
                  .sources(media, episode: episode)
                  .timeout(_sourcesTimeout);
            } on Object {
              if (episode == null) rethrow;
              episode = null;
              sources = await runtime.sources(media).timeout(_sourcesTimeout);
            }
            return (
              item: media,
              episode: episode,
              sources: List<StreamSource>.from(sources),
            );
          })
          .timeout(_pluginTimeout);
    } on Object catch (error) {
      return PluginSourceDiagnostics(
        pluginId: module.moduleId,
        name: module.name,
        version: module.version,
        error: _cleanError(error),
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
    }

    final reports = await Future.wait(
      pick.sources.map((source) => _probeSource(module.moduleId, source)),
    );
    return PluginSourceDiagnostics(
      pluginId: module.moduleId,
      name: module.name,
      version: module.version,
      itemTitle: pick.item.title,
      episodeLabel: _episodeLabel(pick.episode),
      sources: reports,
      elapsedMs: stopwatch.elapsedMilliseconds,
    );
  }

  Future<SourceProbeReport> _probeSource(
    String pluginId,
    StreamSource source,
  ) async {
    try {
      final result = await SourceInfoService.instance.info(
        SourceProbeRequest(
          url: source.url,
          headers: source.headers,
          isHls: source.isHls,
          label: [source.quality, source.serverName]
              .where((s) => s != null && s.trim().isNotEmpty)
              .join(' '),
          quality: source.quality,
          pluginId: pluginId,
        ),
        refresh: true,
      );
      return SourceProbeReport(source: source, result: result);
    } on Object catch (error) {
      return SourceProbeReport(source: source, error: _cleanError(error));
    }
  }

  static String _episodeLabel(Episode? episode) {
    if (episode == null) return '';
    final code = [
      if (episode.season > 0) 'S${episode.season}',
      if (episode.number > 0) 'E${episode.number}',
    ].join();
    final title = episode.title.trim();
    if (code.isEmpty) return title;
    return title.isEmpty ? code : '$code $title';
  }

  static String _cleanError(Object error) {
    if (error is TimeoutException) return 'Timed out';
    if (error is StateError) return error.message.toString();
    return error.toString().replaceFirst('Exception: ', '');
  }
}
