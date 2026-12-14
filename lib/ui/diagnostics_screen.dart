import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/diagnostic_bundle.dart';
import '../core/downloads/source_diagnostics.dart';
import '../core/module/network_health.dart';
import 'widgets.dart';

/// Settings → Diagnostics. Probes every installed plugin's sources through
/// SourceInfoService and shows one report that can be copied in full.
class SourceDiagnosticsScreen extends StatefulWidget {
  const SourceDiagnosticsScreen({super.key});

  @override
  State<SourceDiagnosticsScreen> createState() => _SourceDiagnosticsScreenState();
}

class _SourceDiagnosticsScreenState extends State<SourceDiagnosticsScreen> {
  final List<PluginSourceDiagnostics> _plugins = <PluginSourceDiagnostics>[];
  bool _running = false;
  bool _closed = false;
  String? _current;
  DateTime? _generatedAt;
  int _elapsedMs = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _run();
    });
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  SourceDiagnosticsReport get _report => SourceDiagnosticsReport(
        generatedAt: _generatedAt ?? DateTime.now(),
        plugins: List<PluginSourceDiagnostics>.from(_plugins),
        elapsedMs: _elapsedMs,
      );

  Future<void> _run() async {
    if (_running) return;
    setState(() {
      _running = true;
      _current = null;
      _plugins.clear();
      _generatedAt = DateTime.now();
      _elapsedMs = 0;
    });
    final runner = SourceDiagnosticsRunner(context.read<AppState>());
    try {
      final report = await runner.run(
        isCancelled: () => _closed,
        onPluginStart: (name) {
          if (mounted) setState(() => _current = name);
        },
        onPluginDone: (result) {
          if (mounted) setState(() => _plugins.add(result));
          context.read<AppState>().recordModuleHealth(result);
        },
      );
      if (!mounted) return;
      setState(() {
        _running = false;
        _current = null;
        _plugins
          ..clear()
          ..addAll(report.plugins);
        _generatedAt = report.generatedAt;
        _elapsedMs = report.elapsedMs;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _current = null;
      });
      showSnack(context, 'Diagnostics failed: $error');
    }
  }

  Future<void> _copy() async {
    if (_plugins.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _report.toText()));
    if (!mounted) return;
    showSnack(context, 'Diagnostics report copied.');
  }

  Future<void> _exportBundle() async {
    try {
      final state = context.read<AppState>();
      final text = await DiagnosticBundle.build(
        state: state,
        sourceReport: _plugins.isEmpty ? null : _report,
      );
      final path = await DiagnosticBundle.writeToFile(text);
      await Clipboard.setData(ClipboardData(text: path));
      if (!mounted) return;
      showSnack(context, 'Diagnostic bundle saved: $path (path copied)');
    } on Object catch (error) {
      if (!mounted) return;
      showSnack(context, 'Export failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Source diagnostics'),
        actions: [
          IconButton(
            tooltip: 'Copy report',
            onPressed: _plugins.isEmpty ? null : _copy,
            icon: const Icon(Icons.copy_outlined),
          ),
          IconButton(
            tooltip: 'Export diagnostic bundle',
            onPressed: _exportBundle,
            icon: const Icon(Icons.file_download_outlined),
          ),
          IconButton(
            tooltip: 'Run again',
            onPressed: _running ? null : _run,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_running) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(
              _running
                  ? (_current == null ? 'Preparing…' : 'Probing $_current…')
                  : 'Probed ${report.sourceCount} sources across '
                      '${report.plugins.length} plugins'
                      '${_elapsedMs > 0 ? ' in ${(_elapsedMs / 1000).toStringAsFixed(1)} s' : ''}.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          Expanded(
            flex: 2,
            child: _plugins.isEmpty
                ? Center(
                    child: Text(
                      _running ? 'Starting…' : 'No plugins installed.',
                      style: const TextStyle(color: Colors.white54),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                    itemCount: _plugins.length,
                    itemBuilder: (context, index) => PluginDiagnosticsCard(
                      result: _plugins[index],
                    ),
                  ),
          ),
          if (NetworkRequestLog.entries.isNotEmpty) ...[
            const Divider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                'Failed module requests',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                itemCount: NetworkRequestLog.entries.length,
                itemBuilder: (context, index) {
                  final e = NetworkRequestLog.entries[index];
                  return ListTile(
                    dense: true,
                    title: Text(
                      '${e.module} · ${e.host}',
                      style: const TextStyle(fontSize: 12),
                    ),
                    subtitle: Text(
                      '${e.time.toIso8601String()} · ${e.reason}',
                      style: const TextStyle(fontSize: 10.5),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class PluginDiagnosticsCard extends StatelessWidget {
  const PluginDiagnosticsCard({super.key, required this.result});

  final PluginSourceDiagnostics result;

  @override
  Widget build(BuildContext context) {
    final hasError = result.error.isNotEmpty;
    final color =
        result.hasFailure ? Colors.redAccent : const Color(0xFF39D2A4);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  result.hasFailure
                      ? Icons.error_outline
                      : Icons.check_circle_outline,
                  size: 18,
                  color: color,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    result.name,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              '${result.pluginId}'
              '${result.version.isEmpty ? '' : ' · v${result.version}'}',
              style: const TextStyle(fontSize: 11, color: Colors.white54),
            ),
            if (result.itemTitle.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'Item: ${result.itemTitle}'
                '${result.episodeLabel.isEmpty ? '' : ' · ${result.episodeLabel}'}',
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
            ],
            if (hasError) ...[
              const SizedBox(height: 6),
              Text(
                result.error,
                style: const TextStyle(fontSize: 12, color: Colors.redAccent),
              ),
            ] else if (result.sources.isEmpty) ...[
              const SizedBox(height: 6),
              const Text(
                'The plugin returned no sources.',
                style: TextStyle(fontSize: 12, color: Colors.redAccent),
              ),
            ] else ...[
              const SizedBox(height: 8),
              for (final source in result.sources) _SourceRow(report: source),
            ],
          ],
        ),
      ),
    );
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({required this.report});

  final SourceProbeReport report;

  @override
  Widget build(BuildContext context) {
    final facts = <String>[
      if (report.host.isNotEmpty) report.host,
      report.isHls ? 'HLS' : 'file',
      if (report.size.isNotEmpty) report.size,
      if (report.elapsedMs > 0) '${report.elapsedMs} ms',
    ];
    final detail = report.ok
        ? (report.reason.isNotEmpty
            ? report.reason
            : (report.bytes <= 0 ? 'Size unknown' : ''))
        : [
            report.status,
            if (report.reason.isNotEmpty) report.reason,
            if (report.result?.profileIndex != null)
              'profile ${report.result!.profileIndex}',
          ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            report.ok ? Icons.check : Icons.close,
            size: 15,
            color: report.ok ? const Color(0xFF39D2A4) : Colors.redAccent,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [report.quality, if (report.server.isNotEmpty) report.server]
                      .join(' · '),
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  facts.join(' · '),
                  style: const TextStyle(fontSize: 11, color: Colors.white54),
                ),
                if (detail.isNotEmpty)
                  Text(
                    detail,
                    style: TextStyle(
                      fontSize: 11,
                      color: report.ok ? Colors.white38 : Colors.redAccent,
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
