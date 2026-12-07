import '../db/app_database.dart';
import '../format.dart';

/// Builds the download key the app uses when queuing, so callers can never
/// match a row to the wrong download.
String downloadKey(String moduleId, String itemId) => '$moduleId:$itemId';

/// Convenience for an episode: moduleId + itemId `'${item.id}:${episode.id}'`.
String episodeDownloadKey(String moduleId, String itemId, String episodeId) =>
    '$moduleId:$itemId:$episodeId';

/// Builds a lookup map from download key to entry in one pass.
Map<String, DownloadEntry> buildDownloadLookup(List<DownloadEntry> entries) {
  final map = <String, DownloadEntry>{};
  for (final e in entries) {
    map[e.key] = e;
  }
  return map;
}

/// Pure presentation helpers for the downloads screen. Kept out of the widget
/// tree so the grouping and text rules can be tested without a device.

enum DownloadPhase { active, queued, paused, done, failed }

DownloadPhase phaseOf(DownloadEntry entry) {
  switch (entry.status) {
    case 'running':
    case 'preparing':
      return DownloadPhase.active;
    case 'paused':
      return DownloadPhase.paused;
    case 'done':
      return DownloadPhase.done;
    case 'failed':
    case 'canceled':
      return DownloadPhase.failed;
    default:
      return DownloadPhase.queued;
  }
}

/// Bytes this row has on disk: the real file length for a finished row, the
/// tracked counter otherwise. Never reported as zero when bytes exist.
int bytesOnDisk(DownloadEntry entry, {int? fileLength}) {
  if (fileLength != null && fileLength > 0) return fileLength;
  return entry.bytesDone > 0 ? entry.bytesDone : 0;
}

/// "19.7 MB / ~171 MB", "171 MB" when finished or when the total is unknown.
/// Never "0 / 0": an unknown total is left off instead of printed as zero.
String sizeLine(DownloadEntry entry) {
  final done = entry.bytesDone;
  final total = entry.bytesTotal;
  if (entry.status == 'done' && done > 0) return formatBytes(done);
  // Nothing to say yet: the row's label already reads "Starting…". Never
  // print "0 B · estimating size…" for an idle row.
  if (total <= 0 && done <= 0) return '';
  if (total <= 0) return '${formatBytes(done)} · size unknown';
  // Never show a total equal to the bytes downloaded while running.
  if (total == done && entry.status != 'done') return formatBytes(done);
  if (done <= 0) return '${entry.totalIsEstimate ? '~' : ''}${formatBytes(total)}';
  return '${formatBytes(done)} / '
      '${entry.totalIsEstimate ? '~' : ''}${formatBytes(total)}';
}

/// "1.2 MB/s", or null when the row is not transferring.
String? speedLine(DownloadEntry entry) {
  if (entry.speedBps <= 0) return null;
  return '${formatBytes(entry.speedBps)}/s';
}

/// "2 min", "1 h 5 min", "less than a minute"; null when there is no estimate.
String? etaLine(DownloadEntry entry) {
  if (entry.speedBps <= 0) return null;
  final total = entry.bytesTotal;
  if (total <= 0 || total <= entry.bytesDone) return null;
  final seconds = ((total - entry.bytesDone) / entry.speedBps).round();
  if (seconds <= 0) return null;
  if (seconds < 60) return '< 1 min';
  if (seconds < 3600) return '${(seconds / 60).round()} min';
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  return minutes > 0 ? '$hours h $minutes min' : '$hours h';
}

/// The one-line state text under a row, split into segments ordered by
/// priority so a narrow row can drop ETA first, then speed.
class StatusLine {
  const StatusLine({
    required this.label,
    this.chip,
    this.segments = const [],
  });

  /// Short state word: "Running", "Paused", "Queued", "Completed", "Failed".
  final String label;

  /// Optional leading text shown inside the coloured chip, e.g. "Retry".
  final String? chip;

  final List<String> segments;

  /// Full line as it reads when every segment fits.
  String get full => [label, ...segments].join(' · ');
}

StatusLine statusLineFor(DownloadEntry entry) {
  final phase = phaseOf(entry);
  switch (phase) {
    case DownloadPhase.active:
      if (entry.status == 'preparing') {
        return const StatusLine(label: 'Starting…');
      }
      final note = (entry.error ?? '').trim();
      if (note.startsWith('Retrying') || note.startsWith('Switched to')) {
        return StatusLine(label: note);
      }
      return StatusLine(
        label: 'Downloading',
        segments: [
          if (sizeLine(entry).isNotEmpty) sizeLine(entry),
          if (speedLine(entry) != null) speedLine(entry)!,
          if (etaLine(entry) != null) etaLine(entry)!,
        ],
      );
    case DownloadPhase.paused:
      return StatusLine(
        label: 'Paused',
        segments: [if (sizeLine(entry).isNotEmpty) sizeLine(entry)],
      );
    case DownloadPhase.queued:
      return StatusLine(
        label: 'Queued',
        segments: [
          if (entry.bytesTotal > 0 && entry.bytesDone <= 0)
            '${entry.totalIsEstimate ? '~' : ''}${formatBytes(entry.bytesTotal)}',
        ],
      );
    case DownloadPhase.done:
      final quality = entry.quality.trim();
      final source = _sourceLabel(entry);
      return StatusLine(
        label: formatBytes(entry.bytesDone),
        segments: [
          if (quality.isNotEmpty && quality != 'auto') quality,
          if (source != null) source,
        ],
      );
    case DownloadPhase.failed:
      final reason = (entry.error ?? '').trim();
      return StatusLine(
        label: entry.status == 'canceled'
            ? 'Canceled'
            : (reason.isEmpty ? "Couldn't download" : 'Failed · $reason'),
        chip: 'Resume',
      );
  }
}

/// The server an entry came from, if one was recorded on the source.
String? _sourceLabel(DownloadEntry entry) {
  final server = entry.headers['x-server'] ?? entry.headers['server-name'];
  if (server != null && server.trim().isNotEmpty) return server.trim();
  final host = Uri.tryParse(entry.url)?.host ?? '';
  if (host.isEmpty) return null;
  return host.replaceFirst('www.', '');
}

/// A row's title with the show name removed, e.g.
/// "One Piece - Episode 1090 - The Fight" becomes "Episode 1090 - The Fight".
({String show, String label}) splitShowTitle(String title) {
  final trimmed = title.trim();
  final match = RegExp(r'^(.{2,}?)\s+[-\u2013\u2014]\s+(.+)$').firstMatch(trimmed);
  if (match == null) return (show: trimmed, label: trimmed);
  final show = match.group(1)!.trim();
  final rest = match.group(2)!.trim();
  if (!_looksEpisodic(rest)) return (show: trimmed, label: trimmed);
  return (show: show, label: rest);
}

final RegExp _episodeHint = RegExp(
  r'(\bE(?:p|pisode)?\.?\s*\d{1,4}\b|\bS\d{1,2}\s*[:\-]?\s*E\d{1,4}\b|\bseason\s*\d+\b)',
  caseSensitive: false,
);

bool _looksEpisodic(String text) => _episodeHint.hasMatch(text);

/// One section of the list: either a show with several episodes or a single
/// movie row.
class DownloadGroup {
  DownloadGroup({required this.id, required this.show, this.poster, this.thumbnail});

  final String id;
  final String show;
  final String? poster;
  final String? thumbnail;
  final List<DownloadEntry> entries = <DownloadEntry>[];

  bool get isShow => entries.length > 1;
  bool get hasRunning => entries.any((e) => e.status == 'running');

  int get activeCount =>
      entries.where((e) => e.status == 'running' || e.status == 'preparing').length;

  int get queuedCount => entries.where((e) => e.status == 'queued').length;

  int get pausedOnlyCount => entries.where((e) => e.status == 'paused').length;

  int get pausedCount => entries.where((e) => e.status == 'paused').length;

  /// Sum of finished bytes and the bytes already written by the rest.
  int get progressDone =>
      entries.fold<int>(0, (sum, e) => sum + (e.bytesDone > 0 ? e.bytesDone : 0));

  int get progressTotal => entries.fold<int>(
        0,
        (sum, e) => sum + (e.bytesTotal > 0 ? e.bytesTotal : e.bytesDone),
      );

  double get progress {
    final total = progressTotal;
    if (total <= 0) return 0;
    return (progressDone / total).clamp(0.0, 1.0);
  }

  /// "3 episodes · 1 downloading" for the group header.
  String get subtitle {
    final parts = <String>[];
    parts.add('${entries.length} episode${entries.length == 1 ? '' : 's'}');
    if (activeCount > 0) parts.add('$activeCount downloading');
    if (queuedCount > 0) parts.add('$queuedCount queued');
    if (pausedCount > 0) parts.add('$pausedCount paused');
    return parts.join(' · ');
  }
}

/// Groups rows by show, newest group first, groups that are downloading first.
/// Detail rows keep their database order inside a group.
List<DownloadGroup> groupDownloads(List<DownloadEntry> entries) {
  final groups = <String, DownloadGroup>{};
  final order = <String>[];
  for (final entry in entries) {
    final split = splitShowTitle(entry.title);
    // Stable series key: plugin + series id (from the download key), not the
    // (possibly changing) title text or list index.
    final keyParts = entry.key.split(':');
    // Stable series key when the key carries one (plugin + series id);
    // otherwise fall back to the show title so unkeyed rows still group.
    final seriesId = keyParts.length >= 2 ? keyParts[1] : split.show;
    final id = '${entry.moduleId}|$seriesId';
    var group = groups[id];
    if (group == null) {
      group = DownloadGroup(
        id: id,
        show: split.show,
        poster: entry.poster,
        thumbnail: entry.thumbnail,
      );
      groups[id] = group;
      order.add(id);
    }
    group.entries.add(entry);
  }
  final result = order.map((id) => groups[id]!).toList();
  for (final group in result) {
    // Episodes sorted by episode number (1, 2, 3), then creation order.
    group.entries.sort((a, b) {
      final an = _episodeNumber(a);
      final bn = _episodeNumber(b);
      if (an != 0 && bn != 0 && an != bn) return an.compareTo(bn);
      return a.createdAt.compareTo(b.createdAt);
    });
  }
  result.sort((a, b) {
    if (a.hasRunning != b.hasRunning) return a.hasRunning ? -1 : 1;
    final aNew = _newest(a);
    final bNew = _newest(b);
    return bNew.compareTo(aNew);
  });
  return result;
}

int _newest(DownloadGroup group) => group.entries
    .map((e) => e.createdAt.millisecondsSinceEpoch)
    .reduce((a, b) => a > b ? a : b);

/// Counts for the filter chips. Empty buckets are hidden in the UI.
Map<String, int> downloadCounts(List<DownloadEntry> entries) {
  var active = 0;
  var waiting = 0;
  var done = 0;
  var failed = 0;
  for (final entry in entries) {
    switch (phaseOf(entry)) {
      case DownloadPhase.active:
        active++;
        break;
      case DownloadPhase.queued:
      case DownloadPhase.paused:
        waiting++;
        break;
      case DownloadPhase.done:
        done++;
        break;
      case DownloadPhase.failed:
        failed++;
        break;
    }
  }
  return {
    'all': entries.length,
    'active': active,
    'waiting': waiting,
    'done': done,
    'failed': failed,
  };
}

/// Rows for one filter chip. [filter] is one of all/active/waiting/done/failed.
List<DownloadEntry> filterDownloads(List<DownloadEntry> entries, String filter) {
  switch (filter) {
    case 'active':
      return entries.where((e) => phaseOf(e) == DownloadPhase.active).toList();
    case 'waiting':
      return entries.where((e) {
        final p = phaseOf(e);
        return p == DownloadPhase.queued || p == DownloadPhase.paused;
      }).toList();
    case 'done':
      return entries.where((e) => phaseOf(e) == DownloadPhase.done).toList();
    case 'failed':
      return entries.where((e) => phaseOf(e) == DownloadPhase.failed).toList();
    default:
      return entries;
  }
}

/// Bytes the queue currently occupies: finished files plus what in-progress
/// rows have already written. [fileLengths] overrides tracked byte counts with
/// real file sizes when the caller has them.
int _episodeNumber(DownloadEntry e) {
  final m = RegExp(r'E(?:p|pisode)?\.?\s*(\d{1,4})', caseSensitive: false)
      .firstMatch(e.title);
  if (m != null) return int.tryParse(m.group(1)!) ?? 0;
  final m2 = RegExp(r'Episode\s*(\d{1,4})', caseSensitive: false).firstMatch(e.title);
  if (m2 != null) return int.tryParse(m2.group(1)!) ?? 0;
  return 0;
}

int usedBytes(List<DownloadEntry> entries, {Map<String, int>? fileLengths}) {
  var total = 0;
  for (final entry in entries) {
    if (entry.status == 'canceled') continue;
    final path = entry.localPath;
    if (path != null && fileLengths != null && fileLengths[path] != null) {
      total += fileLengths[path]!;
      continue;
    }
    total += entry.bytesDone > 0 ? entry.bytesDone : 0;
  }
  return total;
}
