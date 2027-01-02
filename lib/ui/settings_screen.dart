import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:open_file/open_file.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/crash_log.dart';
import '../core/diagnostic_bundle.dart';
import '../core/models.dart';
import '../core/deep_link.dart';
import '../core/telemetry.dart';
import '../core/feature_flags.dart';
import 'diagnostics_screen.dart';
import '../core/update/update_controller.dart';
import 'modules_screen.dart';
import 'update_check_row.dart';
import 'stremio_sources_panel.dart';
import 'widgets.dart';
import 'splash_screen.dart';

/// Slider for how many downloads transfer at once (1–8). It keeps the dragged
/// value locally so the slider follows the finger smoothly and only writes the
/// setting once the finger is lifted.
class _ConcurrencySetting extends StatefulWidget {
  const _ConcurrencySetting();

  @override
  State<_ConcurrencySetting> createState() => _ConcurrencySettingState();
}

class _ConcurrencySettingState extends State<_ConcurrencySetting> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final value = _dragValue ?? state.downloadConcurrency.toDouble();
    final count = value.round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          title: const Text('Simultaneous downloads'),
          subtitle: Text(
            '$count download${count == 1 ? '' : 's'} at a time. '
            'Higher is faster; lower saves data and battery.',
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              const Text('1'),
              Expanded(
                child: Slider(
                  value: value,
                  min: 1,
                  max: 8,
                  divisions: 7,
                  label: '$count',
                  onChanged: (v) {
                    setState(() => _dragValue = v);
                    state.setDownloadConcurrency(v.round());
                  },
                  onChangeEnd: (v) {
                    if (mounted) setState(() => _dragValue = null);
                  },
                ),
              ),
              const Text('8'),
            ],
          ),
        ),
      ],
    );
  }
}

class UpdateSheet extends StatefulWidget {
  const UpdateSheet({super.key, required this.controller});
  final UpdateController controller;

  @override
  State<UpdateSheet> createState() => UpdateSheetState();
}

class UpdateSheetState extends State<UpdateSheet> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _install() async {
    final c = widget.controller;
    final file = c.filePath;
    if (file == null) return;
    // permission
    final status = await Permission.requestInstallPackages.status;
    if (!status.isGranted) {
      final requested = await Permission.requestInstallPackages.request();
      if (!requested.isGranted) {
        if (mounted) {
          showSnack(
            context,
            'Android needs your permission to install updates from Vesper',
          );
        }
        return;
      }
    }
    final result = await OpenFile.open(
      file,
      type: 'application/vnd.android.package-archive',
    );
    if (result.type != ResultType.done && mounted) {
      showSnack(context, 'Could not open installer: ${result.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (c.state == UpdateState.checking) ...[
              const Center(child: VesperLoader(size: 72)),
              const SizedBox(height: 8),
              const Text('Checking…', textAlign: TextAlign.center),
            ] else if (c.state == UpdateState.upToDate) ...[
              const Icon(Icons.check_circle, size: 48, color: Colors.green),
              const SizedBox(height: 8),
              const Text('You\'re on the latest version',
                  textAlign: TextAlign.center),
            ] else if (c.state == UpdateState.failed) ...[
              Text(
                  c.error ??
                      'Couldn\'t check for updates. Check your connection.',
                  textAlign: TextAlign.center),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () => c.check(),
                child: const Text('Retry'),
              ),
            ] else if (c.state == UpdateState.available ||
                c.state == UpdateState.cancelled) ...[
              Text('Update available',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(c.version ?? ''),
              const SizedBox(height: 8),
              if (c.totalBytes > 0)
                Text('${(c.totalBytes / (1024 * 1024)).toStringAsFixed(0)} MB'),
              const SizedBox(height: 8),
              ...c.changelog.map((e) => Text('• $e')),
              const SizedBox(height: 12),
              Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Later'),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: () => c.download(),
                    child: const Text('Download update'),
                  ),
                ],
              ),
            ] else if (c.state == UpdateState.downloading) ...[
              Text('Downloading update',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: c.totalBytes > 0
                    ? (c.bytesReceived / c.totalBytes).clamp(0.0, 1.0)
                    : null,
              ),
              const SizedBox(height: 8),
              Text(
                c.totalBytes > 0
                    ? '${(c.bytesReceived / (1024 * 1024)).toStringAsFixed(1)} MB / ${(c.totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB · ${(c.bytesReceived / c.totalBytes * 100).toStringAsFixed(0)}%'
                    : '${(c.bytesReceived / (1024 * 1024)).toStringAsFixed(1)} MB downloaded',
              ),
              if (c.totalBytes > 0)
                Text('${(c.speed / (1024 * 1024)).toStringAsFixed(1)} MB/s'),
              if (c.eta != null) Text('about ${c.eta!.inSeconds} s left'),
              const SizedBox(height: 8),
              TextButton(
                onPressed: c.cancel,
                child: const Text('Cancel'),
              ),
            ] else if (c.state == UpdateState.verifying) ...[
              const Center(child: VesperLoader(size: 72)),
              const SizedBox(height: 8),
              const Text('Verifying…', textAlign: TextAlign.center),
            ] else if (c.state == UpdateState.ready) ...[
              const Icon(Icons.check_circle, size: 48, color: Colors.green),
              const SizedBox(height: 8),
              Text('Update ${c.version ?? ''} downloaded',
                  textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _install,
                child: const Text('Install now'),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Later'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, this.embedded = false});

  /// True when this screen is a tab inside [Shell], which already draws the
  /// "Settings" app bar.
  final bool embedded;

  Future<void> _showHomeDebug(BuildContext context, AppState state) async {
    final lines = state.homeDebugLines;
    final text = lines.isEmpty
        ? 'No Home load recorded yet. Open Home first.'
        : lines.join('\n');
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Home debug'),
        content: SingleChildScrollView(
          child: SelectableText(
            text,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              Navigator.of(dialogContext).pop();
            },
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _edit(
    BuildContext context,
    String title,
    String current,
    Future<void> Function(String value) onSave,
  ) async {
    final controller = TextEditingController(text: current);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'https://github.com/…'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value == null || value.isEmpty) return;
    await onSave(value);
  }

  Future<void> _checkUpdate(BuildContext context) async {
    final controller = context.read<UpdateController>();
    if (controller.state == UpdateState.idle ||
        controller.state == UpdateState.upToDate ||
        controller.state == UpdateState.failed ||
        controller.state == UpdateState.cancelled) {
      await controller.check();
    }
    if (!context.mounted) return;
    _showUpdateSheet(context, controller);
  }

  void _showUpdateSheet(BuildContext context, UpdateController controller) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => UpdateSheet(controller: controller),
    );
  }

  Future<void> _manageRepositorySources(
    BuildContext context,
    AppState state,
  ) async {
    final controller = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Additional module sources'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final source in state.repositorySources.skip(1))
                SwitchListTile(
                  title: Text(source.url),
                  value: source.enabled,
                  onChanged: (value) =>
                      state.setRepositorySourceEnabled(source.url, value),
                  secondary: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => state.removeRepositorySource(source.url),
                  ),
                ),
              TextField(
                controller: controller,
                decoration: const InputDecoration(
                  hintText: 'https://github.com/owner/repo',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () async {
              final url = controller.text.trim();
              if (url.isEmpty) return;
              try {
                await state.addRepositorySource(url);
                controller.clear();
                if (context.mounted) {
                  showSnack(context, 'Source added.');
                }
              } on Object catch (error) {
                if (context.mounted) showSnack(context, error.toString());
              }
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }

  Future<void> _testRepository(BuildContext context, AppState state) async {
    final controller = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Test repository'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'https://github.com/owner/repo',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('Test'),
          ),
        ],
      ),
    );
    if (url == null || url.isEmpty) return;
    try {
      final snapshot = await state.testRepository(url);
      if (!context.mounted) return;
      showSnack(
        context,
        'Repository OK: ${snapshot.modules.length} modules.',
      );
    } on Object catch (error) {
      if (!context.mounted) return;
      showSnack(context, 'Repository test failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    debugPrint('[Settings] ${DateTime.now().toIso8601String()} build');
    final state = context.watch<AppState>();
    final update = context.watch<UpdateController>();

    return Scaffold(
      appBar: embedded ? null : AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: _grouped([
          if (update.state == UpdateState.downloading ||
              update.state == UpdateState.ready)
            Card(
              child: ListTile(
                title: Text(update.state == UpdateState.ready
                    ? 'Update ready to install'
                    : 'Downloading update'),
                subtitle: update.state == UpdateState.downloading
                    ? LinearProgressIndicator(
                        value: update.totalBytes > 0
                            ? (update.bytesReceived / update.totalBytes)
                                .clamp(0.0, 1.0)
                            : null,
                      )
                    : null,
                onTap: () => _showUpdateSheet(context, update),
              ),
            ),
          const SectionHeader('Preferences'),
          ListTile(
            title: const Text('Module repository'),
            subtitle: Text(
              state.repositoryUrl,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _edit(
              context,
              'Module repository',
              state.repositoryUrl,
              (value) async {
                await state.setSetting('repositoryUrl', value);
                await state.refreshCatalogue();
              },
            ),
          ),
          ListTile(
            title: const Text('Additional module sources'),
            subtitle: Text(
              '${state.repositorySources.length - 1} configured',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.source_outlined),
            onTap: () => _manageRepositorySources(context, state),
          ),
          ListTile(
            title: const Text('Test a repository'),
            subtitle: const Text(
              'Validate a URL and load its catalogue without changing settings.',
            ),
            trailing: const Icon(Icons.science_outlined),
            onTap: () => _testRepository(context, state),
          ),
          for (final status in state.repositorySourceStatuses)
            ListTile(
              dense: true,
              title: Text(
                status.name.isEmpty ? status.url : status.name,
                style: const TextStyle(fontSize: 13),
              ),
              subtitle: Text(
                '${status.url}\n'
                '${status.moduleCount} modules · ${status.error ?? 'OK'}',
                style: const TextStyle(fontSize: 11),
              ),
              isThreeLine: true,
              trailing: Icon(
                status.ok ? Icons.check_circle : Icons.error_outline,
                color: status.ok ? const Color(0xFF39D2A4) : Colors.redAccent,
                size: 18,
              ),
            ),
          ListTile(
            title: const Text('Reload catalogue'),
            subtitle: Text(
              state.snapshot == null
                  ? 'Not loaded'
                  : '${state.snapshot!.modules.length} modules, '
                      '${state.snapshot!.warnings.length} warnings',
            ),
            trailing: state.loadingCatalogue
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: VesperLoader(size: 24),
                  )
                : const Icon(Icons.refresh),
            onTap: state.loadingCatalogue ? null : state.refreshCatalogue,
          ),
          const Divider(),
          const SectionHeader('Stremio add-ons'),
          ListTile(
            leading: const Icon(Icons.ondemand_video),
            title: const Text('Stremio add-ons'),
            subtitle: Text(
              '${state.stremioSources.where((s) => s.hasUrl).length} configured '
              '· ${state.stremioHomeSources.length} Home sources',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const StremioAddonsScreen()),
            ),
          ),
          SwitchListTile(
            title: const Text('Show Secondary Home rows'),
            subtitle: const Text(
              'Streaming Catalogs and TMDB rows on Home. Turn off to hide them.'
            ),
            value: state.showStremioSecondaryHome,
            onChanged: state.setShowStremioSecondaryHome,
          ),
          SwitchListTile(
            title: const Text('Show qualities below 480p and above 1080p'),
            subtitle: const Text(
              'Off: keep only 480p–1080p. On: also list 360p, 4K and others.'
            ),
            value: state.showStremioAllQualities,
            onChanged: state.setShowStremioAllQualities,
          ),
          const Divider(),
          const SectionHeader('Modules'),
          ListTile(
            leading: const Icon(Icons.extension_outlined),
            title: const Text('Install modules'),
            subtitle: const Text(
              'Browse the catalogue and tap a module to install it. '
              'Includes movies and anime TV shows.',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const ModulesScreen()),
            ),
          ),
          SwitchListTile(
            title: const Text('Allow incompatible modules'),
            subtitle: const Text(
              'Install modules built for a newer contract than this build '
              'hosts. They are written for a runtime this app does not have.',
            ),
            value: state.allowIncompatible,
            onChanged: (value) =>
                state.setSetting('allowIncompatible', value ? '1' : '0'),
          ),
          SwitchListTile(
            title: const Text('Allow modules to use the network'),
            subtitle: const Text(
              'When off, installed modules cannot fetch remote data. Use this '
              'to run a module offline or to block its network access.',
            ),
            value: state.moduleNetworkEnabled,
            onChanged: (value) =>
                state.setSetting('moduleNetworkEnabled', value ? '1' : '0'),
          ),
          const Divider(),
          const SectionHeader('Search'),
          SwitchListTile(
            title: const Text('Search suggestions'),
            subtitle: const Text('TMDB suggestions while typing.'),
            value: state.searchSuggestions,
            onChanged: (v) =>
                state.setSetting('search.suggestions', v ? '1' : '0'),
          ),
          SwitchListTile(
            title: const Text('Save search history'),
            subtitle: const Text(
              'Keep the last 50 searches for suggestions. Turning this off '
              'stops new searches being saved.',
            ),
            value: state.saveSearchHistory,
            onChanged: (v) => state.setSetting('search.history', v ? '1' : '0'),
          ),
          ListTile(
            title: const Text('Clear search history'),
            subtitle: const Text('Removes every saved search on this device.'),
            trailing: const Icon(Icons.delete_sweep_outlined),
            onTap: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Clear search history?'),
                  content: const Text(
                    'Every saved search on this device is removed.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Clear'),
                    ),
                  ],
                ),
              );
              if (ok != true || !context.mounted) return;
              await context.read<AppState>().clearSearchHistory();
              if (context.mounted) {
                showSnack(context, 'Search history cleared.');
              }
            },
          ),
          SwitchListTile(
            title: const Text('Group results by plugin'),
            subtitle: const Text(
              'A block per plugin with its own header. Off: one grid with a '
              'plugin badge on each poster.',
            ),
            value: state.groupedSearchResults,
            onChanged: (v) => state.setSetting('search.grouped', v ? '1' : '0'),
          ),
          SwitchListTile(
            title: const Text('New search screen'),
            subtitle: const Text(
              'History, suggestions and grouped results. Turn off to use the '
              'previous search screen.',
            ),
            value: state.searchV2,
            onChanged: (v) => state.setSetting('search.v2', v ? '1' : '0'),
          ),
          ListTile(
            title: const Text('TMDB API key'),
            subtitle: Text(
              state.tmdbApiKey.isEmpty
                  ? 'Not set'
                  : '••••${state.tmdbApiKey.substring(state.tmdbApiKey.length > 4 ? state.tmdbApiKey.length - 4 : 0)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _edit(
              context,
              'TMDB API key',
              state.tmdbApiKey,
              (value) => state.setSetting('tmdbApiKey', value),
            ),
          ),
          const Divider(),
          const SectionHeader('Player'),
          SwitchListTile(
            title: const Text('Auto-rotate in player'),
            subtitle: Text(
              state.playerAutoRotate
                  ? 'Current: ON — the player follows the phone (portrait or '
                      'landscape).'
                  : 'Current: OFF — the player stays landscape.',
            ),
            value: state.playerAutoRotate,
            onChanged: (v) =>
                state.setSetting('player.autoRotate', v ? '1' : '0'),
          ),
          ListTile(
            title: const Text('Video decoding'),
            subtitle: Text(
              switch (state.playerHwdec) {
                'hardware' => 'Current: Hardware (mediacodec-copy)',
                'software' => 'Current: Software (no hardware decoding)',
                _ => 'Current: Auto — hardware when the device supports it',
              },
            ),
            trailing: const Icon(Icons.tune),
            onTap: () async {
              final picked = await showDialog<String>(
                context: context,
                builder: (context) => SimpleDialog(
                  title: const Text('Video decoding'),
                  children: [
                    for (final v in const ['auto', 'hardware', 'software'])
                      SimpleDialogOption(
                        onPressed: () => Navigator.of(context).pop(v),
                        child: Text(
                          v == state.playerHwdec ? '$v  (current)' : v,
                        ),
                      ),
                  ],
                ),
              );
              if (picked != null) {
                await state.setSetting('player.hwdec', picked);
              }
            },
          ),
          SwitchListTile(
            title: const Text('Autoplay next episode'),
            subtitle: const Text(
                'Play the next episode automatically when one ends.'),
            value: state.playerAutoplayNext,
            onChanged: (v) =>
                state.setSetting('player.autoplayNext', v ? '1' : '0'),
          ),
          SwitchListTile(
            title: const Text('Data saver'),
            subtitle:
                const Text('Prefer lower-quality sources to save bandwidth.'),
            value: state.dataSaver,
            onChanged: (v) =>
                state.setSetting('player.dataSaver', v ? '1' : '0'),
          ),
          ListTile(
            title: const Text('Skip-forward seconds'),
            subtitle: Text('Current: ${state.playerSkipIntroSeconds}s'),
            trailing: const Icon(Icons.tune),
            onTap: () async {
              final picked = await showDialog<int>(
                context: context,
                builder: (context) => SimpleDialog(
                  title: const Text('Skip-forward seconds'),
                  children: [
                    for (final v in [0, 10, 30, 60, 85])
                      SimpleDialogOption(
                        onPressed: () => Navigator.of(context).pop(v),
                        child: Text(v == state.playerSkipIntroSeconds
                            ? '$v  (current)'
                            : '$v'),
                      ),
                  ],
                ),
              );
              if (picked != null) {
                await state.setSetting('player.skipIntroSeconds', '$picked');
              }
            },
          ),
          ListTile(
            title: const Text('Hold-for-speed value'),
            subtitle: Text('Speed while holding: ${state.playerHoldSpeed}x'),
            trailing: const Icon(Icons.tune),
            onTap: () async {
              final picked = await showDialog<double>(
                context: context,
                builder: (context) => SimpleDialog(
                  title: const Text('Hold-for-speed value'),
                  children: [
                    for (final v in [1.5, 2.0, 2.5, 3.0])
                      SimpleDialogOption(
                        onPressed: () => Navigator.of(context).pop(v),
                        child: Text(v == state.playerHoldSpeed
                            ? '$v  (current)'
                            : '$v'),
                      ),
                  ],
                ),
              );
              if (picked != null) {
                await state.setSetting('player.holdSpeed', '$picked');
              }
            },
          ),
          ListTile(
            title: const Text('Preferred audio language'),
            subtitle: Text(state.preferredAudioLang.isEmpty
                ? 'Auto'
                : state.preferredAudioLang),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _edit(
              context,
              'Preferred audio language',
              state.preferredAudioLang,
              (value) => state.setSetting('player.audioLang', value),
            ),
          ),
          ListTile(
            title: const Text('Preferred subtitle language'),
            subtitle: Text(state.preferredSubtitleLang.isEmpty
                ? 'Off'
                : state.preferredSubtitleLang),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _edit(
              context,
              'Preferred subtitle language',
              state.preferredSubtitleLang,
              (value) => state.setSetting('player.subtitleLang', value),
            ),
          ),
          SwitchListTile(
            title: const Text('Subtitle background'),
            subtitle: const Text('Show a dark background behind subtitles.'),
            value: state.playerSubtitleBg,
            onChanged: (v) =>
                state.setSetting('player.subtitleBg', v ? '1' : '0'),
          ),
          const Divider(),
          const SectionHeader('Downloads'),
          SwitchListTile(
            title: const Text('Queue on Wi-Fi only'),
            subtitle: const Text(
              'Park the queue until a Wi-Fi connection is available.',
            ),
            value: state.wifiOnly,
            onChanged: (value) =>
                state.setSetting('wifiOnly', value ? '1' : '0'),
          ),
          const _ConcurrencySetting(),
          SwitchListTile(
            title: const Text('Compact downloads layout'),
            subtitle: const Text(
              'Grouped episodes with one action per row. Turn off to use the '
              'previous downloads screen.',
            ),
            value: state.downloadsV2,
            onChanged: (value) =>
                state.setSetting('downloads.v2', value ? '1' : '0'),
          ),
          ListTile(
            title: const Text('Download'),
            subtitle: Text(
              switch (state.downloadAudio) {
                'dub' => 'English dub',
                'both' => 'Both: original + English dub',
                _ => 'Original + subtitles',
              },
            ),
            trailing: const Icon(Icons.language),
            onTap: () async {
              const choices = <(String, String)>[
                ('original', 'Original + subtitles'),
                ('dub', 'English dub'),
                ('both', 'Both (two files)'),
              ];
              final picked = await showDialog<String>(
                context: context,
                builder: (context) => SimpleDialog(
                  title: const Text('Download'),
                  children: [
                    for (final (value, label) in choices)
                      SimpleDialogOption(
                        onPressed: () => Navigator.of(context).pop(value),
                        child: Text(
                          value == state.downloadAudio
                              ? '$label  (current)'
                              : label,
                        ),
                      ),
                  ],
                ),
              );
              if (picked != null) {
                await state.setSetting('download.audio', picked);
              }
            },
          ),
          ListTile(
            title: const Text('Default download quality'),
            subtitle: Text('Used for bulk downloads: ${state.defaultQuality}'),
            trailing: const Icon(Icons.tune),
            onTap: () async {
              const choices = ['320', '480', '720', '1080', 'auto'];
              final picked = await showDialog<String>(
                context: context,
                builder: (context) => SimpleDialog(
                  title: const Text('Default download quality'),
                  children: [
                    for (final q in choices)
                      SimpleDialogOption(
                        onPressed: () => Navigator.of(context).pop(q),
                        child: Text(
                            q == state.defaultQuality ? '$q  (current)' : q),
                      ),
                  ],
                ),
              );
              if (picked != null) {
                await state.setSetting('defaultQuality', picked);
              }
            },
          ),
          ListTile(
            title: const Text('Download location'),
            subtitle: Text(
              state.downloadDir.isEmpty
                  ? 'Default app storage (private)'
                  : state.downloadDir,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.folder_outlined),
            onTap: () => state.changeDownloadLocation(context),
          ),
          ListTile(
            title: const Text('Delete orphaned files'),
            subtitle: const Text(
              'Removes files in the download folder that no queue row points at.',
            ),
            trailing: const Icon(Icons.cleaning_services_outlined),
            onTap: () async {
              final removed = await state.pruneDownloads();
              if (!context.mounted) return;
              showSnack(context, 'Removed $removed file(s).');
            },
          ),
          const Divider(),
          const SectionHeader('Tools'),
          if (kSourceDiagnostics) ...[
            const Divider(),
            const SectionHeader('Diagnostics'),
            ListTile(
              leading: const Icon(Icons.troubleshoot_outlined),
              title: const Text('Plugin source diagnostics'),
              subtitle: const Text(
                'Probe every installed plugin\'s sources through the shared '
                'source service and copy one report.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SourceDiagnosticsScreen(),
                ),
              ),
            ),
          ],
          const Divider(),
          const SectionHeader('Plugins'),
          SwitchListTile(
            title: const Text('Backup plugins'),
            subtitle: const Text(
              'If the primary plugin fails or returns nothing, try the other '
              'installed plugins for the same title. Both stay installed.',
            ),
            value: state.backupPlugins,
            onChanged: state.setBackupPlugins,
          ),
          ListTile(
            leading: const Icon(Icons.swap_vert),
            title: const Text('Plugin priority'),
            subtitle: Text(
              state.pluginsByPriority.isEmpty
                  ? 'No plugins installed'
                  : '${state.pluginsByPriority.length} plugin(s); '
                      '${state.pluginsByPriority.first.name} is asked first',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _showPluginPriority(context, state),
          ),
          const Divider(),
          const SectionHeader('Backup'),
          ListTile(
            title: const Text('App version'),
            subtitle: FutureBuilder<PackageInfo>(
              future: PackageInfo.fromPlatform(),
              builder: (context, snap) => Text(
                snap.hasData
                    ? '${snap.data!.version}+${snap.data!.buildNumber}'
                    : '…',
              ),
            ),
            onTap: () => _showHomeDebug(context, state),
          ),
          ListTile(
            title: const Text('Last backup'),
            subtitle: Text(state.settings['lastBackupAt'] ?? 'Never'),
          ),
          ListTile(
            title: const Text('Back up now'),
            subtitle: const Text(
                'Save settings, library and progress to a JSON file.'),
            trailing: const Icon(Icons.save_alt),
            onTap: () async {
              try {
                final path = await context.read<AppState>().exportBackup();
                final bytes = await File(path).readAsBytes();
                final dynamic picked = await FilePicker.saveFile(
                  dialogTitle: 'Save backup',
                  fileName: 'vesper_backup.json',
                  bytes: bytes,
                );
                final String? pickedPath = picked == null
                    ? null
                    : (picked is Uri ? picked.toFilePath() : picked.toString());
                if (pickedPath != null && pickedPath.isNotEmpty) {
                  await File(path).copy(pickedPath);
                }
                if (context.mounted) {
                  showSnack(context, 'Backup saved to ${pickedPath ?? path}');
                }
              } on Object catch (e) {
                if (context.mounted) showSnack(context, e.toString());
              }
            },
          ),
          ListTile(
            title: const Text('Import backup'),
            subtitle: const Text(
                'Restore settings, library and progress from a JSON file.'),
            trailing: const Icon(Icons.restore),
            onTap: () async {
              final picked = await FilePicker.pickFiles(type: FileType.any);
              final path = picked.isNotEmpty ? picked.single.path : null;
              if (path == null) return;
              if (!context.mounted) return;
              final confirm = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Restore backup?'),
                  content: const Text(
                    'This overwrites current settings, library and progress. '
                    'Downloads are not affected.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(true),
                      child: const Text('Restore'),
                    ),
                  ],
                ),
              );
              if (confirm != true || !context.mounted) return;
              try {
                final result =
                    await context.read<AppState>().importBackup(File(path));
                if (context.mounted) showSnack(context, result);
              } on Object catch (e) {
                if (context.mounted) showSnack(context, e.toString());
              }
            },
          ),
          const _TelemetryToggle(),
          ListTile(
            title: const Text('Open deep link'),
            subtitle: const Text('Paste a vesper:// link to open a title.'),
            trailing: const Icon(Icons.link),
            onTap: () async {
              final controller = TextEditingController();
              final link = await showDialog<String>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Open deep link'),
                  content: TextField(
                    controller: controller,
                    decoration: const InputDecoration(
                      hintText: 'vesper://module/.../item/...',
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                    TextButton(
                      onPressed: () =>
                          Navigator.of(context).pop(controller.text.trim()),
                      child: const Text('Open'),
                    ),
                  ],
                ),
              );
              if (link == null || link.isEmpty) return;
              if (DeepLink.parse(link) == null) {
                if (context.mounted) {
                  showSnack(context, 'Not a valid vesper:// link.');
                }
                return;
              }
              if (!context.mounted) return;
              Navigator.of(context).pushNamed(link);
            },
          ),
          ListTile(
            title: const Text('Crash log'),
            subtitle:
                const Text('View local error log captured on this device.'),
            trailing: const Icon(Icons.bug_report_outlined),
            onTap: () async {
              final text = await CrashLog.read();
              if (!context.mounted) return;
              await showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Crash log'),
                  content: SingleChildScrollView(
                    child: SelectableText(
                      text.isEmpty ? 'No errors recorded.' : text,
                      style: const TextStyle(
                          fontFamily: 'monospace', fontSize: 11),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: text));
                        if (context.mounted) {
                          showSnack(context, 'Crash log copied.');
                        }
                      },
                      child: const Text('Copy'),
                    ),
                    TextButton(
                      onPressed: () async {
                        try {
                          final path = await DiagnosticBundle.writeToFile(text);
                          await Clipboard.setData(ClipboardData(text: path));
                          if (context.mounted) {
                            showSnack(context, 'Crash log saved: $path (path copied)');
                          }
                        } on Object catch (e) {
                          if (context.mounted) {
                            showSnack(context, 'Save failed: $e');
                          }
                        }
                      },
                      child: const Text('Save'),
                    ),
                    TextButton(
                      onPressed: () async {
                        await CrashLog.clear();
                        if (context.mounted) Navigator.of(context).pop();
                      },
                      child: const Text('Clear'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              );
            },
          ),
          const Divider(),
          const SectionHeader('Updates'),
          ListTile(
            title: const Text('Update manifest'),
            subtitle: Text(
              state.updateUrl,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _edit(
              context,
              'Update manifest URL',
              state.updateUrl,
              (value) => state.setSetting('updateUrl', value),
            ),
          ),
          UpdateCheckRow(
            state: state,
            update: update,
            onCheck: () => _checkUpdate(context),
          ),
          const Divider(),
          const SectionHeader('About'),
          ListTile(
            title: const Text('Splash preview'),
            subtitle: const Text('Preview the intro animation.'),
            trailing: const Icon(Icons.play_circle_outline),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SplashPreviewScreen()),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              'Synthra is a client for a module catalogue. It ships no '
              'media and hosts nothing.\n\n'
              'Installed modules are third-party code. This build verifies a '
              'package against its published SHA-256, which proves the download '
              'matches the catalogue - not who published it.\n\n'
              'Running a module also depends on Contract V4, which is not '
              'documented publicly. See docs/CONTRACT-V4.md in the repository.\n\n'
              'Current version: 0.5.78+10848',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: Colors.white54,
              ),
            ),
          ),
        ]),
      ),
    );
  }

  /// Turns the flat settings list into one rounded card per section. A
  /// [Divider] marks where a section ends; a [SectionHeader] sits above its
  /// card.
  static List<Widget> _grouped(List<Widget> items) {
    final out = <Widget>[];
    var group = <Widget>[];
    void flush() {
      if (group.isEmpty) return;
      out.add(Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Material(
          color: const Color(0xFF0A2936),
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: group,
          ),
        ),
      ));
      group = <Widget>[];
    }

    for (final item in items) {
      if (item is Divider || item is SectionHeader) {
        flush();
        if (item is SectionHeader) out.add(item);
      } else {
        group.add(item);
      }
    }
    flush();
    return out;
  }
}

class _TelemetryToggle extends StatefulWidget {
  const _TelemetryToggle();

  @override
  State<_TelemetryToggle> createState() => _TelemetryToggleState();
}

class _TelemetryToggleState extends State<_TelemetryToggle> {
  bool _enabled = false;

  @override
  void initState() {
    super.initState();
    Telemetry.isEnabled().then((v) {
      if (mounted) setState(() => _enabled = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      title: const Text('Opt-in crash & playback telemetry'),
      subtitle: const Text(
        'Records playback failures to the local crash log. Nothing leaves '
        'this device.',
      ),
      value: _enabled,
      onChanged: (v) async {
        await Telemetry.setEnabled(v);
        if (mounted) setState(() => _enabled = v);
      },
    );
  }
}

/// Bottom sheet for drag-to-reorder plugin priority. The first plugin is asked
/// first when a title is routed; the rest back it up in order.
void _showPluginPriority(BuildContext context, AppState state) {
  final plugins = state.pluginsByPriority;
  final ids = plugins.map((m) => m.moduleId).toList();
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(sheetContext).size.height * 0.6,
        child: StatefulBuilder(
          builder: (context, setLocal) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text(
                  'Plugin priority',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(
                  'The first plugin is asked first. If it fails or returns '
                  'nothing, the rest are tried in this order.',
                  style: TextStyle(color: Colors.white54, fontSize: 12.5),
                ),
              ),
              Expanded(
                child: ids.isEmpty
                    ? const Center(
                        child: Text(
                          'No plugins installed',
                          style: TextStyle(color: Colors.white54),
                        ),
                      )
                    : ReorderableListView.builder(
                        itemCount: ids.length,
                        onReorderItem: (oldIndex, newIndex) {
                          setLocal(() {
                            final moved = ids.removeAt(oldIndex);
                            ids.insert(newIndex, moved);
                          });
                          state.setPluginPriority(ids);
                        },
                        itemBuilder: (context, index) {
                          final module = plugins.firstWhere(
                            (m) => m.moduleId == ids[index],
                            orElse: () => plugins[index],
                          );
                          final secondary =
                              state.isSecondaryModule(module.moduleId);
                          return ListTile(
                            key: ValueKey(ids[index]),
                            leading: const Icon(Icons.drag_handle),
                            title: Text(
                              moduleDisplayName(
                                module.name,
                                version: module.version,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              secondary
                                  ? 'Secondary repository'
                                  : 'Primary repository',
                            ),
                            trailing: Icon(
                              module.enabled
                                  ? Icons.check_circle
                                  : Icons.remove_circle_outline,
                              color: module.enabled
                                  ? const Color(0xFF39D2A4)
                                  : Colors.white38,
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
