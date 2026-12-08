import 'dart:async';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../core/downloads/subtitle_helpers.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/db/app_database.dart';
import '../core/downloads/download_presentation.dart';
import '../core/downloads/download_service.dart';
import '../core/downloads/free_space.dart';
import '../core/format.dart';
import '../core/models.dart';
import 'player_screen.dart';
import 'widgets.dart';

/// The Downloads tab. The compact layout is behind `downloadsV2` (Settings →
/// Downloads → "Compact downloads layout"); turning it off restores the
/// previous screen, which is kept intact below.
class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key, this.onBrowse});

  /// Switches to the Search tab from the empty state.
  final VoidCallback? onBrowse;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (!state.downloadsV2) return const _LegacyDownloadsView();
    return _DownloadsV2(onBrowse: onBrowse);
  }
}

/// The single ⋮ menu for the tab. It lives in the shell's app bar because that
/// is the screen's only header, so no second "Downloads" title is drawn.
Future<void> showDownloadsOverflowMenu(BuildContext context) async {
  final state = context.read<AppState>();
  final box = context.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (box == null || overlay == null) return;
  final position = RelativeRect.fromRect(
    Rect.fromPoints(
      box.localToGlobal(Offset.zero, ancestor: overlay),
      box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
    ),
    Offset.zero & overlay.size,
  );
  final items = state.downloadList;
  final running = items.where((e) => e.status == 'running').length;
  final waiting =
      items.where((e) => e.status == 'paused' || e.status == 'failed').length;

  final choice = await showMenu<String>(
    context: context,
    position: position,
    items: [
      PopupMenuItem(
        value: 'pause',
        enabled: running > 0,
        child: const ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.pause_circle_outline),
          title: Text('Pause all'),
        ),
      ),
      PopupMenuItem(
        value: 'resume',
        enabled: waiting > 0,
        child: const ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.play_circle_outline),
          title: Text('Resume all'),
        ),
      ),
      const PopupMenuItem(
        value: 'cancel',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.stop_circle_outlined, color: Colors.redAccent),
          title: Text('Cancel all'),
        ),
      ),
      const PopupMenuItem(
        value: 'clean',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.cleaning_services_outlined),
          title: Text('Clean up'),
        ),
      ),
      const PopupMenuItem(
        value: 'merge',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.merge_type),
          title: Text('Merge old downloads'),
        ),
      ),
      const PopupMenuItem(
        value: 'location',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.folder_outlined),
          title: Text('Download location'),
        ),
      ),
    ],
  );
  if (choice == null || !context.mounted) return;

  switch (choice) {
    case 'pause':
      await state.pauseAllDownloads();
      if (context.mounted) showSnack(context, 'Paused $running download(s).');
      break;
    case 'resume':
      await state.resumeAllDownloads();
      if (context.mounted) showSnack(context, 'Resumed $waiting download(s).');
      break;
    case 'cancel':
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Cancel all downloads?'),
          content: const Text(
            'Every queued and in-progress download stops at once. '
            'Finished files are kept.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep downloading'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Cancel all'),
            ),
          ],
        ),
      );
      if (ok == true) {
        await state.cancelAllDownloads();
        if (context.mounted) showSnack(context, 'Canceled all downloads.');
      }
      break;
    case 'clean':
      final removed = await state.pruneDownloads();
      if (context.mounted) {
        showSnack(context, 'Removed $removed orphaned download(s).');
      }
      break;
    case 'merge':
      final merged = await state.mergeOldDownloads();
      if (context.mounted) {
        showSnack(context, 'Merged $merged old download(s).');
      }
      break;
    case 'location':
      await state.changeDownloadLocation(context);
      break;
  }
}

// ---------------------------------------------------------------------------
// V2 layout
// ---------------------------------------------------------------------------

class _DownloadsV2 extends StatefulWidget {
  const _DownloadsV2({this.onBrowse});

  final VoidCallback? onBrowse;

  @override
  State<_DownloadsV2> createState() => _DownloadsV2State();
}

class _DownloadsV2State extends State<_DownloadsV2> {
  static const Duration _frame = Duration(milliseconds: 250);

  late final AppState _state;
  String _filter = 'all';
  bool _selectMode = false;
  final Set<String> _selected = <String>{};
  final Set<String> _pendingDelete = <String>{};
  final Map<String, Timer> _deleteTimers = <String, Timer>{};
  Timer? _batchDeleteTimer;
  List<DownloadEntry> _batchDeleteEntries = const [];
  final Map<String, bool> _groupOpen = <String, bool>{};
  final Set<String> _expandedRows = <String>{};

  Timer? _throttle;
  int _lastBuild = 0;

  int _usedBytes = 0;
  int _doneBytes = 0;
  int _activeBytes = 0;
  int? _freeBytes;
  bool _diskLoaded = false;
  DateTime _lastDiskRead = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _state = context.read<AppState>();
    _state.addListener(_onChanged);
    unawaited(_readDisk());
  }

  @override
  void dispose() {
    _state.removeListener(_onChanged);
    _throttle?.cancel();
    for (final timer in _deleteTimers.values) {
      timer.cancel();
    }
    super.dispose();
  }

  /// Four rebuilds per second at most: the engine reports progress far more
  /// often than that, and repainting more only prints the same numbers.
  void _onChanged() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final elapsed = now - _lastBuild;
    if (elapsed >= _frame.inMilliseconds) {
      _lastBuild = now;
      _throttle?.cancel();
      _throttle = null;
      if (mounted) setState(() {});
    } else if (_throttle == null) {
      _throttle = Timer(
        Duration(milliseconds: _frame.inMilliseconds - elapsed),
        () {
          _throttle = null;
          _lastBuild = DateTime.now().millisecondsSinceEpoch;
          if (mounted) setState(() {});
        },
      );
    }
    final sinceDisk = DateTime.now().difference(_lastDiskRead);
    if (sinceDisk > const Duration(seconds: 2)) unawaited(_readDisk());
  }

  /// Real bytes on disk: finished files by length, the rest by tracked count.
  Future<void> _readDisk() async {
    _lastDiskRead = DateTime.now();
    final entries = _state.downloadList;
    final lengths = <String, int>{};
    for (final entry in entries) {
      final path = entry.localPath;
      if (path == null || path.isEmpty) continue;
      try {
        final file = File(path);
        if (await file.exists()) lengths[path] = await file.length();
      } on Object {
        // A missing or unreadable file falls back to the tracked counter.
      }
    }
    var used = 0;
    var done = 0;
    var active = 0;
    for (final entry in entries) {
      if (entry.status == 'canceled') continue;
      final path = entry.localPath;
      final bytes = path != null && lengths[path] != null
          ? lengths[path]!
          : (entry.bytesDone > 0 ? entry.bytesDone : 0);
      used += bytes;
      if (entry.status == 'done') {
        done += bytes;
      } else {
        active += bytes;
      }
    }
    int? free;
    try {
      final root = await _state.downloads.downloadRoot();
      free = await freeBytesOn(root.path);
    } on Object {
      free = null;
    }
    if (!mounted) return;
    setState(() {
      _usedBytes = used;
      _doneBytes = done;
      _activeBytes = active;
      _freeBytes = free;
      _diskLoaded = true;
    });
  }

  /// Lists the plugins in the selected repository set so the user can tell the
  /// primary and secondary plugins apart.
  void _showPluginList(BuildContext context) {
    final secondary = _state.downloadPluginScope == 'secondary';
    final plugins = secondary ? _state.secondaryPlugins : _state.primaryPlugins;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(secondary ? 'Secondary plugins' : 'Primary plugins'),
              subtitle: Text(
                secondary
                    ? 'Installed from a secondary repository. Downloads start '
                        'from these when selected.'
                    : 'Installed from the primary repository. Downloads start '
                        'from these when selected.',
              ),
            ),
            if (plugins.isEmpty)
              const ListTile(
                title: Text('None installed'),
                subtitle: Text('Install a plugin from the Models screen.'),
              )
            else
              for (final module in plugins)
                ListTile(
                  leading: const Icon(Icons.extension),
                  title: Text(
                    moduleDisplayName(module.name, version: module.version),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    'v${module.version}  ·  '
                    '${secondary ? 'secondary' : 'primary'}',
                  ),
                  trailing: Icon(
                    module.enabled
                        ? Icons.check_circle
                        : Icons.remove_circle_outline,
                    color: module.enabled
                        ? const Color(0xFF39D2A4)
                        : Colors.white38,
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Future<void> _batchAction(String action) async {
    if (!_state.downloadsMultiSelect) return;
    final selectedEntries = _state.downloadList
        .where((e) => _selected.contains(e.key))
        .toList(growable: false);
    if (selectedEntries.isEmpty) return;
    if (action == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Delete ${selectedEntries.length} downloads?'),
          content: const Text('This removes the files from your phone.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      _deferredBatchDelete(selectedEntries);
      return;
    }
    if (action == 'cancel') {
      final allQueued = selectedEntries.every((e) => e.status == 'queued');
      if (!allQueued) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Cancel ${selectedEntries.length} downloads?'),
            content: const Text('Progress is lost.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Cancel'),
              ),
            ],
          ),
        );
        if (ok != true) return;
      }
    }
    int done = 0;
    int skipped = 0;
    for (final entry in selectedEntries) {
      try {
        switch (action) {
          case 'pause':
            if (entry.status == 'running' ||
                entry.status == 'preparing' ||
                entry.status == 'queued') {
              await _state.pauseDownload(entry);
              done++;
            } else {
              skipped++;
            }
            break;
          case 'resume':
            if (entry.status == 'paused' ||
                entry.status == 'queued' ||
                entry.status == 'failed') {
              await _state.resumeDownload(entry);
              done++;
            } else {
              skipped++;
            }
            break;
          case 'cancel':
            if (entry.status == 'running' ||
                entry.status == 'queued' ||
                entry.status == 'paused') {
              await _state.cancelDownload(entry);
              done++;
            } else {
              skipped++;
            }
            break;
        }
      } on Object {
        skipped++;
      }
      await Future<void>.delayed(Duration.zero);
    }
    if (mounted) {
      setState(() {
        _selectMode = false;
        _selected.clear();
      });
      final msg =
          skipped > 0 ? '$action $done (skipped $skipped)' : '$action $done';
      showSnack(context, msg);
    }
  }

  void _deferredBatchDelete(List<DownloadEntry> entries) {
    for (final e in entries) {
      _pendingDelete.add(e.key);
    }
    _batchDeleteEntries = List<DownloadEntry>.from(entries);
    _batchDeleteTimer?.cancel();
    _batchDeleteTimer = Timer(const Duration(seconds: 6), () async {
      final toDelete = _batchDeleteEntries;
      _batchDeleteEntries = const [];
      _batchDeleteTimer = null;
      for (final e in toDelete) {
        _pendingDelete.remove(e.key);
      }
      if (mounted) setState(() {});
      for (final e in toDelete) {
        try {
          await _state.deleteDownload(e);
        } on Object {
          // ignore
        }
        await Future<void>.delayed(Duration.zero);
      }
    });
    if (mounted) {
      setState(() {
        _selectMode = false;
        _selected.clear();
      });
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Deleted ${entries.length} download(s).'),
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () {
                _batchDeleteTimer?.cancel();
                _batchDeleteTimer = null;
                _batchDeleteEntries = const [];
                if (mounted) {
                  setState(() {
                    for (final e in entries) {
                      _pendingDelete.remove(e.key);
                    }
                  });
                }
              },
            ),
          ),
        );
    }
  }

  void _delete(DownloadEntry entry) {
    final key = entry.key;
    setState(() => _pendingDelete.add(key));
    _deleteTimers[key]?.cancel();
    final timer = Timer(const Duration(seconds: 5), () async {
      _deleteTimers.remove(key);
      if (!mounted) return;
      setState(() => _pendingDelete.remove(key));
      await _state.deleteDownload(entry);
    });
    _deleteTimers[key] = timer;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Deleted "${entry.title}"',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          duration: const Duration(seconds: 5),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () {
              timer.cancel();
              _deleteTimers.remove(key);
              if (mounted) setState(() => _pendingDelete.remove(key));
            },
          ),
        ),
      );
  }

  void _openPlayer(DownloadEntry entry) {
    final path = entry.localPath;
    if (path == null || path.isEmpty) return;
    // Scan the download folder for subtitle sidecars sharing the video stem.
    final sidecars = <SubtitleRef>[];
    try {
      final file = File(path);
      final dir = file.parent;
      final stem = p.basenameWithoutExtension(file.path);
      if (dir.existsSync()) {
        for (final e in dir.listSync()) {
          if (e is! File) continue;
          final name = p.basename(e.path);
          if (!name.startsWith(stem)) continue;
          final rest = name.substring(stem.length);
          if (rest.isNotEmpty &&
              !rest.startsWith('.') &&
              !rest.startsWith(' ')) {
            continue;
          }
          final lower = name.toLowerCase();
          if (!(lower.endsWith('.srt') ||
              lower.endsWith('.vtt') ||
              lower.endsWith('.ass') ||
              lower.endsWith('.ssa'))) {
            continue;
          }
          final lang = guessSubtitleLanguage(name);
          sidecars.add(SubtitleRef(
            url: e.path,
            language: lang,
            label: subtitleLanguageName(lang),
          ));
        }
      }
    } catch (_) {}
    InstalledModule? module;
    for (final m in _state.installed) {
      if (m.moduleId == entry.moduleId) {
        module = m;
        break;
      }
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          module: module ??
              InstalledModule(
                moduleId: entry.moduleId,
                name: entry.moduleId,
                installPath: '',
                installedAt: entry.createdAt,
              ),
          item: MediaItem(id: entry.key, title: entry.title),
          source: StreamSource(
            url: path,
            type: 'mp4',
            quality: entry.quality,
            subtitles: sidecars,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _state.downloadList
        .where((e) => !_pendingDelete.contains(e.key))
        .toList(growable: false);
    final counts = downloadCounts(items);
    var queuedBytes = 0;
    var queuedIsEstimate = false;
    for (final e in items) {
      if (e.status == 'queued' ||
          e.status == 'paused' ||
          e.status == 'running' ||
          e.status == 'preparing') {
        if (e.bytesTotal > 0) {
          queuedBytes += e.bytesTotal;
          if (e.totalIsEstimate) queuedIsEstimate = true;
        }
      }
    }
    if (_filter != 'all' && (counts[_filter] ?? 0) == 0) {
      _filter = 'all';
    }

    if (!_state.downloadsLoaded) {
      return const _DownloadsSkeleton();
    }

    final filters = <({String key, String label})>[
      (key: 'all', label: 'All'),
      (key: 'active', label: 'Active'),
      (key: 'waiting', label: 'Queued/Paused'),
      (key: 'done', label: 'Completed'),
      (key: 'failed', label: 'Failed'),
    ].where((f) => f.key == 'all' || (counts[f.key] ?? 0) > 0).toList();

    final filtered = filterDownloads(items, _filter);
    final groups = groupDownloads(filtered);

    return PopScope(
      canPop: !_selectMode,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_selectMode) {
          setState(() {
            _selectMode = false;
            _selected.clear();
          });
        }
      },
      child: Column(
        children: [
          if (_selectMode)
            _SelectHeader(
              count: _selected.length,
              hidden: _selected
                  .where((k) => !filtered.any((e) => e.key == k))
                  .length,
              onSelectAll: () {
                setState(() {
                  final visibleKeys = filtered.map((e) => e.key).toSet();
                  if (visibleKeys.every((k) => _selected.contains(k))) {
                    _selected.removeAll(visibleKeys);
                  } else {
                    _selected.addAll(visibleKeys);
                  }
                  if (_selected.isEmpty) _selectMode = false;
                });
              },
              onExit: () => setState(() {
                _selectMode = false;
                _selected.clear();
              }),
              allSelected: filtered.isNotEmpty &&
                  filtered.every((e) => _selected.contains(e.key)),
            ),
          _PluginScopeBar(
            scope: _state.downloadPluginScope,
            primaryCount: _state.primaryPlugins.length,
            secondaryCount: _state.secondaryPlugins.length,
            onChanged: (value) async {
              await _state.setDownloadPluginScope(value);
              if (mounted) setState(() {});
            },
            onShowPlugins: () => _showPluginList(context),
          ),
          _StorageStrip(
            used: _usedBytes,
            free: _freeBytes,
            count: items.length,
            done: _doneBytes,
            active: _activeBytes,
            queued: queuedBytes,
            queuedIsEstimate: queuedIsEstimate,
            loaded: _diskLoaded,
          ),
          _FilterRow(
            filters: filters,
            counts: counts,
            selected: _filter,
            onSelect: (key) => setState(() => _filter = key),
          ),
          Expanded(
            child: items.isEmpty
                ? _EmptyDownloads(onBrowse: widget.onBrowse)
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 96),
                    itemCount: groups.length,
                    itemBuilder: (context, index) {
                      final group = groups[index];
                      if (!group.isShow) {
                        return _buildRow(context, group.entries.single);
                      }
                      final open = _groupOpen[group.id] ?? group.hasRunning;
                      return _ShowSection(
                        group: group,
                        open: open,
                        onToggle: () =>
                            setState(() => _groupOpen[group.id] = !open),
                        onLongPress: _state.downloadsMultiSelect
                            ? () {
                                HapticFeedback.lightImpact();
                                setState(() {
                                  _selectMode = true;
                                  for (final e in group.entries) {
                                    _selected.add(e.key);
                                  }
                                });
                              }
                            : null,
                        rowBuilder: (entry) => _buildRow(context, entry),
                      );
                    },
                  ),
          ),
          if (_selectMode && _selected.isNotEmpty)
            _SelectActionBar(
              count: _selected.length,
              hasRunning: _state.downloadList
                  .where((e) => _selected.contains(e.key))
                  .any((e) =>
                      e.status == 'running' ||
                      e.status == 'preparing' ||
                      e.status == 'queued'),
              hasPaused: _state.downloadList
                  .where((e) => _selected.contains(e.key))
                  .any((e) =>
                      e.status == 'paused' ||
                      e.status == 'queued' ||
                      e.status == 'failed'),
              hasCancellable: _state.downloadList
                  .where((e) => _selected.contains(e.key))
                  .any((e) =>
                      e.status == 'running' ||
                      e.status == 'queued' ||
                      e.status == 'paused'),
              onPause: () => _batchAction('pause'),
              onResume: () => _batchAction('resume'),
              onCancel: () => _batchAction('cancel'),
              onDelete: () => _batchAction('delete'),
            ),
        ],
      ),
    );
  }

  Widget _buildRow(BuildContext context, DownloadEntry entry) {
    final split = splitShowTitle(entry.title);
    final row = _DownloadRow(
      key: ValueKey('dl-${entry.key}'),
      entry: entry,
      title: split.label,
      expanded: _expandedRows.contains(entry.key),
      selectMode: _selectMode,
      selected: _selected.contains(entry.key),
      onToggleSelect: () {
        if (!_state.downloadsMultiSelect) return;
        setState(() {
          if (_selected.contains(entry.key)) {
            _selected.remove(entry.key);
          } else {
            _selected.add(entry.key);
          }
          if (_selected.isEmpty) _selectMode = false;
        });
      },
      onLongPress: _state.downloadsMultiSelect
          ? () {
              HapticFeedback.lightImpact();
              setState(() {
                _selectMode = true;
                _selected.add(entry.key);
              });
            }
          : null,
      onTap: () {
        if (_selectMode) {
          if (!_state.downloadsMultiSelect) return;
          setState(() {
            if (_selected.contains(entry.key)) {
              _selected.remove(entry.key);
            } else {
              _selected.add(entry.key);
            }
            if (_selected.isEmpty) _selectMode = false;
          });
          return;
        }
        if (entry.status == 'done') {
          _openPlayer(entry);
        } else {
          setState(() {
            if (!_expandedRows.remove(entry.key)) {
              _expandedRows.add(entry.key);
            }
          });
        }
      },
      onAction: () => _runPrimary(entry),
      onDelete: () => _delete(entry),
      onDetails: () => _showDetails(context, entry),
      onPlay: entry.localPath == null ? null : () => _openPlayer(entry),
      onRestart: () async {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Restart from beginning?'),
            content: Text(
              'This discards ${formatBytes(entry.bytesDone)} and '
              're-downloads from the start.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Restart'),
              ),
            ],
          ),
        );
        if (ok == true) {
          await _state.restartDownload(entry);
          if (context.mounted) {
            showSnack(context, 'Restarting download.');
          }
        }
      },
    );
    return Dismissible(
      key: ValueKey('dismiss-${entry.key}'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: Colors.red.withValues(alpha: 0.15),
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: const Icon(Icons.delete_outline, color: Colors.redAccent),
      ),
      onDismissed: (_) => _delete(entry),
      child: row,
    );
  }

  Future<void> _runPrimary(DownloadEntry entry) async {
    switch (phaseOf(entry)) {
      case DownloadPhase.active:
      case DownloadPhase.queued:
        await _state.pauseDownload(entry);
        break;
      case DownloadPhase.paused:
      case DownloadPhase.failed:
        await _state.resumeDownload(entry);
        break;
      case DownloadPhase.done:
        _openPlayer(entry);
        break;
    }
  }

  void _showDetails(BuildContext context, DownloadEntry entry) {
    final moduleName = _state.installed
        .where((m) => m.moduleId == entry.moduleId)
        .map((m) => m.name)
        .firstOrNull;
    final started = entry.createdAt.toLocal();
    final startedText = '${started.day.toString().padLeft(2, '0')}/'
        '${started.month.toString().padLeft(2, '0')}/'
        '${started.year} '
        '${started.hour.toString().padLeft(2, '0')}:'
        '${started.minute.toString().padLeft(2, '0')}';
    final source = Uri.tryParse(entry.url)?.host ?? '';

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                entry.title,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 14),
              _DetailRow('Plugin', moduleName ?? entry.moduleId),
              if (entry.quality.trim().isNotEmpty)
                _DetailRow('Quality', entry.quality),
              if (source.isNotEmpty) _DetailRow('Source', source),
              _DetailRow(
                'Size',
                entry.bytesTotal > 0
                    ? '${formatBytes(entry.bytesDone)} of '
                        '${entry.totalIsEstimate ? '~' : ''}'
                        '${formatBytes(entry.bytesTotal)}'
                    : formatBytes(entry.bytesDone),
              ),
              _DetailRow(
                'Type',
                entry.kind == 'hls' ? 'HLS stream' : 'Direct file',
              ),
              if (entry.localPath != null && entry.localPath!.isNotEmpty)
                _DetailRow('Saved to', entry.localPath!),
              _DetailRow('Started', startedText),
              if ((entry.error ?? '').trim().isNotEmpty)
                _DetailRow('Error', entry.error!),
              if ((entry.subtitleError ?? '').trim().isNotEmpty)
                _DetailRow('Subtitles', entry.subtitleError!),
              const SizedBox(height: 16),
              Row(
                children: [
                  if (entry.localPath != null)
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.of(context).pop();
                        _openPlayer(entry);
                      },
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Play'),
                    ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(
                        ClipboardData(text: downloadDiagnosticsText(entry)),
                      );
                      showSnack(context, 'Diagnostics copied.');
                    },
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copy diagnostics'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One text block for support: row state plus the per-attempt probe log
/// (host, header profile, status, reason, timings) written by the downloader.
String downloadDiagnosticsText(DownloadEntry entry) {
  final buffer = StringBuffer()
    ..writeln('Vesper download diagnostics')
    ..writeln('title: ${entry.title}')
    ..writeln('plugin: ${entry.moduleId}')
    ..writeln('url host: ${Uri.tryParse(entry.url)?.host ?? ''}')
    ..writeln('kind: ${entry.kind}')
    ..writeln('quality: ${entry.quality}')
    ..writeln('status: ${entry.status}')
    ..writeln('size: ${entry.bytesDone} / ${entry.bytesTotal}'
        '${entry.totalIsEstimate ? ' (estimate)' : ''}')
    ..writeln('retries: ${entry.bytesDone > 0 ? 'resumed' : 'none'}')
    ..writeln('error: ${entry.error ?? ''}')
    ..writeln('alternates left: '
        '${DownloadService.parseAltSources(entry.altSourcesJson).length}')
    ..writeln()
    ..writeln(entry.debugLog ?? 'No debug log available.');
  return buffer.toString();
}

class _DetailRow extends StatelessWidget {
  const _DetailRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, color: Colors.white54),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }
}

class _StorageStrip extends StatelessWidget {
  const _StorageStrip({
    required this.used,
    required this.free,
    required this.count,
    required this.done,
    required this.active,
    required this.queued,
    required this.queuedIsEstimate,
    required this.loaded,
  });

  final int used;
  final int? free;
  final int count;
  final int done;
  final int active;
  final int queued;
  final bool queuedIsEstimate;
  final bool loaded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final freeText = free == null ? '' : '${formatBytes(free!)} free';
    final downloads = '$count download${count == 1 ? '' : 's'}';
    final queuedText = queued > 0
        ? 'Total queued ${queuedIsEstimate ? '~' : ''}${formatBytes(queued)}'
        : null;
    final subtitle = [
      downloads,
      if (queuedText != null) queuedText,
      if (freeText.isNotEmpty) freeText,
    ].join('  ·  ');
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: const Color(0xFF15161E),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            loaded ? '${formatBytes(used)} used' : 'Calculating…',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            loaded ? subtitle : downloads,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11.5, color: Colors.white54),
          ),
          const SizedBox(height: 8),
          _SegmentedBar(
            done: done,
            active: active,
            free: free ?? 1,
            doneColor: theme.colorScheme.primary,
            activeColor: theme.colorScheme.primary.withValues(alpha: 0.45),
          ),
        ],
      ),
    );
  }
}

class _SegmentedBar extends StatelessWidget {
  const _SegmentedBar({
    required this.done,
    required this.active,
    required this.free,
    required this.doneColor,
    required this.activeColor,
  });

  final int done;
  final int active;
  final int free;
  final Color doneColor;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    final total = done + active + (free > 0 ? free : 1);
    int flexOf(int value) {
      final scaled = (value / total * 1000).round();
      return scaled < 1 ? 1 : scaled;
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: SizedBox(
        height: 4,
        child: Row(
          children: [
            if (done > 0)
              Expanded(
                flex: flexOf(done),
                child: ColoredBox(color: doneColor),
              ),
            if (active > 0)
              Expanded(
                flex: flexOf(active),
                child: ColoredBox(color: activeColor),
              ),
            Expanded(
              flex: flexOf(free > 0 ? free : 1),
              child: const ColoredBox(color: Color(0xFF2A2C38)),
            ),
          ],
        ),
      ),
    );
  }
}

class _FilterRow extends StatelessWidget {
  const _FilterRow({
    required this.filters,
    required this.counts,
    required this.selected,
    required this.onSelect,
  });

  final List<({String key, String label})> filters;
  final Map<String, int> counts;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    // Intrinsic height, not a fixed one: the chips must be able to grow with
    // the system font scale without clipping.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          for (var i = 0; i < filters.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Builder(
              builder: (context) {
                final filter = filters[i];
                final active = filter.key == selected;
                final count = counts[filter.key] ?? 0;
                return ChoiceChip(
                  selected: active,
                  onSelected: (_) => onSelect(filter.key),
                  label: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(filter.label),
                      const SizedBox(width: 6),
                      Text(
                        '$count',
                        style: TextStyle(
                          fontSize: 11,
                          color: active ? Colors.black54 : Colors.white54,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _ShowSection extends StatelessWidget {
  const _ShowSection({
    required this.group,
    required this.open,
    required this.onToggle,
    required this.rowBuilder,
    this.onLongPress,
  });

  final DownloadGroup group;
  final bool open;
  final VoidCallback onToggle;
  final Widget Function(DownloadEntry entry) rowBuilder;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: onToggle,
          onLongPress: onLongPress,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
              child: Row(
                children: [
                  _PosterThumb(
                    entry: group.entries.first,
                    size: 36,
                    radius: 6,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          group.show,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          group.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white54,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    open ? Icons.expand_less : Icons.expand_more,
                    color: Colors.white54,
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
          child: _ThinBar(value: group.progress),
        ),
        if (open) ...group.entries.map(rowBuilder),
        if (open)
          Divider(
            height: 1,
            thickness: 1,
            indent: 16,
            endIndent: 16,
            color: theme.dividerColor.withValues(alpha: 0.35),
          ),
      ],
    );
  }
}

class _DownloadRow extends StatelessWidget {
  const _DownloadRow({
    super.key,
    required this.entry,
    required this.title,
    required this.expanded,
    required this.onTap,
    required this.onAction,
    required this.onDelete,
    required this.onDetails,
    required this.onPlay,
    this.onRestart,
    this.selectMode = false,
    this.selected = false,
    this.onToggleSelect,
    this.onLongPress,
  });

  final DownloadEntry entry;
  final String title;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback onAction;
  final VoidCallback onDelete;
  final VoidCallback onDetails;
  final VoidCallback? onPlay;
  final VoidCallback? onRestart;
  final bool selectMode;
  final bool selected;
  final VoidCallback? onToggleSelect;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final phase = phaseOf(entry);
    final line = statusLineFor(entry);
    final running = phase == DownloadPhase.active;
    final paused = phase == DownloadPhase.paused;
    // Sliding bar only while preparing; once bytes flow with an unknown
    // total, show a static (non-animated) bar.
    final progress = entry.status == 'preparing'
        ? null
        : (entry.bytesTotal > 0 ? entry.progress : 0.0);

    return Material(
      color: selected && selectMode
          ? Theme.of(context)
              .colorScheme
              .primaryContainer
              .withValues(alpha: 0.18)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress ?? onAction,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 60),
                child: Row(
                  children: [
                    if (selectMode) ...[
                      SizedBox(
                        width: 28,
                        child: Checkbox(
                          value: selected,
                          onChanged: (_) => onToggleSelect?.call(),
                          shape: const CircleBorder(),
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    _PosterThumb(
                      entry: entry,
                      size: 44,
                      radius: 8,
                      progress: running ? progress : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          _StatusText(line: line, phase: phase),
                        ],
                      ),
                    ),
                    if (!selectMode) ...[
                      _RowAction(
                        phase: phase,
                        onPressed: onAction,
                        enabled: phase != DownloadPhase.done || onPlay != null,
                      ),
                      _RowMenu(
                        entry: entry,
                        onDetails: onDetails,
                        onDelete: onDelete,
                        onPlay: onPlay,
                        onRestart: onRestart,
                      ),
                    ],
                  ],
                ),
              ),
              if (running || paused)
                Padding(
                  padding: const EdgeInsets.only(left: 56, right: 8, top: 2),
                  child: _ThinBar(value: progress),
                ),
              if (expanded)
                Padding(
                  padding: const EdgeInsets.fromLTRB(56, 8, 8, 4),
                  child: _InlineDetails(entry: entry),
                ),
              Divider(
                height: 1,
                thickness: 1,
                indent: 16,
                endIndent: 16,
                color: theme.dividerColor.withValues(alpha: 0.25),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InlineDetails extends StatelessWidget {
  const _InlineDetails({required this.entry});

  final DownloadEntry entry;

  @override
  Widget build(BuildContext context) {
    final host = Uri.tryParse(entry.url)?.host ?? '';
    final speed = speedLine(entry);
    final eta = etaLine(entry);
    final bits = <String>[
      if (entry.quality.trim().isNotEmpty) entry.quality,
      if (host.isNotEmpty) host,
      if (speed != null) speed,
      if (eta != null) '$eta left',
    ].where((e) => e.trim().isNotEmpty).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (bits.isNotEmpty)
          Text(
            bits.join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11.5, color: Colors.white60),
          ),
        if (entry.localPath != null) ...[
          const SizedBox(height: 4),
          Text(
            entry.localPath!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: Colors.white38),
          ),
        ],
        if ((entry.debugLog ?? '').trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            entry.debugLog!,
            maxLines: 6,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 10.5, color: Colors.white38),
          ),
        ],
      ],
    );
  }
}

class _StatusText extends StatelessWidget {
  const _StatusText({required this.line, required this.phase});

  final StatusLine line;
  final DownloadPhase phase;

  Color _color(BuildContext context) {
    switch (phase) {
      case DownloadPhase.active:
        return Theme.of(context).colorScheme.primary;
      case DownloadPhase.paused:
        return const Color(0xFFFFB74D);
      case DownloadPhase.done:
        return const Color(0xFF39D2A4);
      case DownloadPhase.failed:
        return Colors.redAccent;
      case DownloadPhase.queued:
        return Colors.white54;
    }
  }

  IconData get _icon {
    switch (phase) {
      case DownloadPhase.active:
        return Icons.circle;
      case DownloadPhase.paused:
        return Icons.pause;
      case DownloadPhase.done:
        return Icons.check;
      case DownloadPhase.failed:
        return Icons.warning_amber_rounded;
      case DownloadPhase.queued:
        return Icons.schedule;
    }
  }

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(fontSize: 11.5, color: Colors.white60);
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth - 16;
        final painter = TextPainter(
          textDirection: Directionality.of(context),
          maxLines: 1,
          text: const TextSpan(text: '', style: style),
        );
        var segments = List<String>.from(line.segments);
        var text = [line.label, ...segments].join(' · ');
        while (true) {
          painter.text = TextSpan(text: text, style: style);
          painter.layout(maxWidth: available <= 0 ? 200 : available);
          // Keep at least the size segment visible so the downloaded MB is
          // always shown, even on narrow rows; drop speed/ETA first.
          if (!painter.didExceedMaxLines || segments.length <= 1) break;
          segments = segments.sublist(0, segments.length - 1);
          text = [line.label, ...segments].join(' · ');
        }
        return Row(
          children: [
            Icon(_icon, size: 10, color: _color(context)),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _RowAction extends StatelessWidget {
  const _RowAction({
    required this.phase,
    required this.onPressed,
    required this.enabled,
  });

  final DownloadPhase phase;
  final VoidCallback onPressed;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    late final IconData icon;
    late final String tooltip;
    switch (phase) {
      case DownloadPhase.active:
      case DownloadPhase.queued:
        icon = Icons.pause_circle_outline;
        tooltip = 'Pause';
        break;
      case DownloadPhase.paused:
        icon = Icons.play_circle_outline;
        tooltip = 'Resume';
        break;
      case DownloadPhase.failed:
        icon = Icons.play_circle_outline;
        tooltip = 'Resume';
        break;
      case DownloadPhase.done:
        icon = Icons.play_circle_outline;
        tooltip = 'Play';
        break;
    }
    return SizedBox(
      width: 48,
      height: 48,
      child: IconButton(
        icon: Icon(icon, size: 22),
        tooltip: tooltip,
        onPressed: enabled ? onPressed : null,
      ),
    );
  }
}

class _RowMenu extends StatelessWidget {
  const _RowMenu({
    required this.entry,
    required this.onDetails,
    required this.onDelete,
    required this.onPlay,
    this.onRestart,
  });

  final DownloadEntry entry;
  final VoidCallback onDetails;
  final VoidCallback onDelete;
  final VoidCallback? onPlay;
  final VoidCallback? onRestart;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 40,
      height: 48,
      child: PopupMenuButton<String>(
        tooltip: 'More',
        icon: const Icon(Icons.more_vert, size: 20, color: Colors.white54),
        padding: EdgeInsets.zero,
        onSelected: (value) {
          switch (value) {
            case 'details':
              onDetails();
              break;
            case 'play':
              onPlay?.call();
              break;
            case 'restart':
              onRestart?.call();
              break;
            case 'delete':
              onDelete();
              break;
          }
        },
        itemBuilder: (context) => [
          const PopupMenuItem(
            value: 'details',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.info_outline, size: 20),
              title: Text('Details'),
            ),
          ),
          if (entry.status == 'done' && onPlay != null)
            const PopupMenuItem(
              value: 'play',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.play_arrow, size: 20),
                title: Text('Play from file'),
              ),
            ),
          if (entry.status != 'done')
            PopupMenuItem(
              value: 'restart',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.restart_alt, size: 20),
                title: Text(
                  'Restart from beginning (discards ${formatBytes(entry.bytesDone)})',
                ),
              ),
            ),
          const PopupMenuItem(
            value: 'delete',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.delete_outline, size: 20),
              title: Text('Delete'),
            ),
          ),
        ],
      ),
    );
  }
}

class _PosterThumb extends StatelessWidget {
  const _PosterThumb({
    required this.entry,
    required this.size,
    required this.radius,
    this.progress,
  });

  final DownloadEntry entry;
  final double size;
  final double radius;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final url = (entry.thumbnail ?? entry.poster ?? '').trim();
    final image = SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: url.isEmpty
            ? Container(
                color: const Color(0xFF1C1E27),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.movie_outlined,
                  size: 18,
                  color: Colors.white24,
                ),
              )
            : Image.network(
                url,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(
                  color: const Color(0xFF1C1E27),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.movie_outlined,
                    size: 18,
                    color: Colors.white24,
                  ),
                ),
              ),
      ),
    );
    final ring = progress;
    if (ring == null) return image;
    return Tooltip(
      message: '${(ring * 100).round()}%',
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: size,
              height: size,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0, end: ring.clamp(0.0, 1.0)),
                duration: const Duration(milliseconds: 300),
                builder: (context, value, _) => CircularProgressIndicator(
                  value: value,
                  strokeWidth: 2.4,
                  backgroundColor: Colors.white12,
                ),
              ),
            ),
            SizedBox(
              width: size - 7,
              height: size - 7,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: url.isEmpty
                    ? Container(
                        color: const Color(0xFF1C1E27),
                        alignment: Alignment.center,
                        child: const Icon(
                          Icons.movie_outlined,
                          size: 16,
                          color: Colors.white24,
                        ),
                      )
                    : Image.network(
                        url,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          color: const Color(0xFF1C1E27),
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ThinBar extends StatelessWidget {
  const _ThinBar({required this.value});

  final double? value;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: SizedBox(
        height: 3,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: value ?? 0),
          duration: const Duration(milliseconds: 320),
          builder: (context, animated, _) => LinearProgressIndicator(
            value: value == null ? null : animated,
            minHeight: 3,
            backgroundColor: Colors.white10,
          ),
        ),
      ),
    );
  }
}

class _EmptyDownloads extends StatelessWidget {
  const _EmptyDownloads({this.onBrowse});

  final VoidCallback? onBrowse;

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      icon: Icons.download_outlined,
      title: 'No downloads yet',
      body: 'Downloads play from this device with no network.',
      action: onBrowse == null
          ? null
          : FilledButton.icon(
              onPressed: onBrowse,
              icon: const Icon(Icons.search),
              label: const Text('Browse'),
            ),
    );
  }
}

class _DownloadsSkeleton extends StatelessWidget {
  const _DownloadsSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: const EdgeInsets.only(top: 8),
      itemCount: 6,
      itemBuilder: (context, index) => const Padding(
        padding: EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          children: [
            _SkeletonBox(width: 44, height: 44, radius: 8),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SkeletonBox(width: 200, height: 12, radius: 6),
                  SizedBox(height: 8),
                  _SkeletonBox(width: 130, height: 10, radius: 6),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SkeletonBox extends StatelessWidget {
  const _SkeletonBox({
    required this.width,
    required this.height,
    required this.radius,
  });

  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: const Color(0xFF1C1E27),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Previous layout, kept reachable via the flag until the new one is confirmed.
// ---------------------------------------------------------------------------

class _LegacyDownloadsView extends StatefulWidget {
  const _LegacyDownloadsView();

  @override
  State<_LegacyDownloadsView> createState() => _LegacyDownloadsViewState();
}

class _LegacyDownloadsViewState extends State<_LegacyDownloadsView>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  final Set<String> _selected = <String>{};
  bool _selecting = false;
  Future<String>? _rootPath;

  @override
  void initState() {
    super.initState();
    _rootPath =
        context.read<AppState>().downloads.downloadRoot().then((d) => d.path);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  List<DownloadEntry> _filtered(List<DownloadEntry> items, int tabIndex) {
    switch (tabIndex) {
      case 1:
        return items
            .where((e) => e.status != 'done' && e.status != 'canceled')
            .toList(growable: false);
      case 2:
        return items.where((e) => e.status == 'done').toList(growable: false);
      default:
        return items;
    }
  }

  void _toggleSelect(String key) {
    setState(() {
      if (_selected.contains(key)) {
        _selected.remove(key);
      } else {
        _selected.add(key);
      }
      _selecting = _selected.isNotEmpty;
    });
  }

  void _enterSelect(String key) {
    setState(() {
      _selecting = true;
      _selected.add(key);
    });
  }

  void _clearSelection() {
    setState(() {
      _selected.clear();
      _selecting = false;
    });
  }

  Future<void> _deleteSelected(AppState state) async {
    final selected =
        state.downloadList.where((e) => _selected.contains(e.key)).toList();
    for (final entry in selected) {
      await state.deleteDownload(entry);
    }
    _clearSelection();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final items = state.downloadList;
    final totalDone = items
        .where((e) => e.status == 'done')
        .fold<int>(0, (sum, e) => sum + e.bytesDone);
    final activeCount = items
        .where((e) =>
            e.status == 'running' ||
            e.status == 'preparing' ||
            e.status == 'queued')
        .length;
    final resumableCount =
        items.where((e) => e.status == 'paused' || e.status == 'failed').length;

    return Column(
      children: [
        _StorageCard(
          rootPath: _rootPath,
          totalBytes: totalDone,
          count: items.length,
          onClean: () async {
            final removed = await state.pruneDownloads();
            if (context.mounted) {
              showSnack(context, 'Removed $removed orphaned download(s).');
            }
          },
        ),
        if (activeCount > 0 || resumableCount > 0)
          _QueueBar(
            activeCount: activeCount,
            resumableCount: resumableCount,
            onPauseAll: () async {
              await state.pauseAllDownloads();
              if (context.mounted) {
                showSnack(context, 'Paused $activeCount download(s).');
              }
            },
            onResumeAll: () async {
              await state.resumeAllDownloads();
              if (context.mounted) {
                showSnack(context, 'Resumed $resumableCount download(s).');
              }
            },
            onCancelAll: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Cancel all downloads?'),
                  content: const Text(
                    'Every queued and in-progress download stops at once. '
                    'Finished files are kept.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Keep downloading'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Cancel all'),
                    ),
                  ],
                ),
              );
              if (ok == true) {
                await state.cancelAllDownloads();
                if (context.mounted) {
                  showSnack(context, 'Canceled all downloads.');
                }
              }
            },
          ),
        TabBar(
          controller: _tabs,
          tabs: const [
            Tab(text: 'All'),
            Tab(text: 'Active'),
            Tab(text: 'Completed'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              _DownloadList(
                entries: _filtered(items, 0),
                selecting: _selecting,
                selected: _selected,
                onToggleSelect: _toggleSelect,
                onEnterSelect: _enterSelect,
                state: state,
              ),
              _DownloadList(
                entries: _filtered(items, 1),
                selecting: _selecting,
                selected: _selected,
                onToggleSelect: _toggleSelect,
                onEnterSelect: _enterSelect,
                state: state,
              ),
              _DownloadList(
                entries: _filtered(items, 2),
                selecting: _selecting,
                selected: _selected,
                onToggleSelect: _toggleSelect,
                onEnterSelect: _enterSelect,
                state: state,
              ),
            ],
          ),
        ),
        if (_selecting)
          _SelectionBar(
            count: _selected.length,
            onDelete: () => _deleteSelected(state),
            onCancel: _clearSelection,
          ),
      ],
    );
  }
}

class _QueueBar extends StatelessWidget {
  const _QueueBar({
    required this.activeCount,
    required this.resumableCount,
    required this.onPauseAll,
    required this.onResumeAll,
    required this.onCancelAll,
  });

  final int activeCount;
  final int resumableCount;
  final VoidCallback onPauseAll;
  final VoidCallback onResumeAll;
  final VoidCallback onCancelAll;

  @override
  Widget build(BuildContext context) {
    final worst = activeCount > 0 && resumableCount > 0;
    final status = activeCount > 0
        ? '$activeCount downloading'
            '${worst ? ' · $resumableCount paused' : ''}'
        : '$resumableCount paused';
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.downloading, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    status,
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 4,
              children: [
                if (activeCount > 0)
                  TextButton.icon(
                    onPressed: onPauseAll,
                    icon: const Icon(Icons.pause, size: 18),
                    label: const Text('Pause all'),
                  ),
                if (resumableCount > 0)
                  TextButton.icon(
                    onPressed: onResumeAll,
                    icon: const Icon(Icons.play_arrow, size: 18),
                    label: const Text('Play all'),
                  ),
                TextButton.icon(
                  onPressed: onCancelAll,
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                  ),
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('Cancel all'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StorageCard extends StatelessWidget {
  const _StorageCard({
    required this.rootPath,
    required this.totalBytes,
    required this.count,
    required this.onClean,
  });

  final Future<String>? rootPath;
  final int totalBytes;
  final int count;
  final VoidCallback onClean;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.all(12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.storage, size: 18),
                const SizedBox(width: 8),
                Text(
                  'Storage',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const Spacer(),
                TextButton(onPressed: onClean, child: const Text('Clean up')),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '$count download(s) · ${formatBytes(totalBytes)} used',
              style: const TextStyle(fontSize: 12, color: Colors.white60),
            ),
            const SizedBox(height: 4),
            FutureBuilder<String>(
              future: rootPath,
              builder: (context, snapshot) {
                final path = snapshot.data;
                if (path == null) {
                  return const Text(
                    'Resolving storage location…',
                    style: TextStyle(fontSize: 11, color: Colors.white38),
                  );
                }
                return Text(
                  path,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: Colors.white38),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _DownloadList extends StatelessWidget {
  const _DownloadList({
    required this.entries,
    required this.selecting,
    required this.selected,
    required this.onToggleSelect,
    required this.onEnterSelect,
    required this.state,
  });

  final List<DownloadEntry> entries;
  final bool selecting;
  final Set<String> selected;
  final ValueChanged<String> onToggleSelect;
  final ValueChanged<String> onEnterSelect;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return const EmptyState(
        icon: Icons.download_outlined,
        title: 'Nothing here yet',
        body: 'Downloads play from this device with no network.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: entries.length,
      separatorBuilder: (_, __) => const Divider(height: 1, indent: 16),
      itemBuilder: (context, index) {
        final entry = entries[index];
        return _DownloadCard(
          entry: entry,
          selecting: selecting,
          selected: selected.contains(entry.key),
          onToggleSelect: () => onToggleSelect(entry.key),
          onEnterSelect: () => onEnterSelect(entry.key),
          state: state,
        );
      },
    );
  }
}

class _DownloadCard extends StatelessWidget {
  const _DownloadCard({
    required this.entry,
    required this.selecting,
    required this.selected,
    required this.onToggleSelect,
    required this.onEnterSelect,
    required this.state,
  });

  final DownloadEntry entry;
  final bool selecting;
  final bool selected;
  final VoidCallback onToggleSelect;
  final VoidCallback onEnterSelect;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final done = entry.status == 'done' && entry.localPath != null;
    final module = _moduleFor(state, entry.moduleId);

    return ListTile(
      leading: selecting
          ? Checkbox(value: selected, onChanged: (_) => onToggleSelect())
          : _StatusIcon(status: entry.status),
      title: Text(entry.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: _Subtitle(entry: entry),
      onTap: selecting
          ? onToggleSelect
          : (done && module != null
              ? () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerScreen(
                        module: module,
                        item: MediaItem(id: entry.key, title: entry.title),
                        source: StreamSource(
                          url: entry.localPath!,
                          type: 'mp4',
                          quality: 'offline',
                        ),
                      ),
                    ),
                  )
              : null),
      onLongPress: selecting ? null : onEnterSelect,
      trailing: selecting
          ? null
          : Wrap(
              spacing: 4,
              children: [
                IconButton(
                  tooltip: 'View details',
                  icon: const Icon(Icons.info_outline, size: 20),
                  onPressed: () => _showDetails(context, entry),
                ),
                if ((entry.subtitleError ?? '').trim().isNotEmpty)
                  IconButton(
                    tooltip: 'Retry subtitles',
                    icon: const Icon(Icons.subtitles_outlined, size: 20),
                    onPressed: () async {
                      final count = await state.retrySubtitles(entry);
                      if (!context.mounted) return;
                      showSnack(
                        context,
                        count > 0
                            ? 'Subtitles saved.'
                            : 'Subtitles are still unavailable.',
                      );
                    },
                  ),
                if (entry.status == 'running' ||
                    entry.status == 'preparing' ||
                    entry.status == 'queued')
                  IconButton(
                    tooltip: 'Pause',
                    icon: const Icon(Icons.pause_circle_outline),
                    onPressed: () => state.pauseDownload(entry),
                  ),
                if (entry.status == 'paused' ||
                    entry.status == 'failed' ||
                    entry.status == 'canceled')
                  IconButton(
                    tooltip: 'Resume',
                    icon: const Icon(Icons.play_circle_outline),
                    onPressed: () => state.resumeDownload(entry),
                  ),
                IconButton(
                  tooltip: 'Delete',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => state.deleteDownload(entry),
                ),
              ],
            ),
    );
  }

  void _showDetails(BuildContext context, DownloadEntry entry) {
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
              Text(
                entry.title,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Builder(builder: (context) {
                final subs = <String>[];
                try {
                  final path = entry.localPath;
                  if (path != null && path.isNotEmpty) {
                    final file = File(path);
                    final dir = file.parent;
                    final stem = p.basenameWithoutExtension(file.path);
                    if (dir.existsSync()) {
                      for (final e in dir.listSync()) {
                        if (e is! File) continue;
                        final name = p.basename(e.path);
                        if (!name.startsWith(stem)) continue;
                        final lower = name.toLowerCase();
                        if (!(lower.endsWith('.srt') ||
                            lower.endsWith('.vtt') ||
                            lower.endsWith('.ass') ||
                            lower.endsWith('.ssa'))) {
                          continue;
                        }
                        final lang = guessSubtitleLanguage(name);
                        subs.add(subtitleLanguageName(lang));
                      }
                    }
                  }
                } catch (_) {}
                final label = subs.isEmpty
                    ? 'Subtitles: none found'
                    : 'Subtitles: ${subs.join(', ')}';
                return Text(label, style: const TextStyle(fontSize: 12));
              }),
              const SizedBox(height: 8),
              SelectableText(
                entry.debugLog ?? 'No debug log available.',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () {
                  Clipboard.setData(
                    ClipboardData(text: downloadDiagnosticsText(entry)),
                  );
                  Navigator.of(context).pop();
                },
                icon: const Icon(Icons.copy),
                label: const Text('Copy diagnostics'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  InstalledModule? _moduleFor(AppState state, String moduleId) {
    for (final module in state.installed) {
      if (module.moduleId == moduleId) return module;
    }
    return null;
  }
}

class _StatusIcon extends StatelessWidget {
  const _StatusIcon({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    switch (status) {
      case 'done':
        return const Icon(Icons.check_circle, color: Color(0xFF39D2A4));
      case 'failed':
        return const Icon(Icons.error_outline, color: Colors.redAccent);
      case 'paused':
        return const Icon(Icons.pause_circle_outline);
      case 'canceled':
        return const Icon(Icons.cancel_outlined);
      default:
        return const Icon(Icons.downloading, color: Colors.white38);
    }
  }
}

class _Subtitle extends StatelessWidget {
  const _Subtitle({required this.entry});

  final DownloadEntry entry;

  @override
  Widget build(BuildContext context) {
    switch (entry.status) {
      case 'done':
        final subtitleError = (entry.subtitleError ?? '').trim();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Ready offline · ${entry.quality} · ${formatBytes(entry.bytesDone)}',
              style: const TextStyle(color: Color(0xFF39D2A4), fontSize: 12),
            ),
            if (subtitleError.isNotEmpty)
              Text(
                subtitleError,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(color: Colors.orangeAccent, fontSize: 11),
              ),
          ],
        );
      case 'failed':
        return Text(
          entry.error ?? 'Failed',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.redAccent, fontSize: 12),
        );
      case 'canceled':
        return const Text('Canceled', style: TextStyle(fontSize: 12));
      default:
        final total = entry.bytesTotal;
        final done = entry.bytesDone;
        final percent = total > 0
            ? (entry.status == 'done'
                    ? (done / total * 100).clamp(0.0, 100.0)
                    : (done / total * 100).clamp(0.0, 99.0))
                .toStringAsFixed(1)
            : '0.0';
        final speed = entry.speedBps;
        int etaSeconds = 0;
        if (speed > 0 && total > done) {
          etaSeconds = ((total - done) / speed).round();
        }
        String etaText = '';
        if (etaSeconds > 0) {
          if (etaSeconds < 60) {
            etaText = 'less than a minute';
          } else if (etaSeconds < 3600) {
            etaText = '${(etaSeconds / 60).round()} min';
          } else {
            final h = etaSeconds ~/ 3600;
            final m = (etaSeconds % 3600) ~/ 60;
            etaText = m > 0 ? '$h h $m min' : '$h h';
          }
          etaText = 'about $etaText left';
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: total > 0 ? entry.progress : null,
              minHeight: 2,
            ),
            const SizedBox(height: 4),
            Text(
              '${entry.status} · ${entry.quality} · '
              '${done > 0 ? formatBytes(done) : 'starting'}'
              '${total > 0 && done <= total ? ' / ${entry.totalIsEstimate ? '~' : ''}${formatBytes(total)} - $percent%' : (total > 0 ? ' downloaded' : ' downloaded')}',
              style: const TextStyle(fontSize: 11, color: Colors.white38),
            ),
            if (speed > 0 && total > 0) ...[
              const SizedBox(height: 2),
              Text(
                '${formatBytes(speed)}/s${etaText.isNotEmpty ? ' - $etaText' : ''}',
                style: const TextStyle(fontSize: 11, color: Colors.white38),
              ),
            ],
          ],
        );
    }
  }
}

class _SelectHeader extends StatelessWidget {
  const _SelectHeader({
    required this.count,
    required this.hidden,
    required this.onSelectAll,
    required this.onExit,
    required this.allSelected,
  });

  final int count;
  final int hidden;
  final VoidCallback onSelectAll;
  final VoidCallback onExit;
  final bool allSelected;

  @override
  Widget build(BuildContext context) {
    final label =
        hidden > 0 ? '$count selected ($hidden hidden)' : '$count selected';
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Exit selection',
                icon: const Icon(Icons.close),
                onPressed: onExit,
              ),
              const SizedBox(width: 4),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
              const Spacer(),
              TextButton(
                onPressed: onSelectAll,
                child: Text(allSelected ? 'Deselect all' : 'Select all'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectActionBar extends StatelessWidget {
  const _SelectActionBar({
    required this.count,
    required this.hasRunning,
    required this.hasPaused,
    required this.hasCancellable,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onDelete,
  });

  final int count;
  final bool hasRunning;
  final bool hasPaused;
  final bool hasCancellable;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onCancel;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              _Action(
                icon: Icons.pause,
                label: 'Pause',
                enabled: hasRunning,
                onTap: onPause,
              ),
              _Action(
                icon: Icons.play_arrow,
                label: 'Resume',
                enabled: hasPaused,
                onTap: onResume,
              ),
              _Action(
                icon: Icons.stop_circle_outlined,
                label: 'Cancel',
                enabled: hasCancellable,
                onTap: onCancel,
              ),
              _Action(
                icon: Icons.delete_outline,
                label: 'Delete',
                enabled: true,
                onTap: onDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = enabled ? null : Colors.white38;
    return Expanded(
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color),
              const SizedBox(height: 2),
              Text(label, style: TextStyle(fontSize: 11, color: color)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.onDelete,
    required this.onCancel,
  });

  final int count;
  final VoidCallback onDelete;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Text('$count selected',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const Spacer(),
              TextButton(onPressed: onCancel, child: const Text('Cancel')),
              FilledButton.icon(
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small Primary/Secondary switch for the download source set, plus a button
/// that lists the plugins in the selected set so the two repositories are easy
/// to tell apart.
class _PluginScopeBar extends StatelessWidget {
  const _PluginScopeBar({
    required this.scope,
    required this.primaryCount,
    required this.secondaryCount,
    required this.onChanged,
    required this.onShowPlugins,
  });

  final String scope;
  final int primaryCount;
  final int secondaryCount;
  final ValueChanged<String> onChanged;
  final VoidCallback onShowPlugins;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'primary', label: Text('Primary')),
                ButtonSegment(value: 'secondary', label: Text('Secondary')),
              ],
              selected: {scope == 'secondary' ? 'secondary' : 'primary'},
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              onSelectionChanged: (selection) {
                if (selection.isNotEmpty) onChanged(selection.first);
              },
            ),
          ),
          IconButton(
            tooltip: 'Show ${scope == 'secondary' ? 'secondary' : 'primary'} '
                'plugins ($primaryCount primary, $secondaryCount secondary)',
            icon: const Icon(Icons.list_alt, size: 20),
            onPressed: onShowPlugins,
          ),
        ],
      ),
    );
  }
}
