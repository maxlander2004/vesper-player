import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:ffmpeg_kit_flutter_new_min/ffmpeg_kit.dart';
import 'package:dio/dio.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../db/app_database.dart';
import '../torrent/torrent_engine.dart';
import '../torrent/torrent_tracker.dart';
import '../feature_flags.dart';
import '../log.dart';
import '../models.dart';
import '../media_helpers.dart';
import 'download_notifications.dart';
import 'free_space.dart';
import 'hls_variant_choice.dart';
import 'size_memory.dart';
import 'size_probe.dart';
import 'subtitle_helpers.dart';
import 'download_retry.dart';
export 'download_retry.dart';

class DownloadException implements Exception {
  DownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

class _PauseSignal implements Exception {}

class _CancelSignal implements Exception {}

/// Raised when a URL answers with an HTML player page that names the real
/// media file; [_run] follows that file and retries.
class _MediaPageSignal implements Exception {
  _MediaPageSignal({required this.mediaUrl, required this.pageUrl});

  final String mediaUrl;
  final String pageUrl;
}

/// One failed HLS piece with enough detail to tell the server's answer apart
/// from a bad header, an expired signed link and an HTML/JSON error page.
class _SegmentFailure implements Exception {
  _SegmentFailure({
    required this.piece,
    required this.url,
    required this.status,
    required this.contentType,
    required this.bytes,
    required this.message,
  });

  /// Zero-based piece index in the media playlist, or null for the init/key.
  final int? piece;
  final String url;
  final int status;
  final String contentType;
  final int bytes;
  final String message;

  String get host => Uri.tryParse(url)?.host ?? '';

  /// A signed link that went stale usually answers 400/401/403/404/410, or
  /// hands back an HTML/JSON page where a video piece was expected.
  bool get looksExpired {
    final ct = contentType.toLowerCase();
    final text = message.toLowerCase();
    return status == 400 ||
        status == 401 ||
        status == 403 ||
        status == 404 ||
        status == 410 ||
        ct.contains('html') ||
        ct.contains('json') ||
        text.contains('html') ||
        text.contains('json') ||
        text.contains('expired');
  }

  /// What the row shows: a short plain reason, never a raw status code.
  String get short {
    final reason = shortDownloadReason(message.isEmpty ? 'HTTP $status' : message);
    return piece == null ? reason : 'piece $piece · $reason';
  }

  /// One diagnostics line: piece, host, status, type, bytes, headers, time.
  String logLine(Map<String, String> headers) {
    final ct = contentType.trim().isEmpty ? 'no content-type' : contentType;
    final profile = headers.isEmpty ? 'default' : headers.keys.join(',');
    return 'piece ${piece ?? '?'} · ${host.isEmpty ? 'unknown host' : host}'
        ' · HTTP ${status > 0 ? status : 'none'} · $ct · ${bytes}B'
        ' · headers: $profile · ${DateTime.now().toIso8601String()}';
  }

  _SegmentFailure forPiece(int index) => _SegmentFailure(
        piece: piece ?? index,
        url: url,
        status: status,
        contentType: contentType,
        bytes: bytes,
        message: message,
      );

  @override
  String toString() => message.isEmpty ? short : message;
}

/// Thrown when an HLS piece is refused and the episode has been re-resolved;
/// [_run] swaps in the new entry and resumes at the last written piece.
class _RetryWithRefreshedLink implements Exception {
  _RetryWithRefreshedLink(this.entry, this.failure);

  final DownloadEntry entry;
  final _SegmentFailure? failure;
}

/// Keeps the most recent piece failures in the row log: at most 20 lines,
/// with everything else (probe/prepare notes) left in order.
String appendHlsFailureLog(String? base, String line) {
  final lines =
      (base ?? '').split('\n').where((l) => l.trim().isNotEmpty).toList();
  lines.add(line);
  final failures = lines.where((l) => l.startsWith('piece ')).toList();
  if (failures.length <= 20) return lines.join('\n');
  final keep = failures.sublist(failures.length - 20).toSet();
  final head = lines.where((l) => !l.startsWith('piece '));
  return [...head, ...keep].join('\n');
}

/// First piece index not known to be on disk, given the stored JSON list of
/// completed piece indexes. Falls back to [fallback] when the state is absent
/// or corrupt.
int hlsResumeIndex(String? doneJson, int fallback, int total) {
  if (doneJson == null || doneJson.trim().isEmpty) return fallback;
  final done = <int>{};
  try {
    final decoded = jsonDecode(doneJson);
    if (decoded is List) {
      for (final value in decoded) {
        if (value is int && value >= 0 && value < total) done.add(value);
      }
    }
  } on Object {
    return fallback;
  }
  if (done.isEmpty) return fallback;
  var contiguous = 0;
  while (done.contains(contiguous)) {
    contiguous++;
  }
  return contiguous > fallback ? contiguous : fallback;
}

/// Label for a download row: the real quality, plus what was asked for when
/// the stream could not provide it exactly.
String qualityLabel({required String requested, required String actual}) {
  final r = requested.trim().toLowerCase();
  final a = actual.trim().toLowerCase();
  if (r.isEmpty || r == 'auto' || r == 'best' || a.isEmpty) {
    return actual.isEmpty ? requested : actual;
  }
  final rNum = r.replaceAll(RegExp(r'[^0-9]'), '');
  final aNum = a.replaceAll(RegExp(r'[^0-9]'), '');
  if (rNum.isNotEmpty && rNum == aNum) return actual;
  return '$actual · $requested requested';
}

/// A queued download request carrying state values from [AppState].
class DownloadRequest {
  const DownloadRequest({
    required this.itemKey,
    required this.moduleId,
    required this.title,
    required this.source,
    this.directory = '',
    this.quality = 'auto',
    this.wifiOnly = false,
    this.poster,
    this.payload = '{}',
    this.itemId = '',
    this.episodeId = '',
    this.season,
    this.episodeNumber,
    this.audio = '',
    this.probe,
    this.altSources = const [],
    this.chosenPluginId,
    this.variantUri,
    this.variantHeight,
    this.variantBandwidth,
    this.variantReason,
    this.audioUri,
  });

  final String itemKey;
  final String moduleId;
  final String title;
  final StreamSource source;
  final String directory;
  final String quality;
  final bool wifiOnly;
  final String? poster;
  final String payload;
  final String itemId;
  final String episodeId;
  final int? season;
  final int? episodeNumber;
  final String audio;

  /// Size the source picker already measured, so queuing never probes again.
  final ProbeResult? probe;

  /// Other servers for the same episode, used if [source] fails to deliver.
  final List<StreamSource> altSources;

  /// The plugin that answered for this row. Defaults to [moduleId].
  final String? chosenPluginId;

  /// Stored variant chosen when the user tapped a quality.
  final String? variantUri;
  final int? variantHeight;
  final int? variantBandwidth;
  final String? variantReason;

  /// URI of the external audio playlist, when audio is demuxed.
  final String? audioUri;
}

/// A serial download queue.
///
/// One item at a time on purpose: parallel segment grabs against the same host
/// are the quickest way to get rate limited, and a queue makes "download all of
/// season 2" degrade gracefully when episode 7 fails.
class DownloadService {
  DownloadService({
    AppDatabase? database,
    Dio? dio,
    Future<StreamSource?> Function(DownloadEntry entry)? sourceResolver,
  })  : _db = database ?? AppDatabase.instance,
        _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 60),
              sendTimeout: const Duration(seconds: 20),
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
              },
              followRedirects: true,
            )),
        _sourceResolver = sourceResolver;

  final AppDatabase _db;
  final Dio _dio;
  final Future<StreamSource?> Function(DownloadEntry entry)? _sourceResolver;
  final Map<int, CancelToken> _tokens = {};
  final Set<int> _paused = {};
  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// How many downloads may transfer at the same time. The user picks this in
  /// Settings → Downloads (1–8); four is the default because it keeps the
  /// phone's connection busy without tripping per-host rate limits.
  static const int minConcurrentDownloads = 1;
  static const int maxConcurrentLimit = 8;
  int _maxConcurrent = 4;
  int get maxConcurrentDownloads => _maxConcurrent;

  /// Changing the limit takes effect immediately: a raised limit wakes waiters
  /// so queued rows start at once, a lowered one lets running transfers finish
  /// and only starts new ones while under the new limit.
  set maxConcurrentDownloads(int value) {
    final next =
        value.clamp(minConcurrentDownloads, maxConcurrentLimit).toInt();
    if (next == _maxConcurrent) return;
    _maxConcurrent = next;
    while (_slotWaiters.isNotEmpty && _activeIds.length < _maxConcurrent) {
      final waiter = _slotWaiters.removeAt(0);
      if (!waiter.isCompleted) waiter.complete();
    }
    _wake();
  }

  final Set<int> _activeIds = <int>{};

  /// Number of times [_run] has started for each row id. Exposed for the
  /// download debug sheet so duplicate runs are visible.
  final Map<int, int> _runStartCounts = <int, int>{};
  final List<Completer<void>> _slotWaiters = <Completer<void>>[];
  Completer<void>? _wakeCompleter;
  bool _wakePending = false;

  /// Wakes the pump. A resume can land in the gap between the pump deciding
  /// there is nothing to run and going to sleep; that wake used to be dropped,
  /// so a resumed row stayed queued until some unrelated change arrived.
  void _wake() {
    final c = _wakeCompleter;
    _wakeCompleter = null;
    if (c != null && !c.isCompleted) {
      c.complete();
    } else {
      _wakePending = true;
    }
  }

  Future<void> _waitForWake() {
    if (_wakePending) {
      _wakePending = false;
      return Future<void>.value();
    }
    _wakeCompleter ??= Completer<void>();
    return _wakeCompleter!.future;
  }

  bool _running = false;
  // Per-download HLS results: several HLS jobs run at once now, so these can no
  // longer be single shared fields.
  final Map<int, int> _lastHlsEstimateById = <int, int>{};
  // Piece-level resume state written by the HLS loop, so the throttled
  // progress callback never overwrites it with a stale row copy.
  final Map<int, String> _hlsDoneJsonById = <int, String>{};
  final Map<int, int> _hlsResumeSegmentById = <int, int>{};
  final Map<int, VariantChoice?> _lastPickedVariantById =
      <int, VariantChoice?>{};

  Stream<void> get changes => _changes.stream;

  Future<Directory> downloadRoot() async {
    final saved = (await _db.setting('downloadDir'))?.trim() ?? '';
    Directory root;
    if (saved.isNotEmpty) {
      root = Directory(saved);
      // Prove the chosen folder is really writable before any job starts. On
      // Android 13 a path can be returned by the picker and still refuse
      // writes, so a failed probe here must stop the job instead of being
      // silently swapped for app storage.
      if (!await root.exists()) {
        try {
          await root.create(recursive: true);
        } catch (_) {
          throw FileSystemException(
            'PathAccessException: Cannot create file, path = '
            '"${root.path}" (OS Error: Operation not permitted, errno = 1)',
            root.path,
          );
        }
      }
      final probe = File(p.join(root.path, '.vesper_write_test'));
      try {
        await probe.writeAsString('ok', flush: true);
        if (await probe.exists()) await probe.delete();
      } catch (_) {
        throw FileSystemException(
          'PathAccessException: Cannot open file, path = '
          '"${probe.path}" (OS Error: Operation not permitted, errno = 1)',
          probe.path,
        );
      }
    } else {
      final base = await getApplicationDocumentsDirectory();
      root = Directory(p.join(base.path, 'downloads'));
      if (!await root.exists()) await root.create(recursive: true);
    }
    return root;
  }

  final Map<int, bool> _wifiOnlyById = {};
  final Map<int, String> _directoryById = {};

  Future<void> enqueue(DownloadRequest request) async {
    final source = request.source;
    if (source.url.isEmpty) {
      throw DownloadException('That source has no URL to download.');
    }
    final isTorrent = source.isTorrent;
    // Treat any .m3u8 URL as HLS even when the module forgot to set type.
    final urlLower = source.url.toLowerCase();
    final isHls = !isTorrent && (source.isHls || urlLower.contains('.m3u8'));
    final isDash = !isTorrent && urlLower.contains('.mpd');

    final requestedQuality =
        request.quality.trim().isEmpty ? 'auto' : request.quality.trim();
    final quality = isHls
        ? requestedQuality
        : (requestedQuality.trim().isNotEmpty &&
                requestedQuality.trim().toLowerCase() != 'auto'
            ? requestedQuality.trim()
            : (source.quality.trim().isNotEmpty
                ? source.quality.trim()
                : requestedQuality.trim()));

    // Insert the row first and return to the UI at once: no network call in
    // enqueue. The picker's size (when it has one) is stored as-is; anything
    // still missing is resolved by `_run` in its own preparing stage.
    final probe = kDownloadStartV2 ? request.probe : null;
    final id = await _db.enqueueDownload(DownloadEntry(
      key: request.itemKey,
      moduleId: request.moduleId,
      title: request.title,
      url: source.url,
      kind: isTorrent
          ? 'torrent'
          : (isHls ? 'hls' : (isDash ? 'dash' : 'file')),
      quality: quality,
      status: 'queued',
      bytesTotal: probe?.total ?? 0,
      totalIsEstimate: probe?.isEstimate ?? true,
      debugLog: probe?.debugLog ?? 'Starting…',
      headers: source.headers,
      createdAt: DateTime.now(),
      wifiOnly: request.wifiOnly,
      directory: request.directory,
      poster: request.poster,
      payload: _torrentPayloadFor(request.payload, source),
      itemId: request.itemId,
      episodeId: request.episodeId,
      season: request.season,
      episodeNumber: request.episodeNumber,
      audio: request.audio,
      subtitlesJson: normalizeSubtitlesJson(source.subtitles),
      altSourcesJson: request.altSources.isEmpty
          ? null
          : jsonEncode(request.altSources.map((s) => s.toJson()).toList()),
      chosenPluginId: request.chosenPluginId ?? request.moduleId,
      variantUri: request.variantUri,
      variantHeight: request.variantHeight,
      variantBandwidth: request.variantBandwidth,
      variantReason: request.variantReason,
      audioUri: request.audioUri,
    ));
    if (id > 0) {
      _wifiOnlyById[id] = request.wifiOnly;
      _directoryById[id] = request.directory;
    }
    _changes.add(null);
    _wake();
    unawaited(_pump());
    if (id <= 0) {
      throw DownloadException('The queue rejected the item.');
    }
  }

  /// Parses the stored alternate servers for a row.
  static List<StreamSource> parseAltSources(String? json) {
    if (json == null || json.trim().isEmpty) return const <StreamSource>[];
    try {
      final decoded = jsonDecode(json);
      if (decoded is! List) return const <StreamSource>[];
      return decoded
          .whereType<Map>()
          .map((raw) => StreamSource.fromJson(Map<String, dynamic>.from(raw)))
          .where((s) => s.url.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const <StreamSource>[];
    }
  }

  static String _torrentPayloadFor(String payload, StreamSource source) {
    if (!source.isTorrent) return payload;
    Map<String, dynamic> base = <String, dynamic>{};
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) base = Map<String, dynamic>.from(decoded);
    } on Object {
      base = <String, dynamic>{};
    }
    base['torrent'] = <String, dynamic>{
      'infoHash': source.torrentInfoHash,
      'trackers': source.torrentTrackers,
      'fileIdx': source.torrentFileIndex,
      'fileName': source.torrentFileName,
    };
    try {
      return jsonEncode(base);
    } on Object {
      return payload;
    }
  }

  void cancel(int id) {
    _tokens[id]?.cancel('canceled by user');
  }

  /// Pauses an in-flight or queued download. The partial file is kept so the
  /// download can be resumed later, even days afterwards.
  Future<void> pause(int id) async {
    if (id < 0) return;
    _paused.add(id);
    final token = _tokens[id];
    if (token != null) {
      token.cancel('paused by user');
      return;
    }
    final entries = await _db.downloads();
    for (final entry in entries) {
      if (entry.id == id) {
        await _db.updateDownload(entry.copyWith(status: 'paused'));
        _changes.add(null);
        _wake();
        break;
      }
    }
  }

  /// Pauses every in-flight and queued download at once. Partial files stay on
  /// disk so [resumeAll] continues where each one stopped.
  Future<void> pauseAll() async {
    final entries = await _db.downloads();
    for (final entry in entries) {
      final id = entry.id;
      if (id == null) continue;
      if (entry.status != 'running' &&
          entry.status != 'queued' &&
          entry.status != 'preparing') {
        continue;
      }
      _paused.add(id);
      final token = _tokens[id];
      if (token != null) {
        token.cancel('paused by user');
      } else {
        await _db.updateDownload(
          entry.copyWith(status: 'paused', speedBps: 0, error: ''),
        );
      }
    }
    _changes.add(null);
  }

  /// Queues every paused or failed download again.
  Future<void> resumeAll() async {
    final entries = await _db.downloads();
    var resumed = false;
    for (final entry in entries) {
      final id = entry.id;
      if (id == null) continue;
      if (entry.status != 'paused' && entry.status != 'failed') continue;
      _paused.remove(id);
      await _db.updateDownload(
        entry.copyWith(status: 'queued', error: '', speedBps: 0),
      );
      resumed = true;
    }
    if (resumed) {
      _changes.add(null);
      _wake();
      unawaited(_pump());
    }
  }

  /// Stops everything: running transfers are cancelled and queued rows are
  /// marked canceled. Rows and partial files stay so they can be resumed or
  /// deleted one by one.
  Future<void> cancelAll() async {
    final entries = await _db.downloads();
    for (final entry in entries) {
      final id = entry.id;
      if (id == null) continue;
      if (entry.status == 'done' || entry.status == 'canceled') continue;
      _paused.remove(id);
      final token = _tokens[id];
      if (token != null) {
        token.cancel('canceled by user');
      } else {
        await _db.updateDownload(
          entry.copyWith(
            status: 'canceled',
            error: 'canceled by user',
            speedBps: 0,
          ),
        );
      }
    }
    _changes.add(null);
  }

  /// Resumes a paused or failed download from the partial file on disk.
  Future<void> resume(int id) async {
    if (id < 0) return;
    _paused.remove(id);
    final entries = await _db.downloads();
    for (final entry in entries) {
      if (entry.id == id) {
        await _db.updateDownload(entry.copyWith(status: 'queued', error: ''));
        _changes.add(null);
        _wake();
        unawaited(_pump());
        break;
      }
    }
  }

  Future<void> deleteDownload(DownloadEntry entry) async {
    final id = entry.id;
    if (id != null) {
      cancel(id);
      await _db.deleteDownload(id);
    }
    // Delete only this row's own files. Several episodes of a show share one
    // folder, so never delete the folder recursively.
    final path = entry.localPath;
    if (path != null && path.isNotEmpty) {
      final file = File(path);
      final dir = file.parent;
      if (await dir.exists()) {
        final names = <String>{p.basename(path)};
        final jobHash =
            sha256.convert(utf8.encode(entry.key)).toString().substring(0, 16);
        final stem = p.basenameWithoutExtension(path);
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          final name = p.basename(entity.path);
          final isOwnPart = name.startsWith('$jobHash.');
          final isOwnSubtitle = name.startsWith('$stem.') &&
              const ['.srt', '.vtt', '.ass', '.ssa']
                  .any((ext) => name.toLowerCase().endsWith(ext));
          if (isOwnPart || isOwnSubtitle) names.add(name);
        }
        for (final name in names) {
          final own = File(p.join(dir.path, name));
          try {
            if (await own.exists()) await own.delete();
          } on Object {
            // Keep going; the row is already gone.
          }
        }
        try {
          if (await dir.list().isEmpty) await dir.delete();
        } on Object {
          // Folder still holds another episode or a file we do not own.
        }
      } else if (await file.exists()) {
        await file.delete();
      }
    }
    _changes.add(null);
  }

  /// Removes files no queue row points at, which is what actually reclaims
  /// space after a database reset or a failed unzip.
  Future<int> pruneOrphans() async {
    final root = await downloadRoot();
    final knownDirs = <String>{};
    for (final entry in await _db.downloads()) {
      if (entry.localPath != null && entry.localPath!.isNotEmpty) {
        knownDirs.add(File(entry.localPath!).parent.path);
      }
    }
    var removed = 0;
    await for (final entity in root.list(followLinks: false)) {
      if (entity is Directory) {
        if (knownDirs.contains(entity.path)) continue;
        await entity.delete(recursive: true);
        removed++;
      } else if (entity is File) {
        if (knownDirs.any((d) => entity.path.startsWith(d))) continue;
        await entity.delete();
        removed++;
      }
    }
    return removed;
  }

  void _releaseSlot(int id) {
    _activeIds.remove(id);
    if (_slotWaiters.isNotEmpty) {
      final waiter = _slotWaiters.removeAt(0);
      if (!waiter.isCompleted) waiter.complete();
    }
    _wake();
  }

  Future<DownloadEntry?> _nextRunnable() async {
    final all = await _db.downloads();
    final queued = all.where((e) {
      final id = e.id;
      // Never re-claim a row that this process is already running. This is
      // the guard that prevents duplicate _run tasks for one row.
      if (id != null && (_activeIds.contains(id) || _tokens.containsKey(id))) {
        return false;
      }
      // Pump picks genuinely idle rows. 'preparing' rows left over from a
      // previous process are recovered to 'queued' at app start, but accept
      // them here too for safety.
      return e.status == 'queued' || e.status == 'preparing';
    }).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    if (queued.isEmpty) return null;
    final wifi = await _isWifi();
    for (final e in queued) {
      final isWifiOnly = e.wifiOnly || (_wifiOnlyById[e.id ?? -1] ?? false);
      if (isWifiOnly && !wifi) continue;
      return e;
    }
    // Only wifi-only rows remain; return the first so caller can wait.
    return queued.first;
  }

  /// Runs up to [maxConcurrentDownloads] items at once, starting another as
  /// soon as one finishes. The queue is stored in the database, so the app can
  /// be restarted and still resume every row.
  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      final all0 = await _db.downloads();
      final total = all0
          .where((e) =>
              e.status == 'queued' ||
              e.status == 'preparing' ||
              e.status == 'running' ||
              e.status == 'paused')
          .length;
      var index = 0;
      while (true) {
        if (_activeIds.length >= _maxConcurrent) {
          await _waitForWake();
          continue;
        }
        final next = await _nextRunnable();
        if (next == null) {
          if (_activeIds.isEmpty) break;
          await _waitForWake();
          continue;
        }
        final id = next.id;
        if (id == null) break;
        final isWifiOnly = next.wifiOnly || (_wifiOnlyById[id] ?? false);
        if (isWifiOnly && !await _isWifi()) {
          if (_activeIds.isEmpty) {
            await _waitUntilWifi();
            _wake();
          } else {
            await Future<void>.delayed(const Duration(seconds: 3));
          }
          continue;
        }
        // Atomic claim: refuse to start if already present.
        if (!_activeIds.add(id)) continue;
        final claimed = next.copyWith(status: 'preparing');
        await _db.updateDownload(claimed);
        // Never start a file that cannot fit: the row says why, instead of
        // failing halfway with a write error.
        final spaceError = await _spaceErrorFor(claimed);
        if (spaceError != null) {
          await _db.updateDownload(claimed.copyWith(
            status: 'failed',
            error: spaceError,
          ));
          _activeIds.remove(id);
          _changes.add(null);
          continue;
        }
        index++;
        final slotId = id;
        final currentIndex = index;
        unawaited(_run(claimed, index: currentIndex, total: total)
            .whenComplete(() => _releaseSlot(slotId)));
      }
    } finally {
      _running = false;
      await DownloadNotificationManager.instance.stop();
      _changes.add(null);
      final leftover = await _db.nextQueued();
      if (leftover != null) unawaited(_pump());
    }
  }

  /// Null when [entry] can start; otherwise the reason it must not.
  Future<String?> _spaceErrorFor(DownloadEntry entry) async {
    final total = entry.bytesTotal;
    if (total <= 0) return null;
    try {
      final root = await downloadRoot();
      final free = await freeBytesOn(root.path);
      return spaceShortfall(free, total);
    } on Object catch (e, s) {
      AppLog.caught('check free space before download', e, s);
      return null;
    }
  }

  /// Whether the device is on wifi.
  ///
  /// A platform that cannot answer is treated as wifi: the wifi-only rule is a
  /// courtesy, and letting a connectivity error escape here used to abort the
  /// whole pump, so resuming a row looked like it did nothing.
  Future<bool> _isWifi() async {
    try {
      final result = await Connectivity().checkConnectivity();
      return result.contains(ConnectivityResult.wifi);
    } on Object {
      return true;
    }
  }

  Future<void> _waitUntilWifi() async {
    final completer = Completer<void>();
    final subscription = Connectivity().onConnectivityChanged.listen((result) {
      if (result.contains(ConnectivityResult.wifi) && !completer.isCompleted) {
        completer.complete();
      }
    });
    await completer.future;
    await subscription.cancel();
  }

  Future<void> _run(DownloadEntry initialEntry,
      {int index = 1, int total = 1}) async {
    var entry = initialEntry;
    final id = entry.id;
    if (id == null) return;
    // Guard: never run two _run for the same id.
    if (_tokens.containsKey(id)) return;
    // Re-read the row so bytesDone/headers/alt sources aren't overwritten
    // with the stale copy captured before updates.
    try {
      final rows = await _db.downloads();
      for (final r in rows) {
        if (r.id == id) {
          entry = r;
          break;
        }
      }
    } catch (e, s) {
      AppLog.caught('read download row before start', e, s);
    }
    initialEntry = entry;
    _runStartCounts[id] = (_runStartCounts[id] ?? 0) + 1;
    final token = CancelToken();
    _tokens[id] = token;
    _lastHlsEstimateById.remove(id);
    _hlsDoneJsonById.remove(id);
    _hlsResumeSegmentById.remove(id);
    // "Starting…" until the first bytes move; _run shows a probe/prepare stage
    // that never blocks the queue and never fails the row on its own.
    var current = entry.copyWith(
      status: kDownloadStartV2 ? 'preparing' : 'running',
      error: '',
    );
    // A "pause all" may land between claiming the row and this point.
    if (_paused.contains(id)) {
      _tokens.remove(id);
      await _db.updateDownload(entry.copyWith(status: 'paused', speedBps: 0));
      _changes.add(null);
      return;
    }
    await _db.updateDownload(current);
    _changes.add(null);
    unawaited(DownloadNotificationManager.instance.start());
    unawaited(DownloadNotificationManager.instance.update(
      title: entry.title,
      doneBytes: entry.bytesDone,
      totalBytes: entry.bytesTotal,
      current: index,
      queued: total,
    ));

    try {
      final baseRoot = await downloadRoot();
      final overrideDir = (entry.directory ?? _directoryById[id] ?? '').trim();
      Directory root;
      if (overrideDir.isNotEmpty) {
        root = Directory(overrideDir);
        if (!await root.exists()) {
          try {
            await root.create(recursive: true);
          } catch (_) {
            throw FileSystemException(
              'PathAccessException: Cannot create file, path = '
              '"${root.path}" (OS Error: Operation not permitted, errno = 1)',
              root.path,
            );
          }
        }
        final probe = File(p.join(root.path, '.vesper_write_test'));
        try {
          await probe.writeAsString('ok', flush: true);
          if (await probe.exists()) await probe.delete();
        } catch (_) {
          throw FileSystemException(
            'PathAccessException: Cannot open file, path = '
            '"${probe.path}" (OS Error: Operation not permitted, errno = 1)',
            probe.path,
          );
        }
      } else {
        root = baseRoot;
        if (!await root.exists()) await root.create(recursive: true);
      }
      var jobHash =
          sha256.convert(utf8.encode(entry.key)).toString().substring(0, 16);
      // Group downloads by title under the chosen folder so a series lands in
      // one folder (e.g. "Naruto") instead of a hash-named directory.
      final folderName = safeFolderName(entry.title);
      var jobDir = Directory(
          p.join(root.path, folderName.isEmpty ? jobHash : folderName));
      if (!await jobDir.exists()) await jobDir.create(recursive: true);
      var target = File(p.join(jobDir.path, '$jobHash.part'));

      if (await target.exists()) {
        current = current.copyWith(bytesDone: await target.length());
        await _db.updateDownload(current);
        _changes.add(null);
      }

      if (kDownloadStartV2) {
        // Preparing stage: one cached probe (the picker usually already ran it)
        // fills in the size and confirms the server, then the row switches to
        // "Downloading". A dead server is swapped for an alternate here.
        final stopwatch = Stopwatch()..start();
        var probe = await _probeEntry(entry);
        var hops = 0;
        // An HTML answer is not fatal here: the downloader follows the player
        // page to the real file. Only a refusing or dead server is swapped now.
        while (
            !probe.ok &&
            probe.status != 'html' &&
            probe.status != 'protected' &&
            !probe.hasSize &&
            hops < 3) {
          final switched = await _switchToAlternate(
            current,
            reason: probe.reason.isEmpty ? 'No answer' : probe.reason,
          );
          if (switched == null) break;
          entry = switched;
          current = switched;
          hops++;
          probe = await _probeEntry(entry);
        }
        if (probe.status == 'protected') {
          current = current.copyWith(
            status: 'failed',
            error: 'This source is DRM protected and cannot be downloaded.',
            speedBps: 0,
          );
          await _db.updateDownload(current);
          _changes.add(null);
          throw DownloadException(
            'This source is DRM protected and cannot be downloaded.',
          );
        }
        if (probe.hasSize) {
          current = current.copyWith(
            bytesTotal: probe.total,
            totalIsEstimate: probe.isEstimate,
          );
        }
        // Reuse the exact header profile the probe proved works, otherwise a
        // source that needed a page Referer could pass the probe then 403.
        final winning = probe.headers;
        if (probe.ok && winning != null && winning.isNotEmpty) {
          entry = entry.copyWith(headers: winning);
          current = current.copyWith(headers: winning);
        }
        current = current.copyWith(
          status: 'running',
          error: '',
          debugLog: '${current.debugLog ?? ''}\n'
              'run #${_runStartCounts[id] ?? 1} · host ${Uri.tryParse(entry.url)?.host ?? ''}\n'
              'Prepared in ${stopwatch.elapsedMilliseconds}ms · ${probe.status}'
              '${probe.reason.isEmpty ? '' : ' (${probe.reason})'}\n'
              '${probe.headers == null ? 'headers: default' : 'headers: ${probe.headers}'}\n'
              '${probe.debugLog}',
        );
        await _db.updateDownload(current);
        _changes.add(null);
      }

      DateTime lastProgress = DateTime.fromMillisecondsSinceEpoch(0);
      int lastProgressBytes = entry.bytesDone;
      Future<void> progress(int done, int bytesTotal,
          {bool isEstimate = false}) async {
        final now = DateTime.now();
        if (now.difference(lastProgress).inMilliseconds < 500 &&
            (bytesTotal <= 0 || done < bytesTotal)) {
          return;
        }
        final elapsedMs = now.difference(lastProgress).inMilliseconds;
        int speed = current.speedBps;
        if (elapsedMs > 0 && done > lastProgressBytes) {
          speed = ((done - lastProgressBytes) * 1000 / elapsedMs).round();
        }
        lastProgress = now;
        lastProgressBytes = done;
        // One size per row: the total queued with the row is the total it keeps
        // while it downloads. Progress only moves bytesDone; it never rewrites
        // the stored total or its estimate flag.
        var newTotal = current.bytesTotal;
        var newEstimate = current.totalIsEstimate;
        if (newTotal <= 0 && bytesTotal > 0) {
          newTotal = bytesTotal;
          newEstimate = isEstimate;
        }
        if (newTotal > 0 && newTotal < done) {
          // Never show a total smaller than the bytes already written.
          newTotal = done;
          newEstimate = current.totalIsEstimate;
        }
        var debug = current.debugLog;
        // Bytes are moving again: drop a "Retrying…" note so the row reads
        // "Downloading" while it transfers.
        final note = current.error ?? '';
        final hlsDone = _hlsDoneJsonById[id];
        final hlsResume = _hlsResumeSegmentById[id];
        current = current.copyWith(
          bytesDone: done,
          bytesTotal: newTotal,
          totalIsEstimate: newEstimate,
          speedBps: speed,
          error: note.startsWith('Retrying') ? '' : note,
          debugLog: debug,
          resumeSegment: hlsResume ?? current.resumeSegment,
          hlsDoneJson: hlsDone ?? current.hlsDoneJson,
        );
        await _db.updateDownload(current);
        _changes.add(null);
        unawaited(DownloadNotificationManager.instance.update(
          title: entry.title,
          doneBytes: done,
          totalBytes: newTotal,
          current: index,
          queued: total,
        ));
      }

      // Download subtitles silently at the start of the job.
      try {
        await _downloadSubtitles(entry, jobDir, token);
        // The subtitle step saves its own row. Carry that result into this run,
        // or the finishing update below writes back the copy this run started
        // with and erases the failure the user must see on the row.
        for (final row in await _db.downloads()) {
          if (row.id == current.id) {
            current = current.copyWith(subtitleError: row.subtitleError ?? '');
            break;
          }
        }
      } catch (e, s) {
        AppLog.caught('download subtitles at job start', e, s);
      }
      // Retry with backoff so a transient failure does not kill the item.
      // Paused or canceled downloads are not retried.
      var attempt = 0;
      var pageHops = 0;
      // A signed link is re-resolved at most once per run; after that the
      // failure is reported with its piece number instead of looping.
      var linkRefreshes = 0;
      // A 0-byte failure retries the same URL once before switching alternate.
      var zeroByteRetried = false;
      const maxAttempts = 6; // one try plus five backoffs
      String? resultPath;
      while (true) {
        try {
          if (entry.kind == 'hls') {
            resultPath = await _downloadHls(
              entry,
              jobDir,
              token,
              progress,
              allowRefresh: linkRefreshes < 1,
            );
            final picked = _lastPickedVariantById[id];
            if (picked != null) {
              current = current.copyWith(
                quality: qualityLabel(
                  requested: entry.quality,
                  actual: picked.qualityLabel,
                ),
              );
              await _db.updateDownload(current);
              _changes.add(null);
            } else if (entry.variantHeight != null &&
                entry.variantHeight! > 0) {
              current = current.copyWith(quality: '${entry.variantHeight}p');
              await _db.updateDownload(current);
              _changes.add(null);
            }
            final hlsEstimate = _lastHlsEstimateById[id] ?? 0;
            if (hlsEstimate > 0) {
              current = current.copyWith(
                debugLog:
                    '${current.debugLog ?? ''}\nFinal total: $hlsEstimate (HLS estimate)',
              );
              await _db.updateDownload(current);
            }
          } else if (entry.kind == 'dash' ||
              entry.url.toLowerCase().contains('.mpd')) {
            throw DownloadException(
                "This source can't be downloaded. Try another source.");
          } else if (entry.kind == 'torrent') {
            resultPath = await _downloadTorrent(entry, target, token, progress);
          } else {
            final fileTotal =
                await _downloadFile(entry, target, token, progress);
            if (fileTotal > 0) {
              current = current.copyWith(
                debugLog:
                    '${current.debugLog ?? ''}\nFinal total: $fileTotal (response)',
              );
              await _db.updateDownload(current);
            }
            if (!await target.exists() || await target.length() == 0) {
              throw DownloadException('File is empty, retry');
            }
            resultPath = target.path;
          }
          break;
        } on _MediaPageSignal catch (signal) {
          pageHops++;
          if (pageHops > 3) {
            throw DownloadException(
              'That source kept opening a web page instead of a media file. '
              'Try another source for this episode.',
            );
          }
          final playable = signal.mediaUrl;
          final looksHls = playable.toLowerCase().contains('m3u8');
          final pageHeaders = Map<String, String>.from(entry.headers);
          pageHeaders.putIfAbsent('Referer', () => signal.pageUrl);
          entry = entry.copyWith(
            url: playable,
            kind: looksHls ? 'hls' : 'file',
            headers: pageHeaders,
          );
          current = current.copyWith(
            url: playable,
            kind: looksHls ? 'hls' : 'file',
            headers: pageHeaders,
            error: '',
            debugLog:
                '${current.debugLog ?? ''}\nFollowed player page to: $playable',
          );
          await _db.updateDownload(current);
          _changes.add(null);
          jobHash = sha256
              .convert(utf8.encode(entry.key))
              .toString()
              .substring(0, 16);
          jobDir = Directory(p.join(
            root.path,
            safeFolderName(entry.title).isEmpty
                ? jobHash
                : safeFolderName(entry.title),
          ));
          if (!await jobDir.exists()) await jobDir.create(recursive: true);
          target = File(p.join(jobDir.path, '$jobHash.part'));
          zeroByteRetried = false;
          attempt = 0;
          continue;
        } on _RetryWithRefreshedLink catch (signal) {
          // The HLS run already re-resolved the episode after one piece was
          // refused. Swap in the fresh playlist and resume from the last piece
          // written; the partial file and its piece indexes are kept.
          linkRefreshes++;
          entry = signal.entry;
          final failure = signal.failure;
          current = current.copyWith(
            url: entry.url,
            headers: entry.headers,
            kind: entry.kind,
            quality: entry.quality,
            status: 'running',
            speedBps: 0,
            bytesTotal:
                entry.bytesTotal > 0 ? entry.bytesTotal : current.bytesTotal,
            totalIsEstimate: entry.totalIsEstimate,
            error: failure?.short ?? '',
            debugLog: '${current.debugLog ?? ''}\n'
                'Re-resolved the link after ${failure?.short ?? 'a refusal'}; '
                'resuming at the last completed piece',
            resumeToken: null,
          );
          await _db.updateDownload(current);
          _changes.add(null);
          attempt = 0;
          continue;
        } on Object catch (error) {
          if (token.isCancelled) {
            if (_paused.contains(id)) throw _PauseSignal();
            throw _CancelSignal();
          }
          // A folder that cannot be written is not a real download failure:
          // pause the row with the folder message so the user can fix the
          // location and resume instead of seeing a failed job.
          if (isPermanentPathError(error)) {
            current = current.copyWith(
              status: 'paused',
              error: permanentDownloadErrorMessage(error),
              speedBps: 0,
            );
            await _db.updateDownload(current);
            _changes.add(null);
            rethrow;
          }
          // Permanent errors (permission, space, path, DRM) never retry.
          if (isPermanentDownloadError(error)) {
            current = current.copyWith(
              status: 'failed',
              error: permanentDownloadErrorMessage(error),
              speedBps: 0,
            );
            await _db.updateDownload(current);
            _changes.add(null);
            rethrow;
          }
          // Record exactly which piece stopped and what the server said.
          if (error is _SegmentFailure) {
            current = current.copyWith(
              status: 'running',
              error: error.short,
              debugLog: appendHlsFailureLog(
                  current.debugLog, error.logLine(entry.headers)),
              resumeSegment: _hlsResumeSegmentById[id] ?? current.resumeSegment,
              hlsDoneJson: _hlsDoneJsonById[id] ?? current.hlsDoneJson,
            );
            await _db.updateDownload(current);
            _changes.add(null);
          }
          // Pick up the piece-level resume state _downloadHls persisted.
          try {
            for (final r in await _db.downloads()) {
              if (r.id == id) {
                entry = r;
                break;
              }
            }
          } catch (e, s) {
            AppLog.caught('read download row after a failed attempt', e, s);
          }
          // Refresh an expired signed link once, then retry from scratch.
          if (_sourceResolver != null &&
              linkRefreshes < 1 &&
              _isExpiredError(error)) {
            final refreshed = await _refreshEntry(entry);
            if (refreshed != null) {
              entry = refreshed;
              // Resume on the new URL: keep the partial file and bytesDone.
              final keptBytes = current.bytesDone > 0
                  ? current.bytesDone
                  : (await target.exists() ? await target.length() : 0);
              current = current.copyWith(
                url: refreshed.url,
                headers: refreshed.headers,
                kind: refreshed.kind,
                quality: refreshed.quality,
                bytesDone: keptBytes,
                bytesTotal: refreshed.bytesTotal > 0
                    ? refreshed.bytesTotal
                    : current.bytesTotal,
                totalIsEstimate: refreshed.totalIsEstimate,
                debugLog:
                    '${current.debugLog ?? ''}\nResumed on refreshed link: $keptBytes bytes kept',
                resumeToken: null,
                error: '',
              );
              await _db.updateDownload(current);
              _changes.add(null);
              // Recompute the job folder for the new URL.
              jobHash = sha256
                  .convert(utf8.encode(entry.key))
                  .toString()
                  .substring(0, 16);
              jobDir = Directory(p.join(
                  root.path,
                  safeFolderName(entry.title).isEmpty
                      ? jobHash
                      : safeFolderName(entry.title)));
              if (!await jobDir.exists()) await jobDir.create(recursive: true);
              target = File(p.join(jobDir.path, '$jobHash.part'));
              linkRefreshes++;
              zeroByteRetried = false;
              attempt = 0;
              continue;
            }
          }
          // Network loss is not a failure: keep the partial and wait.
          if (_isConnectivityError(error)) {
            final savedBytes = current.bytesDone > 0
                ? current.bytesDone
                : (await target.exists() ? await target.length() : 0);
            current = current.copyWith(
              status: 'paused',
              error: 'Waiting for network - ${_formatBytes(savedBytes)} saved',
              speedBps: 0,
              bytesDone: savedBytes,
            );
            await _db.updateDownload(current);
            _changes.add(null);
            final wifiOnly = entry.wifiOnly || (_wifiOnlyById[id] ?? false);
            await _waitForNetwork(wifiOnly, token);
            zeroByteRetried = false;
            attempt = 0;
            continue;
          }
          // Nothing landed on disk yet: retry the same URL once, then try the
          // next-best server for the same episode before spending retries on a
          // dead or refusing host.
          if (kDownloadStartV2 && current.bytesDone <= 0) {
            if (!zeroByteRetried) {
              zeroByteRetried = true;
              // fall through to the normal retry below (same URL, once)
            } else {
              final switched = await _switchToAlternate(
                current,
                reason: _short(error),
              );
              if (switched != null) {
                zeroByteRetried = false;
                entry = switched;
                current = switched;
                target = File(p.join(jobDir.path, '$jobHash.part'));
                if (await target.exists()) await target.delete();
                attempt = 0;
                pageHops = 0;
                continue;
              }
              // No different host to switch to: stop with a plain message.
              final errLower = error.toString().toLowerCase();
              if (errLower.contains('429') || errLower.contains('throttled')) {
                final host = Uri.tryParse(current.url)?.host ?? 'this host';
                current = current.copyWith(
                  status: 'failed',
                  error: '$host is rate limited. Try again in a minute.',
                  speedBps: 0,
                );
                await _db.updateDownload(current);
                _changes.add(null);
                rethrow;
              }
            }
          }
          // A 403/401 refusal is not retried with backoff: the ladder and the
          // alternate switch above already did their work.
          final errText = error.toString().toLowerCase();
          if (errText.contains('refused the download') ||
              errText.contains('server refused') ||
              errText.contains('(403)') ||
              errText.contains('(401)') ||
              errText.contains('(400)') ||
              errText.contains('(404)') ||
              errText.contains('(410)') ||
              errText.contains('bad request') ||
              errText.contains('link expired') ||
              errText.contains('html') ||
              errText.contains('json') ||
              errText.contains('not a video') ||
              errText.contains('empty response')) {
            rethrow;
          }
          attempt++;
          if (attempt >= maxAttempts) rethrow;
          final is429 = errText.contains('429') || errText.contains('throttled');
          int backoff;
          if (is429) {
            final retryAfter = _parseRetryAfterSeconds(error.toString());
            if (retryAfter != null) {
              backoff = retryAfter.clamp(1, 90);
            } else {
              const seq = [5, 10, 20, 40];
              backoff = seq[(attempt - 1).clamp(0, seq.length - 1)];
            }
          } else {
            backoff = const [1, 2, 4, 8, 16][(attempt - 1).clamp(0, 4)];
          }
          final pieceNote = kHlsRecoveryV2 && error is _SegmentFailure
              ? ' · ${error.short}'
              : '';
          final host = Uri.tryParse(current.url)?.host ?? '';
          final altsLeft =
              parseAltSources(current.altSourcesJson).length;
          final logLine = is429
              ? '429 on $host, waiting ${backoff}s, $altsLeft alternate(s) left'
              : 'Attempt ${attempt + 1} failed after ${_short(error)}; '
                  'retrying in ${backoff}s';
          current = current.copyWith(
            status: 'running',
            speedBps: 0,
            error: 'Retrying ($attempt/${maxAttempts - 1})$pieceNote',
            debugLog: '${current.debugLog ?? ''}\n$logLine',
          );
          await _db.updateDownload(current);
          _changes.add(null);
          await Future<void>.delayed(
            Duration(
              seconds: backoff,
              milliseconds: Random().nextInt(300),
            ),
          );
        }
      }

      if ((current.error ?? '').isNotEmpty) {
        current = current.copyWith(error: '');
        await _db.updateDownload(current);
        _changes.add(null);
      }
      final doneFile = File(resultPath);
      final doneLen = await doneFile.length();
      // Give the finished file a proper, single-file name instead of a hash.part.
      final desiredName = _fileNameFor(entry, resultPath);
      // Avoid clobbering an existing file with the same name (e.g. two episodes
      // that sanitize to the same stem): pick a clash-safe name.
      var finalName = desiredName;
      var clash = 1;
      while (await File(p.join(doneFile.parent.path, finalName)).exists() &&
          p.join(doneFile.parent.path, finalName) != doneFile.path) {
        final ext = p.extension(desiredName);
        final stem = p.basenameWithoutExtension(desiredName);
        finalName = '$stem ($clash)$ext';
        clash++;
      }
      final renamedFile = File(p.join(doneFile.parent.path, finalName));
      File finalFile = doneFile;
      try {
        if (doneFile.path != renamedFile.path) {
          await doneFile.rename(renamedFile.path);
          finalFile = renamedFile;
        }
      } catch (_) {
        finalFile = doneFile;
      }
      // Rename downloaded subtitle sidecars to the final video stem. The
      // temporary name is `<jobHash>.<lang>...`; replace the hash prefix with
      // the final stem so qualifiers survive. A failed rename keeps the file
      // and is recorded on the row instead of being swallowed.
      try {
        final jobHash =
            sha256.convert(utf8.encode(entry.key)).toString().substring(0, 16);
        final finalStem = p.basenameWithoutExtension(finalFile.path);
        final dir = finalFile.parent;
        final tempSubs = dir
            .listSync()
            .whereType<File>()
            .where((f) => p.basename(f.path).startsWith('$jobHash.'))
            .toList();
        for (final f in tempSubs) {
          final rest = p.basename(f.path).substring(jobHash.length + 1);
          final outFile = File(p.join(dir.path, '$finalStem.$rest'));
          try {
            if (outFile.path != f.path && await outFile.exists()) {
              await outFile.delete();
            }
            if (outFile.path != f.path) {
              await f.rename(outFile.path);
            }
          } catch (error) {
            // Keep the file under its temporary name and record the failure.
            current = current.copyWith(
              subtitleError: 'Subtitle rename failed: ${_short(error)}',
            );
            await _db.updateDownload(current);
            _changes.add(null);
          }
        }
      } catch (error) {
        current = current.copyWith(
          subtitleError: 'Subtitle rename failed: ${_short(error)}',
        );
        await _db.updateDownload(current);
        _changes.add(null);
      }
      if (doneLen <= 0) {
        current = current.copyWith(
          status: 'failed',
          error: 'File is empty, retry',
          bytesDone: doneLen,
          speedBps: 0,
        );
        await _db.updateDownload(current);
        _changes.add(null);
        return;
      }
      // A finished download is complete when every byte arrived. A difference
      // between the size shown on the sheet and the bytes on disk is not a
      // failure: the shown size may have been an estimate, while the file on
      // disk is the truth.
      current = current.copyWith(
        status: 'done',
        localPath: finalFile.path,
        bytesDone: doneLen,
        bytesTotal: doneLen,
        totalIsEstimate: false,
        speedBps: 0,
      );
      // Remember the exact size for this identity/quality, so the picker and
      // the next download show a real number with no probe. Only a complete
      // file is remembered: a partial or stopped download never becomes an
      // exact size. The row's queued total is left untouched until here.
      final audio = entry.key.endsWith(':dub') ? 'dub' : 'original';
      final parts = entry.key.split(':');
      final itemId = parts.length >= 2 ? parts[1] : entry.key;
      final episodeId = parts.length >= 3 ? parts.sublist(2).join(':') : '';
      final canRemember = doneLen > 0;
      if (canRemember) {
        SizeMemory.remember(
          entry.moduleId,
          itemId,
          episodeId,
          current.quality,
          audio,
          doneLen,
        );
        try {
          await _db.setSetting(SizeMemory.settingKey, SizeMemory.encode());
        } catch (e, s) {
          AppLog.caught('save the remembered size', e, s);
        }
      }
      await _db.updateDownload(current);
    } on _PauseSignal {
      current = current.copyWith(status: 'paused');
      await _db.updateDownload(current);
    } on _CancelSignal {
      current = current.copyWith(status: 'canceled', error: 'canceled');
      await _db.updateDownload(current);
    } on Object catch (error) {
      current = current.copyWith(
        status: 'failed',
        error: _short(error),
      );
      await _db.updateDownload(current);
    } finally {
      // Only drop the token we own: a resumed run may have replaced it, and
      // removing the new run's token here would make a later pause silently
      // fail to cancel.
      if (_tokens[id] == token) _tokens.remove(id);
      _paused.remove(id);
      _changes.add(null);
    }
  }

  /// Downloads the sidecars for [entry] into [jobDir] under temporary names
  /// (`jobHash.lang.ext`) that the finishing step renames next to the
  /// video. Never throws: a failed subtitle is recorded on the row as
  /// "Subtitle failed: reason" and the video keeps downloading.
  Future<int> _downloadSubtitles(
    DownloadEntry entry,
    Directory jobDir,
    CancelToken token, {
    String? videoStem,
  }) async {
    try {
      final setting = await _db.setting('downloadSubtitles');
      if (setting == 'false') return 0;
    } catch (e, s) {
      AppLog.caught('read the downloadSubtitles setting', e, s);
    }
    final tracks = parseSubtitlesJson(entry.subtitlesJson);
    if (tracks.isEmpty) return 0;
    final jobHash =
        sha256.convert(utf8.encode(entry.key)).toString().substring(0, 16);
    final failures = <String>[];
    var count = 0;
    final perLang = <String, int>{};
    for (final t in tracks) {
      if (count >= 12) break;
      final rawLang = (t['language'] ?? 'und').toString().trim();
      final lang = rawLang.isEmpty ? 'und' : rawLang.toLowerCase();
      final format = (t['format'] ?? 'srt').toString().toLowerCase();
      final ext = format == 'ass'
          ? 'ass'
          : format == 'ssa'
              ? 'ssa'
              : 'srt';
      final nth = (perLang[lang] ?? 0) + 1;
      perLang[lang] = nth;
      final name = videoStem != null
          ? DownloadService.subtitleFileName(videoStem, lang, nth, ext)
          : DownloadService.subtitleFileName(jobHash, lang, nth, ext);
      final outFile = File(p.join(jobDir.path, name));
      if (await outFile.exists()) {
        count++;
        continue;
      }
      try {
        await _writeSubtitleFile(t, outFile, entry.headers, token);
        count++;
      } on Object catch (error) {
        failures.add(shortSubtitleFailure(error));
      }
    }
    final message =
        failures.isEmpty ? '' : 'Subtitle failed: ${failures.first}';
    await _recordSubtitleResult(entry, message, failures);
    return count;
  }

  /// Fetches one subtitle track and writes it as SRT (VTT is converted) or
  /// keeps ASS/SSA bytes untouched.
  Future<void> _writeSubtitleFile(
    Map<String, dynamic> t,
    File outFile,
    Map<String, String> headers,
    CancelToken token,
  ) async {
    final url = (t['url'] ?? '').toString().trim();
    if (url.isEmpty) throw DownloadException('no subtitle URL');
    final format = (t['format'] ?? 'srt').toString().toLowerCase();
    final bytes = await _fetchBytes(url, headers, token);
    if (bytes.length > 2 * 1024 * 1024) {
      throw DownloadException('subtitle is larger than 2 MB');
    }
    final head =
        utf8.decode(bytes.take(64).toList(), allowMalformed: true).trimLeft();
    if (format == 'vtt' || head.startsWith('WEBVTT')) {
      var content = utf8.decode(bytes, allowMalformed: true);
      if (content.startsWith('\uFEFF')) content = content.substring(1);
      await outFile.writeAsString(webVttToSrt(content), encoding: utf8);
    } else {
      var body = bytes;
      if (body.length >= 3 &&
          body[0] == 0xEF &&
          body[1] == 0xBB &&
          body[2] == 0xBF) {
        body = body.sublist(3);
      }
      await outFile.writeAsBytes(body);
    }
  }

  /// Records subtitle success/failure without overwriting the progress fields
  /// of a row that has moved on since this download started.
  Future<void> _recordSubtitleResult(
    DownloadEntry entry,
    String message,
    List<String> failures,
  ) async {
    DownloadEntry latest = entry;
    try {
      for (final row in await _db.downloads()) {
        if (row.id == entry.id) {
          latest = row;
          break;
        }
      }
    } catch (e, s) {
      AppLog.caught(
          'read the download row before saving subtitle result', e, s);
    }
    final debug = <String>[
      if ((latest.debugLog ?? '').trim().isNotEmpty) latest.debugLog!.trim(),
      if (failures.isNotEmpty) 'Subtitle failed: ${failures.join('; ')}',
    ].join('\n');
    try {
      await _db.updateDownload(latest.copyWith(
        subtitleError: message,
        debugLog: debug,
      ));
      _changes.add(null);
    } catch (e, s) {
      AppLog.caught('save the subtitle result', e, s);
    }
  }

  /// Retries only the sidecar subtitles for a finished download, writing them
  /// next to the video. The video file is never touched.
  Future<int> retrySubtitles(DownloadEntry entry) async {
    final path = entry.localPath;
    if (path == null || path.isEmpty) {
      await _recordSubtitleResult(
        entry,
        'Subtitle failed: no video file',
        const <String>['no video file'],
      );
      return 0;
    }
    final file = File(path);
    final dir = file.parent;
    if (!await dir.exists()) {
      await _recordSubtitleResult(
        entry,
        'Subtitle failed: folder missing',
        const <String>['folder missing'],
      );
      return 0;
    }
    return _downloadSubtitles(
      entry,
      dir,
      CancelToken(),
      videoStem: p.basenameWithoutExtension(file.path),
    );
  }

  Future<String> _downloadTorrent(
    DownloadEntry entry,
    File target,
    CancelToken token,
    Future<void> Function(int done, int total, {bool isEstimate}) progress,
  ) async {
    final meta = _torrentMeta(entry);
    final infoHash = (meta['infoHash'] ?? '').toString().trim();
    if (infoHash.isEmpty) {
      throw DownloadException('This torrent has no info hash.');
    }
    final trackers = _torrentTrackers(meta);
    final fileIndex = _torrentFileIndex(meta);
    final session = TorrentSession(
      infoHashHex: infoHash,
      trackers: trackers,
      fileIndexHint: fileIndex,
      targetFile: target,
    );
    session.onProgress = (done) {
      unawaited(progress(done, session.selectedLength, isEstimate: false));
    };
    session.onStatus = (status) {
      // Surface peer-search progress through the same status channel used by
      // the rest of the download runner. Best effort.
      try {
        unawaited(progress(0, session.selectedLength, isEstimate: true));
      } on Object {
        // Ignore.
      }
    };
    try {
      await session.start();
    } on Object catch (e) {
      final msg = e.toString();
      final plain = msg.toLowerCase().contains('bad state')
          ? 'Could not find peers for this torrent. Try another source.'
          : (session.error ?? msg);
      throw DownloadException(plain);
    }
    token.whenCancel.then((_) => session.dispose());
    await session.waitUntilPlayable();
    // Update total size now that metadata is known.
    unawaited(progress(session.file.lengthSync(), session.selectedLength,
        isEstimate: false));
    await session.waitUntilComplete();
    if (token.isCancelled) {
      throw DownloadException('Download canceled.');
    }
    if (session.error != null) {
      throw DownloadException(session.error!);
    }
    return target.path;
  }

  static Map<String, dynamic> _torrentMeta(DownloadEntry entry) {
    try {
      final decoded = jsonDecode(entry.payload);
      if (decoded is Map) {
        if (decoded['torrent'] is Map) {
          return Map<String, dynamic>.from(decoded['torrent'] as Map);
        }
        if (decoded['infoHash'] != null) {
          return Map<String, dynamic>.from(decoded);
        }
      }
    } on Object {
      // Fall through to the URL-based fallback.
    }
    final hash = entry.url.startsWith('torrent:')
        ? entry.url.substring('torrent:'.length)
        : entry.url;
    return <String, dynamic>{'infoHash': hash};
  }

  static List<String> _torrentTrackers(Map<String, dynamic> meta) {
    final out = <String>[];
    final raw = meta['trackers'] ?? meta['sources'] ?? meta['announce'];
    if (raw is List) {
      for (final item in raw) {
        var t = item.toString().trim();
        if (t.toLowerCase().startsWith('tracker:')) {
          t = t.substring('tracker:'.length).trim();
        }
        if (t.toLowerCase().startsWith('dht:')) continue;
        if (t.isNotEmpty) out.add(t);
      }
    }
    if (out.isEmpty) {
      return List<String>.from(kDefaultTorrentTrackers);
    }
    return out;
  }

  static int? _torrentFileIndex(Map<String, dynamic> meta) {
    final raw = meta['fileIdx'] ?? meta['fileIndex'] ?? meta['file_idx'];
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '');
  }

  /// Progressive file with Range resume: now uses the multi-connection range
  /// downloader so each finished range is saved and a retry continues from
  /// the saved bytes.
  Future<int> _downloadFile(
    DownloadEntry entry,
    File target,
    CancelToken token,
    Future<void> Function(int done, int total, {bool isEstimate}) progress,
  ) async {
    final baseHeaders = _mergedHeaders(entry.headers, entry.url);
    var total = await downloadFileWithRanges(
      url: entry.url,
      target: target,
      headers: baseHeaders,
      token: token,
      connections: 4,
      onProgress: (done, t) => progress(done, t),
    );
    // Cross-module extra audio: mux it into the finished file so both tracks
    // are available offline. Only for plain file downloads (HLS audio is
    // already merged by the playlist path above).
    if (entry.kind != 'hls' &&
        entry.audioUri != null &&
        entry.audioUri!.trim().isNotEmpty) {
      try {
        final extra = entry.audioUri!.trim();
        final muxed = File('${target.path}.dual.mp4');
        final cmd =
            '-y -i "${target.path}" -i "$extra" -map 0:v:0 -map 0:a? -map 1:a:0 -c:v copy -c:a aac "${muxed.path}"';
        final session = await FFmpegKit.execute(cmd);
        final rc = await session.getReturnCode();
        if (rc != null && rc.isValueSuccess() && await muxed.exists()) {
          try {
            await target.delete();
          } on Object {
            // Best effort.
          }
          await muxed.rename(target.path);
        }
      } catch (e, s) {
        AppLog.caught('mux extra audio', e, s);
      }
    }
    return total;
  }

  /// HLS: pick the highest-bandwidth variant, then download its segments with
  /// small concurrency, skip already-downloaded ones, and finally merge into a
  /// single file. Encrypted playlists are refused.
  Future<String> _downloadHls(
    DownloadEntry entry,
    Directory jobDir,
    CancelToken token,
    Future<void> Function(int done, int total, {bool isEstimate}) progress, {
    bool allowRefresh = true,
  }) async {
    var row = entry;
    var refreshed = false;
    final headers = _mergedHeaders(entry.headers, entry.url);
    final fetchedMaster = await _fetchText(entry.url, headers, token);
    var playlistUrl = fetchedMaster.url;
    var text = fetchedMaster.text;

    // Some hosts answer with their player page; the playlist is named inside.
    if (!text.contains('#EXTM3U')) {
      final media = extractMediaUrlFromHtml(text);
      if (media != null) {
        final followUrl = _resolve(playlistUrl, media);
        if (followUrl != entry.url) {
          final followHeaders = Map<String, String>.from(headers);
          followHeaders.putIfAbsent('Referer', () => fetchedMaster.url);
          final followed = await _fetchText(followUrl, followHeaders, token);
          playlistUrl = followed.url;
          text = followed.text;
        }
      }
    }
    if (!text.contains('#EXTM3U')) {
      throw DownloadException(
        'That link opened a web page, not a video playlist. Try another '
        'source for this episode.',
      );
    }

    // DRM detection: refuse protected streams before any bytes are transferred.
    final lower = text.toLowerCase();
    if (lower.contains('sample-aes') ||
        lower.contains('widevine') ||
        lower.contains('playready') ||
        RegExp(r'ext-x-session-key', caseSensitive: false).hasMatch(text) &&
            !RegExp(r'keyformat="identity"', caseSensitive: false)
                .hasMatch(text)) {
      throw DownloadException(
        'This source is DRM protected and cannot be downloaded.',
      );
    }

    // Master playlist: pick the variant for the requested quality. When a
    // variant was already chosen and stored on the row, use it verbatim and do
    // not choose again.
    final entryId = entry.id;
    int? bandwidth;
    if (entryId != null) _lastPickedVariantById.remove(entryId);
    var resolvedAudioUri = entry.audioUri;
    final storedVariantUri = entry.variantUri;
    if (storedVariantUri != null && storedVariantUri.trim().isNotEmpty) {
      playlistUrl = _resolve(playlistUrl, storedVariantUri.trim());
      final fetchedVariant = await _fetchText(playlistUrl, headers, token);
      playlistUrl = fetchedVariant.url;
      text = fetchedVariant.text;
      final vb = entry.variantBandwidth;
      if (vb != null && vb > 0) bandwidth = vb;
      if (entryId != null) {
        _lastPickedVariantById[entryId] = null;
      }
    } else if (text.contains('#EXT-X-STREAM-INF')) {
      final variant = chooseVariant(text, entry.quality);
      if (entryId != null && variant != null) {
        _lastPickedVariantById[entryId] = variant;
      }
      bandwidth = variant?.bandwidth;
      final variantUri = variant?.uri;
      if (variantUri != null) {
        playlistUrl = _resolve(playlistUrl, variantUri);
        final fetchedVariant = await _fetchText(playlistUrl, headers, token);
        playlistUrl = fetchedVariant.url;
        text = fetchedVariant.text;
      }
      final audioGroupId = variant?.audioGroupId;
      if (audioGroupId != null && audioGroupId.isNotEmpty) {
        final ar = chooseAudioRendition(fetchedMaster.text, audioGroupId);
        if (ar != null && ar.uri.trim().isNotEmpty) {
          resolvedAudioUri = ar.uri;
          if (entry.audioUri == null || entry.audioUri!.trim().isEmpty) {
            row = row.copyWith(audioUri: ar.uri);
            await _db.updateDownload(row);
          }
        }
      }
    }

    // Parse the media playlist.
    final parsed = _parseHlsPlaylist(text, playlistUrl, entry.headers);
    if (parsed.segments.isEmpty) {
      throw DownloadException('The playlist listed no segments.');
    }
    final isFmp4 = parsed.initUri != null;

    // Resolve and fetch the external audio playlist, if any.
    _ParsedHls? audioParsed;
    String? audioPlaylistUrl;
    if (resolvedAudioUri != null && resolvedAudioUri.trim().isNotEmpty) {
      try {
        audioPlaylistUrl = _resolve(entry.url, resolvedAudioUri.trim());
        final fetchedAudio = await _fetchText(audioPlaylistUrl, headers, token);
        audioPlaylistUrl = fetchedAudio.url;
        audioParsed = _parseHlsPlaylist(
          fetchedAudio.text,
          audioPlaylistUrl,
          entry.headers,
        );
        if (audioParsed.segments.isEmpty) {
          audioParsed = null;
        }
      } catch (e, s) {
        AppLog.caught('fetch the audio playlist', e, s);
        throw DownloadException('Could not fetch the audio playlist: $e');
      }
    }

    // Size estimate from bandwidth x duration.
    final totalDuration =
        parsed.segments.fold<double>(0, (a, s) => a + s.duration);
    int estimatedTotal = 0;
    if (bandwidth != null && bandwidth > 0 && totalDuration > 0) {
      estimatedTotal = (bandwidth / 8 * totalDuration).round();
    }
    if (audioParsed != null) {
      final audioDuration =
          audioParsed.segments.fold<double>(0, (a, s) => a + s.duration);
      estimatedTotal += (128000 / 8 * audioDuration).round();
    }
    // Reject streams whose estimate is far too small for the runtime: a 23
    // minute episode cannot weigh 2 MB. Move to the next alternate instead of
    // queueing a broken stream.
    if (totalDuration > 15 * 60 &&
        estimatedTotal > 0 &&
        estimatedTotal < 40 * 1024 * 1024) {
      throw DownloadException(
        'stream too small for runtime: $estimatedTotal for '
        '${totalDuration.round()}s',
      );
    }

    final jobHash =
        sha256.convert(utf8.encode(entry.key)).toString().substring(0, 16);
    final partFile = File(p.join(jobDir.path, '$jobHash.part'));

    // Resume state. Prefer the stored piece indexes: an expired link that was
    // re-resolved resumes at the first piece that is not on disk yet.
    var startSegment = entry.resumeSegment.clamp(0, parsed.segments.length);
    if (kHlsRecoveryV2) {
      final fromPieces = hlsResumeIndex(
        entry.hlsDoneJson,
        startSegment,
        parsed.segments.length,
      );
      if (fromPieces > startSegment) startSegment = fromPieces;
    }
    var resumeOffset = entry.resumeOffset;
    if (resumeOffset <= 0) resumeOffset = entry.bytesDone;
    if (resumeOffset < 0) resumeOffset = 0;
    // Trust the file length on disk for HLS resume.
    if (startSegment > 0 && await partFile.exists()) {
      final onDisk = await partFile.length();
      if (onDisk < resumeOffset) resumeOffset = onDisk;
      if (onDisk == 0) {
        startSegment = 0;
        resumeOffset = 0;
      }
    } else if (startSegment > 0 && !await partFile.exists()) {
      // Partial missing: don't skip into a fresh file.
      startSegment = 0;
      resumeOffset = 0;
    }

    // Truncate the partial file to the last completed segment boundary.
    RandomAccessFile raf;
    if (startSegment > 0 && await partFile.exists()) {
      raf = await partFile.open(mode: FileMode.append);
      final len = await partFile.length();
      final target = resumeOffset.clamp(0, len);
      await raf.truncate(target);
      await raf.setPosition(target);
    } else {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (e, s) {
          AppLog.caught('delete a stale part file', e, s);
        }
      }
      raf = await partFile.open(mode: FileMode.write);
    }

    int doneBytes = startSegment > 0 ? resumeOffset : 0;
    if (doneBytes < 0) doneBytes = 0;
    if (estimatedTotal > 0 && estimatedTotal < doneBytes) {
      estimatedTotal = doneBytes;
    }

    // Piece indexes written to the partial file, for piece-level resume.
    final doneIndexes = <int>[for (var k = 0; k < startSegment; k++) k];
    // Last failure per piece, so the writer can report the exact stop.
    final failures = <int, _SegmentFailure>{};

    // Key cache.
    final keyCache = <String, Uint8List>{};
    Future<Uint8List?> fetchKey(String url, String? ivHex) async {
      if (keyCache.containsKey(url)) return keyCache[url];
      final bytes = await _fetchBytes(url, entry.headers, token);
      keyCache[url] = bytes;
      return bytes;
    }

    // Ordered write: download segments concurrently, write in order.
    final total = parsed.segments.length;
    final segmentBuffers = <int, Uint8List>{};
    final completers =
        List<Completer<void>>.generate(total, (_) => Completer<void>());
    // Mark every completer error as handled right away. If the writer stops on
    // an earlier piece, the other workers still finish their in-flight pieces;
    // without this listener their errors escape to the global error handler
    // and land in the crash log even though they are not app crashes.
    for (final completer in completers) {
      unawaited(completer.future.catchError((Object _) {}));
    }
    // Pre-complete already-done segments (resume): skip them.
    for (var i = 0; i < startSegment; i++) {
      completers[i].complete();
    }

    // Progress throttle is handled by caller's progress; we call per segment.
    var stopWorkers = false;
    Future<void> onPieceRetry(
      int piece,
      int retry,
      String wait,
      String reason,
    ) async {
      if (token.isCancelled || stopWorkers) return;
      row = row.copyWith(
        status: 'running',
        speedBps: 0,
        error: 'Retrying piece $piece (attempt $retry) · $reason · $wait',
      );
      await _db.updateDownload(row);
      _changes.add(null);
    }

    // Download worker.
    Future<void> downloadOne(int i) async {
      if (i < startSegment) return;
      final seg = parsed.segments[i];
      try {
        // Init segment for fMP4 is handled separately before first segment.
        // Byte-range pieces ask for their range in the same request, so the
        // retry/backoff rules apply to them too.
        Map<String, String>? extra;
        if (seg.byteRangeLength != null) {
          final offset = seg.byteRangeOffset ?? 0;
          final end = offset + seg.byteRangeLength! - 1;
          extra = {'Range': 'bytes=$offset-$end'};
        }
        var bytes = await _fetchBytes(
          seg.url,
          entry.headers,
          token,
          piece: i,
          extraHeaders: extra,
          maxAttempts: 3,
          isStopped: () => stopWorkers,
          onRetry: (retry, wait, reason) =>
              onPieceRetry(i, retry, wait, reason),
        );
        // AES-128 decryption.
        if (seg.keyMethod == 'AES-128' && seg.keyUrl != null) {
          final keyBytes = await fetchKey(seg.keyUrl!, seg.keyIvHex);
          if (keyBytes != null && keyBytes.length == 16) {
            Uint8List ivBytes;
            if (seg.keyIvHex != null && seg.keyIvHex!.isNotEmpty) {
              final hex = seg.keyIvHex!.replaceFirst('0x', '');
              ivBytes = _hexToBytes(hex);
              if (ivBytes.length != 16) {
                ivBytes = _ivFromSequence(seg.mediaSequence);
              }
            } else {
              ivBytes = _ivFromSequence(seg.mediaSequence);
            }
            final encrypter = enc.Encrypter(
              enc.AES(enc.Key(keyBytes),
                  mode: enc.AESMode.cbc, padding: 'PKCS7'),
            );
            final decrypted = encrypter.decryptBytes(
              enc.Encrypted(bytes),
              iv: enc.IV(ivBytes),
            );
            bytes = Uint8List.fromList(decrypted);
          }
        }
        // Validate content type of first downloaded segment.
        if (i == startSegment || (startSegment == 0 && i == 0)) {
          // already validated in _fetchBytes for non-range; for range we checked status.
        }
        segmentBuffers[i] = bytes;
        if (!completers[i].isCompleted) completers[i].complete();
      } on _SegmentFailure catch (failure) {
        // A pause or cancel is not a download failure: keep it out of the
        // failure log and the row error.
        if (!token.isCancelled) failures[i] = failure.forPiece(i);
        rethrow;
      } on Object catch (error) {
        if (!token.isCancelled &&
            !(error is DioException && CancelToken.isCancel(error))) {
          failures[i] = _SegmentFailure(
            piece: i,
            url: seg.url,
            status: 0,
            contentType: '',
            bytes: 0,
            message: _short(error),
          );
        }
        rethrow;
      }
    }

    // Write init segment first for fMP4 (only if starting from 0).
    if (isFmp4 && parsed.initUri != null && startSegment == 0) {
      final initBytes =
          await _fetchBytes(parsed.initUri!, entry.headers, token);
      await raf.writeFrom(initBytes);
      doneBytes += initBytes.length;
      row = row.copyWith(
          status: 'running', bytesDone: doneBytes, resumeOffset: doneBytes);
      await _db.updateDownload(row);
    }

    // Launch workers with concurrency 3.
    final queue = <int>[for (var i = startSegment; i < total; i++) i];
    final workers = <Future<void>>[];
    Future<void> worker() async {
      while (!stopWorkers && !token.isCancelled) {
        int? i;
        // pop
        if (queue.isEmpty) break;
        i = queue.removeAt(0);
        try {
          await downloadOne(i);
        } on Object catch (error) {
          // Never rethrow here. The writer loop reports the failure through
          // the completer; a worker future with no listener would send the
          // error to the global handler and into the crash log.
          stopWorkers = true;
          if (!completers[i].isCompleted) {
            completers[i].completeError(error);
          }
          break;
        }
      }
    }

    for (var w = 0; w < 3; w++) {
      workers.add(worker());
    }

    // Writer loop: write segments in order.
    final realSizes = <int>[];
    final segmentDurations = <double>[];
    // Writers report an error for the piece the writer loop is on; that is the
    // first piece missing from the partial file. Never jump past it.
    var writeIndex = startSegment;
    try {
      for (var i = startSegment; i < total; i++) {
        writeIndex = i;
        await completers[i].future;
        // If worker threw, future completes with error; catch below.
        final bytes = segmentBuffers[i];
        if (bytes == null) {
          throw DownloadException('Segment $i missing data.');
        }
        // Validate: HTML error page check.
        // (already in fetch; but check magic)
        if (bytes.length < 16) {
          throw DownloadException(
              'Segment $i is too small; possible error page.');
        }
        await raf.writeFrom(bytes);
        doneBytes += bytes.length;
        realSizes.add(bytes.length);
        final segDur =
            (i < parsed.segments.length) ? parsed.segments[i].duration : 0.0;
        if (segDur > 0) segmentDurations.add(segDur);
        final durationDone = segmentDurations.fold<double>(0, (a, b) => a + b);
        // Refine estimate: duration-weighted extrapolation, only after >=3 segments
        // and >=5% of total duration. Smooth with EMA.
        if (segmentDurations.length >= 3 &&
            totalDuration > 0 &&
            durationDone / totalDuration >= 0.05) {
          final bytesPerSec = durationDone > 0 ? doneBytes / durationDone : 0.0;
          final raw = (bytesPerSec * totalDuration).round();
          if (estimatedTotal > 0) {
            // EMA smoothing.
            estimatedTotal = (0.3 * raw + 0.7 * estimatedTotal).round();
          } else if (bandwidth == null || bandwidth <= 0) {
            estimatedTotal = raw;
          }
          if (estimatedTotal > 0 && estimatedTotal < doneBytes) {
            estimatedTotal = doneBytes;
          }
        }
        // The size the user approved before the download is the size the row
        // keeps. Only a row that never had a size may adopt one now, so the
        // number cannot creep up while the download runs.
        final hasApprovedSize = row.bytesTotal > 0;
        final keptTotal = hasApprovedSize ? row.bytesTotal : estimatedTotal;
        final keptEstimate = hasApprovedSize ? row.totalIsEstimate : true;
        doneIndexes.add(i);
        row = row.copyWith(
          status: 'running',
          bytesDone: doneBytes,
          bytesTotal: keptTotal,
          totalIsEstimate: keptEstimate,
          resumeSegment: i + 1,
          resumeOffset: doneBytes,
          hlsDoneJson: jsonEncode(doneIndexes),
        );
        if (entryId != null) {
          _hlsDoneJsonById[entryId] = row.hlsDoneJson!;
          _hlsResumeSegmentById[entryId] = i + 1;
        }
        await _db.updateDownload(row);
        _changes.add(null);
        await progress(
          doneBytes,
          keptTotal > 0 ? keptTotal : 0,
          isEstimate: keptEstimate,
        );
      }
    } catch (e) {
      stopWorkers = true;
      await raf.flush();
      await raf.close();
      // A paused or cancelled run is not a download failure.
      if (token.isCancelled) rethrow;
      // On failure, keep .part for resume. Record the exact piece and answer.
      final pieceIndex = writeIndex;
      final failure = e is _SegmentFailure ? e : failures[pieceIndex];
      if (failure != null) {
        row = row.copyWith(
          status: 'running',
          error: failure.short,
          debugLog:
              appendHlsFailureLog(row.debugLog, failure.logLine(row.headers)),
          bytesDone: doneBytes,
          resumeSegment: pieceIndex,
          resumeOffset: doneBytes,
        );
        if (entryId != null) {
          _hlsDoneJsonById[entryId] = row.hlsDoneJson ?? '';
          _hlsResumeSegmentById[entryId] = pieceIndex;
        }
        await _db.updateDownload(row);
        _changes.add(null);
        // A refused or expired piece: re-resolve the same episode once and
        // resume at this piece instead of re-downloading the whole stream.
        if (kHlsRecoveryV2 &&
            allowRefresh &&
            !refreshed &&
            _sourceResolver != null &&
            failure.looksExpired) {
          refreshed = true;
          final next = await _refreshEntry(row);
          if (next != null) throw _RetryWithRefreshedLink(next, failure);
        }
        throw failure;
      }
      rethrow;
    }

    await Future.wait(workers).catchError((_) => <void>[]);

    await raf.flush();
    await raf.close();

    // Download the external (demuxed) audio playlist, if any, into its own
    // part file. Video-only streams skip this entirely.
    File? audioFinal;
    if (audioParsed != null && audioPlaylistUrl != null) {
      final aPart = File(p.join(jobDir.path, '$jobHash.audio.part'));
      if (await aPart.exists()) {
        try {
          await aPart.delete();
        } catch (e, s) {
          AppLog.caught('delete a stale audio part file', e, s);
        }
      }
      RandomAccessFile aRaf = await aPart.open(mode: FileMode.write);
      try {
        // Init segment for fMP4 audio.
        if (audioParsed.initUri != null) {
          final initUrl = _resolve(audioPlaylistUrl, audioParsed.initUri!);
          final initBytes = await _fetchBytes(initUrl, entry.headers, token);
          await aRaf.writeFrom(initBytes);
          doneBytes += initBytes.length;
        }
        for (var i = 0; i < audioParsed.segments.length; i++) {
          if (token.isCancelled) throw _CancelSignal();
          final seg = audioParsed.segments[i];
          Map<String, String>? extra;
          if (seg.byteRangeLength != null) {
            final offset = seg.byteRangeOffset ?? 0;
            final end = offset + seg.byteRangeLength! - 1;
            extra = {'Range': 'bytes=$offset-$end'};
          }
          var bytes = await _fetchBytes(
            seg.url,
            entry.headers,
            token,
            extraHeaders: extra,
            maxAttempts: 3,
          );
          if (seg.keyMethod == 'AES-128' && seg.keyUrl != null) {
            // Reuse the same key cache is not shared; fetch directly.
            final keyBytes = await _fetchBytes(seg.keyUrl!, entry.headers, token);
            if (keyBytes.length == 16) {
              Uint8List ivBytes;
              if (seg.keyIvHex != null && seg.keyIvHex!.isNotEmpty) {
                final hex = seg.keyIvHex!.replaceFirst('0x', '');
                ivBytes = _hexToBytes(hex);
                if (ivBytes.length != 16) {
                  ivBytes = _ivFromSequence(seg.mediaSequence);
                }
              } else {
                ivBytes = _ivFromSequence(seg.mediaSequence);
              }
              final encrypter = enc.Encrypter(
                enc.AES(enc.Key(keyBytes), mode: enc.AESMode.cbc, padding: 'PKCS7'),
              );
              final decrypted = encrypter.decryptBytes(
                enc.Encrypted(bytes),
                iv: enc.IV(ivBytes),
              );
              bytes = Uint8List.fromList(decrypted);
            }
          }
          await aRaf.writeFrom(bytes);
          doneBytes += bytes.length;
          row = row.copyWith(
            status: 'running',
            bytesDone: doneBytes,
            resumeOffset: doneBytes,
          );
          await _db.updateDownload(row);
          _changes.add(null);
          await progress(
            doneBytes,
            row.bytesTotal > 0 ? row.bytesTotal : 0,
            isEstimate: row.totalIsEstimate,
          );
        }
        await aRaf.flush();
        await aRaf.close();
        final audioExt = audioParsed.initUri != null ? 'mp4' : 'ts';
        final audioFinalFile =
            File(p.join(jobDir.path, 'merged.audio.$audioExt'));
        if (await audioFinalFile.exists()) await audioFinalFile.delete();
        await aPart.rename(audioFinalFile.path);
        audioFinal = audioFinalFile;
      } catch (e) {
        try {
          await aRaf.close();
        } catch (_) {}
        final aPart2 = File(p.join(jobDir.path, '$jobHash.audio.part'));
        if (await aPart2.exists()) {
          try {
            await aPart2.delete();
          } catch (_) {}
        }
        rethrow;
      }
    }

    // Rename .part to final.
    final finalExt = isFmp4 ? 'mp4' : 'ts';
    final finalFile = File(p.join(jobDir.path, 'merged.$finalExt'));
    if (await finalFile.exists()) await finalFile.delete();
    await partFile.rename(finalFile.path);

    // Combine video (+ audio when demuxed) into one playable .mp4.
    String resultPath = finalFile.path;
    if (audioFinal != null) {
      final mp4Path = p.join(jobDir.path, 'merged.mp4');
      try {
        final session = await FFmpegKit.execute(
          '-y -i "${finalFile.path}" -i "${audioFinal.path}" '
          '-map 0:v:0 -map 1:a:0 -c copy -movflags +faststart "$mp4Path"',
        );
        final rc = await session.getReturnCode();
        if (rc != null && rc.isValueSuccess() && await File(mp4Path).exists()) {
          await finalFile.delete();
          await audioFinal.delete();
          resultPath = mp4Path;
        } else {
          throw DownloadException(
              'Could not merge audio and video (ffmpeg failed).');
        }
      } catch (e) {
        throw DownloadException('Could not merge audio and video: $e');
      }
    } else if (!isFmp4) {
      final mp4Path = p.join(jobDir.path, 'merged.mp4');
      try {
        final session = await FFmpegKit.execute(
          '-y -i "${finalFile.path}" -c copy -movflags +faststart "$mp4Path"',
        );
        final rc = await session.getReturnCode();
        if (rc != null && rc.isValueSuccess() && await File(mp4Path).exists()) {
          await finalFile.delete();
          resultPath = mp4Path;
        } else {
          // keep .ts
          resultPath = finalFile.path;
          final leftover = File(mp4Path);
          if (await leftover.exists()) await leftover.delete();
        }
      } catch (_) {
        resultPath = finalFile.path;
      }
    }

    // Cleanup temp files.
    for (final name in [
      'init.mp4',
      'index.m3u8',
      'merged.ts',
      'merged.mp4.part'
    ]) {
      final f = File(p.join(jobDir.path, name));
      if (await f.exists() && f.path != resultPath) await f.delete();
    }
    await for (final e in jobDir.list()) {
      if (e is File) {
        final n = p.basename(e.path);
        if (n.startsWith('segment_') ||
            n.endsWith('.par') ||
            n.endsWith('.key') ||
            n.endsWith('.part')) {
          if (e.path != resultPath && e.path != partFile.path) {
            try {
              await e.delete();
            } catch (e, s) {
              AppLog.caught('delete a leftover HLS piece', e, s);
            }
          }
        }
      }
    }

    final len = await File(resultPath).length();
    if (len < 1024) {
      throw DownloadException(
          'The downloaded file is too small ($len B); the stream may have expired.');
    }
    if (entryId != null) {
      _lastHlsEstimateById[entryId] =
          estimatedTotal > 0 ? estimatedTotal : doneBytes;
    }
    return resultPath;
  }

  // Helpers for HLS parsing.
  _ParsedHls _parseHlsPlaylist(
      String text, String baseUrl, Map<String, String> headers) {
    final lines = text.split('\n');
    int mediaSequence = 0;
    for (final raw in lines) {
      final t = raw.trim();
      if (t.startsWith('#EXT-X-MEDIA-SEQUENCE')) {
        final v = t.split(':').last.trim();
        mediaSequence = int.tryParse(v) ?? mediaSequence;
      }
    }
    String? initUri;
    String? keyMethod;
    String? keyUrl;
    String? keyIv;
    int? pendingByteRangeLen;
    int? pendingByteRangeOffset;
    int byteRangeCursor = 0;
    double currentDuration = 0;
    bool pendingDiscontinuity = false;
    final segments = <_HlsSegment>[];
    int seq = mediaSequence;
    for (final raw in lines) {
      final t = raw.trim();
      if (t.isEmpty) continue;
      if (t.startsWith('#EXT-X-MAP')) {
        final m = RegExp(r'URI="([^"]+)"').firstMatch(t);
        if (m != null) initUri = _resolve(baseUrl, m.group(1)!);
        continue;
      }
      if (t.startsWith('#EXT-X-KEY')) {
        final methodM = RegExp(r'METHOD=([^,]+)').firstMatch(t);
        final uriM = RegExp(r'URI="([^"]+)"').firstMatch(t);
        final ivM = RegExp(r'IV=(0x[0-9a-fA-F]+)').firstMatch(t);
        keyMethod = methodM?.group(1)?.trim();
        keyUrl = uriM != null ? _resolve(baseUrl, uriM.group(1)!) : null;
        keyIv = ivM?.group(1);
        if (keyMethod == 'NONE') {
          keyMethod = null;
          keyUrl = null;
          keyIv = null;
        }
        continue;
      }
      if (t.startsWith('#EXT-X-BYTERANGE')) {
        final val = t.substring('#EXT-X-BYTERANGE:'.length).trim();
        final parts = val.split('@');
        pendingByteRangeLen = int.tryParse(parts[0].trim());
        if (parts.length > 1) {
          pendingByteRangeOffset = int.tryParse(parts[1].trim());
        } else {
          pendingByteRangeOffset = byteRangeCursor;
        }
        continue;
      }
      if (t.startsWith('#EXT-X-DISCONTINUITY')) {
        pendingDiscontinuity = true;
        continue;
      }
      if (t.startsWith('#EXTINF')) {
        final m = RegExp(r'#EXTINF:([0-9.]+)').firstMatch(t);
        currentDuration = double.tryParse(m?.group(1) ?? '') ?? 0;
        continue;
      }
      if (t.startsWith('#')) continue;
      // segment URL
      final url = _resolve(baseUrl, t);
      int? brLen = pendingByteRangeLen;
      int? brOff = pendingByteRangeOffset;
      if (brLen != null) {
        byteRangeCursor = (brOff ?? 0) + brLen;
      } else {
        byteRangeCursor = 0;
      }
      segments.add(_HlsSegment(
        url: url,
        duration: currentDuration,
        index: segments.length,
        mediaSequence: seq,
        keyMethod: keyMethod,
        keyUrl: keyUrl,
        keyIvHex: keyIv,
        byteRangeLength: brLen,
        byteRangeOffset: brOff,
        discontinuity: pendingDiscontinuity,
      ));
      seq++;
      pendingByteRangeLen = null;
      pendingByteRangeOffset = null;
      pendingDiscontinuity = false;
      currentDuration = 0;
    }
    return _ParsedHls(initUri: initUri, segments: segments);
  }

  Uint8List _hexToBytes(String hex) {
    final h = hex.startsWith('0x') ? hex.substring(2) : hex;
    final out = Uint8List(h.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(h.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  Uint8List _ivFromSequence(int seq) {
    final out = Uint8List(16);
    // big-endian 64-bit at the end
    var v = seq;
    for (var i = 15; i >= 8; i--) {
      out[i] = v & 0xff;
      v >>= 8;
    }
    return out;
  }

  static const List<int> _retryBackoffSeconds = [1, 2, 4, 8, 16];

  bool _isRetryableStatus(int status) =>
      status == 408 || status == 429 || (status >= 500 && status < 600);

  Duration _retryDelay(int retry) {
    final base = _retryBackoffSeconds[
        (retry - 1).clamp(0, _retryBackoffSeconds.length - 1)];
    return Duration(
      seconds: base,
      milliseconds: Random().nextInt(300),
    );
  }

  /// Waits [delay], but wakes at once when the download is paused or cancelled.
  Future<void> _sleepUnlessCancelled(Duration delay, CancelToken token) async {
    if (token.isCancelled) throw DownloadException('Download cancelled.');
    final done = Completer<void>();
    final timer = Timer(delay, () {
      if (!done.isCompleted) done.complete();
    });
    token.whenCancel.then((_) {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    });
    await done.future;
    if (token.isCancelled) throw DownloadException('Download cancelled.');
  }

  /// One request with per-piece retries. A stuck connection, a timeout or a
  /// busy server is retried with backoff before the piece is called failed.
  /// A 400 answer tries the other header profiles first, because some hosts
  /// reject a Referer or Origin they do not expect.
  Future<Uint8List> _fetchBytes(
    String url,
    Map<String, String> headers,
    CancelToken token, {
    int? piece,
    Map<String, String>? extraHeaders,
    int maxAttempts = 4,
    bool Function()? isStopped,
    Future<void> Function(int retry, String wait, String reason)? onRetry,
  }) async {
    final variants = _headerVariants(headers, url, extraHeaders: extraHeaders);
    final attempts = maxAttempts < 1 ? 1 : maxAttempts;
    var variant = 0;
    var retry = 0;
    bool stopped() => isStopped?.call() ?? false;
    while (true) {
      final attempt = retry + 1;
      final h = variants[variant];
      try {
        final resp = await _dio.get<List<int>>(
          url,
          cancelToken: token,
          options: Options(
            responseType: ResponseType.bytes,
            headers: h,
            validateStatus: (s) => s != null,
          ),
        );
        final status = resp.statusCode ?? 0;
        final ct = resp.headers.value('content-type') ?? '';
        final data = resp.data;
        if (status >= 400) {
          final failure = _SegmentFailure(
            piece: piece,
            url: url,
            status: status,
            contentType: ct,
            bytes: data?.length ?? 0,
            message: status == 403
                ? 'Server refused'
                : status == 410
                    ? 'Link expired'
                    : 'HTTP $status',
          );
          if (status == 400 && variant + 1 < variants.length) {
            variant++;
            continue;
          }
          if (!_isRetryableStatus(status) || attempt >= attempts) {
            throw failure;
          }
          if (stopped()) throw failure;
          final delay = _retryDelay(attempt);
          await onRetry?.call(attempt, '${delay.inSeconds}s', failure.short);
          await _sleepUnlessCancelled(delay, token);
          retry++;
          continue;
        }
        if (data == null) {
          throw _SegmentFailure(
            piece: piece,
            url: url,
            status: status,
            contentType: ct,
            bytes: 0,
            message: 'Empty response body',
          );
        }
        if (looksLikeHtmlBytes(data) || _looksJsonBytes(data)) {
          throw _SegmentFailure(
            piece: piece,
            url: url,
            status: status,
            contentType: ct,
            bytes: data.length,
            message: 'HTML/JSON page instead of media',
          );
        }
        return Uint8List.fromList(data);
      } on DioException catch (error) {
        if (CancelToken.isCancel(error) || token.isCancelled) rethrow;
        final status = error.response?.statusCode ?? 0;
        final data = error.response?.data;
        final failure = _SegmentFailure(
          piece: piece,
          url: url,
          status: status,
          contentType: error.response?.headers.value('content-type') ?? '',
          bytes: data?.length ?? 0,
          message:
              status > 0 ? 'HTTP $status' : (error.message ?? 'Network error'),
        );
        final retryable = status == 0 || _isRetryableStatus(status);
        if (!retryable || attempt >= attempts || stopped()) throw failure;
        final delay = _retryDelay(attempt);
        await onRetry?.call(attempt, '${delay.inSeconds}s', failure.short);
        await _sleepUnlessCancelled(delay, token);
        retry++;
        continue;
      } on _SegmentFailure {
        rethrow;
      } on Object catch (error) {
        if (token.isCancelled) rethrow;
        final failure = _SegmentFailure(
          piece: piece,
          url: url,
          status: 0,
          contentType: '',
          bytes: 0,
          message: _short(error),
        );
        if (attempt >= attempts || stopped()) throw failure;
        final delay = _retryDelay(attempt);
        await onRetry?.call(attempt, '${delay.inSeconds}s', failure.short);
        await _sleepUnlessCancelled(delay, token);
        retry++;
        continue;
      }
    }
  }

  /// Catches an error/JSON envelope served where a video piece was expected.
  static bool _looksJsonBytes(List<int> data) {
    for (final byte in data.take(64)) {
      if (byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d) {
        continue;
      }
      return byte == 0x7b || byte == 0x5b; // '{' or '['
    }
    return false;
  }

  static bool _hasHeader(Map<String, String> headers, String name) =>
      headers.keys.any((k) => k.toLowerCase() == name.toLowerCase());

  Map<String, String> _mergedHeaders(
    Map<String, String> pluginHeaders,
    String url, {
    bool defaultReferer = true,
  }) {
    final result = Map<String, String>.from(pluginHeaders);
    final uri = Uri.tryParse(url);
    // Never default Referer to the URL being requested (it may be a segment's
    // own URL). Default only to the origin.
    if (defaultReferer &&
        uri != null &&
        uri.host.isNotEmpty &&
        !_hasHeader(result, 'referer')) {
      // Only Referer by default: an Origin header on a plain GET can make
      // strict hosts answer 400, and modules already supply their own headers.
      result['Referer'] = '${uri.scheme}://${uri.host}/';
    }
    if (!_hasHeader(result, 'user-agent')) {
      result['User-Agent'] =
          'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';
    }
    return result;
  }

  /// Header profiles to try in order. The first is the module's own headers
  /// plus safe defaults; later ones drop the default Referer and then every
  /// Referer/Origin, because some strict hosts answer 400 to those headers.
  List<Map<String, String>> _headerVariants(
    Map<String, String> pluginHeaders,
    String url, {
    Map<String, String>? extraHeaders,
  }) {
    final variants = <Map<String, String>>[];
    void add(Map<String, String> headers) {
      final candidate = Map<String, String>.from(headers);
      if (extraHeaders != null) {
        for (final entry in extraHeaders.entries) {
          candidate.removeWhere(
              (k, _) => k.toLowerCase() == entry.key.toLowerCase());
          candidate[entry.key] = entry.value;
        }
      }
      final same = variants.any((v) =>
          v.length == candidate.length &&
          v.entries.every((e) => candidate[e.key] == e.value));
      if (!same) variants.add(candidate);
    }

    add(_mergedHeaders(pluginHeaders, url));
    add(_mergedHeaders(pluginHeaders, url, defaultReferer: false));
    final bare = _mergedHeaders(pluginHeaders, url, defaultReferer: false)
      ..removeWhere((k, _) {
        final lower = k.toLowerCase();
        return lower == 'referer' || lower == 'origin';
      });
    add(bare);
    return variants;
  }

  /// Reads at most [maxBytes] of a response body as text so an HTML player
  /// page can be inspected without buffering a whole movie.
  Future<String> _readBodyText(
    ResponseBody body, {
    int maxBytes = 512 * 1024,
  }) async {
    final buffer = BytesBuilder(copy: false);
    var read = 0;
    await for (final chunk in body.stream) {
      buffer.add(chunk);
      read += chunk.length;
      if (read >= maxBytes) break;
    }
    return utf8.decode(buffer.takeBytes(), allowMalformed: true);
  }

  Future<({String text, String url})> _fetchText(
    String url,
    Map<String, String> headers,
    CancelToken token,
  ) async {
    final variants = _headerVariants(headers, url);
    const attempts = 4;
    var variant = 0;
    var retry = 0;
    while (true) {
      final attempt = retry + 1;
      try {
        final response = await _dio.get<String>(
          url,
          cancelToken: token,
          options: Options(
            responseType: ResponseType.plain,
            headers: variants[variant],
            validateStatus: (s) => s != null,
          ),
        );
        final status = response.statusCode ?? 0;
        if (status >= 400) {
          // A 400 is often a header the host rejects: try the other header
          // profiles before giving up on the link.
          if (status == 400 && variant + 1 < variants.length) {
            variant++;
            continue;
          }
          if (_isRetryableStatus(status) && attempt < attempts) {
            final delay = _retryDelay(attempt);
            await _sleepUnlessCancelled(delay, token);
            retry++;
            continue;
          }
          throw DownloadException(_playlistError(status));
        }
        final finalUrl = response.realUri.toString();
        return (text: response.data ?? '', url: finalUrl);
      } on DioException catch (error) {
        if (CancelToken.isCancel(error) || token.isCancelled) rethrow;
        final status = error.response?.statusCode ?? 0;
        if (status > 0) {
          if (status == 400 && variant + 1 < variants.length) {
            variant++;
            continue;
          }
          if (!_isRetryableStatus(status) || attempt >= attempts) {
            throw DownloadException(_playlistError(status));
          }
        } else if (attempt >= attempts) {
          throw DownloadException(
              'Network error: ${error.message ?? 'no connection'}');
        }
        final delay = _retryDelay(attempt);
        await _sleepUnlessCancelled(delay, token);
        retry++;
        continue;
      }
    }
  }

  String _playlistError(int status) {
    switch (status) {
      case 400:
        return 'Bad request (400): the server refused the link. '
            'Reopen the episode and try another source.';
      case 401:
        return 'Server refused the download (401).';
      case 403:
        return 'Server refused the download (403).';
      case 404:
        return 'Link expired (404).';
      case 408:
        return 'Request timed out (408).';
      case 410:
        return 'Link expired (410).';
      case 429:
        return 'Too many requests (429): slow down.';
    }
    if (status >= 500 && status < 600) return 'Server error ($status).';
    return 'Server answered $status. Try another source.';
  }

  String _resolve(String base, String reference) {
    if (reference.startsWith('http://') || reference.startsWith('https://')) {
      return reference;
    }
    return Uri.parse(base).resolve(reference).toString();
  }

  String _fileNameFor(DownloadEntry entry, [String? actualPath]) {
    // "<Show> - S01E05 - <Episode title>.mp4" (sanitized, no chars Android
    // dislikes). Keep spaces/hyphens; only replace path/OS-hostile chars.
    final sanitized = entry.title
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final stem = sanitized.isEmpty ? 'download' : sanitized;
    final qualitySuffix = (entry.quality.trim().isNotEmpty &&
            entry.quality.trim().toLowerCase() != 'auto')
        ? ' ${entry.quality.trim()}'
        : '';
    String extension = 'mp4';
    if (entry.kind != 'hls' && actualPath != null) {
      final dot = actualPath.lastIndexOf('.');
      if (dot >= 0) {
        final ext = actualPath.substring(dot + 1);
        if (ext.isNotEmpty && ext.length <= 5) extension = ext;
      }
    }
    if (extension.isEmpty) extension = 'mp4';
    return '$stem$qualitySuffix.$extension';
  }

  /// Readable sidecar subtitle file name: `<stem>.<lang>.<ext>`, with a
  /// readable qualifier (never a bare number) for the second and later file of
  /// one language. Used by both the initial download and [retrySubtitles].
  static String subtitleFileName(
    String stem,
    String language,
    int index, [
    String ext = 'srt',
  ]) {
    final lang =
        language.trim().isEmpty ? 'und' : language.trim().toLowerCase();
    final qualifier = index <= 1 ? '' : ' (source $index)';
    final extension = ext.trim().isEmpty ? 'srt' : ext.trim().toLowerCase();
    return '$stem.$lang$qualifier.$extension';
  }

  static String safeFolderName(String title) {
    // Use the part before " - " so episodes of one series share a folder.
    final base = title.split(' - ').first.trim();
    final cleaned = base
        .replaceAll(RegExp(r'[^A-Za-z0-9._ -]'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .trim();
    if (cleaned.isEmpty || cleaned == '_' || cleaned == '.') return '';
    return cleaned;
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  bool _isConnectivityError(Object error) {
    if (error is DioException) {
      final t = error.type;
      if (t == DioExceptionType.connectionError ||
          t == DioExceptionType.connectionTimeout ||
          t == DioExceptionType.receiveTimeout ||
          t == DioExceptionType.sendTimeout) {
        return true;
      }
    }
    if (error is SocketException || error is HandshakeException) return true;
    final text = error.toString().toLowerCase();
    return text.contains('socketexception') ||
        text.contains('connection reset') ||
        text.contains('software caused connection abort') ||
        text.contains('network is unreachable') ||
        text.contains('handshakeexception');
  }

  Future<void> _waitForNetwork(bool wifiOnly, CancelToken token) async {
    final deadline = DateTime.now().add(const Duration(days: 3));
    while (DateTime.now().isBefore(deadline)) {
      if (token.isCancelled) return;
      bool ok;
      if (wifiOnly) {
        ok = await _isWifi();
      } else {
        final r = await Connectivity().checkConnectivity();
        ok = r.isNotEmpty && !r.contains(ConnectivityResult.none);
      }
      if (ok) return;
      try {
        await Connectivity().onConnectivityChanged.first.timeout(
              const Duration(seconds: 30),
            );
      } on TimeoutException {
        // keep polling
      } on Object {
        await Future<void>.delayed(const Duration(seconds: 5));
      }
    }
  }

  /// One cached probe for a row, shared with the picker and other rows.
  Future<ProbeResult> _probeEntry(DownloadEntry entry) {
    if (entry.kind == 'torrent') {
      return Future<ProbeResult>.value(const ProbeResult(
        total: 0,
        isEstimate: true,
        source: 'torrent',
        debugLog: 'torrent source',
        status: 'ok',
      ));
    }
    final label = [entry.quality, entry.title]
        .where((s) => s.trim().isNotEmpty)
        .join(' ');
    final probeUrl =
        (entry.variantUri != null && entry.variantUri!.trim().isNotEmpty)
            ? entry.variantUri!
            : entry.url;
    final audio = entry.key.endsWith(':dub') ? 'dub' : 'original';
    final parts = entry.key.split(':');
    final itemId = parts.length >= 2 ? parts[1] : entry.key;
    final episodeId = parts.length >= 3 ? parts.sublist(2).join(':') : '';
    return SourceInfoService.instance.info(SourceProbeRequest(
      url: probeUrl,
      headers: entry.headers,
      isHls: entry.kind == 'hls',
      label: label,
      quality: entry.quality,
      pluginId: entry.moduleId,
      itemId: itemId,
      episodeId: episodeId,
      audio: audio,
    ));
  }

  /// Swaps the row onto the next stored alternate server. Only called before
  /// the first byte, so no partial progress is ever thrown away.
  Future<DownloadEntry?> _switchToAlternate(
    DownloadEntry current, {
    required String reason,
  }) async {
    if (current.bytesDone > 0) return null;
    final alts = parseAltSources(current.altSourcesJson);
    if (alts.isEmpty) return null;
    StreamSource? next;
    var nextIndex = 0;
    final currentHost = Uri.tryParse(current.url)?.host;
    for (var i = 0; i < alts.length; i++) {
      final altHost = Uri.tryParse(alts[i].url)?.host;
      if (alts[i].url != current.url && altHost != currentHost) {
        next = alts[i];
        nextIndex = i + 1;
        break;
      }
    }
    if (next == null) return null;
    final remaining = alts.where((s) => s.url != next!.url).toList();
    final host = Uri.tryParse(next.url)?.host ?? 'alternate server';
    final total = alts.length + 1;
    final updated = current.copyWith(
      url: next.url,
      headers: next.headers,
      kind: next.isHls ? 'hls' : 'file',
      quality: next.quality.trim().isNotEmpty ? next.quality : current.quality,
      bytesDone: 0,
      bytesTotal: 0,
      totalIsEstimate: true,
      altSourcesJson: jsonEncode(remaining.map((s) => s.toJson()).toList()),
      status: 'running',
      speedBps: 0,
      error: '',
      debugLog: '${current.debugLog ?? ''}\n'
          'Switched to $host ($reason) · alternate $nextIndex of $total · ${remaining.length} alternate(s) left',
    );
    await _db.updateDownload(updated);
    _changes.add(null);
    return updated;
  }

  bool _isExpiredError(Object error) {
    final text = error.toString().toLowerCase();
    // A page, a refusal or a "gone" answer usually means the signed link went
    // stale. The caller re-resolves once and resumes at the failed piece.
    return text.contains('bad request (400)') ||
        text.contains('(400)') ||
        text.contains('401') ||
        text.contains('403') ||
        text.contains('404') ||
        text.contains('410') ||
        text.contains('expired') ||
        text.contains('html page') ||
        text.contains('json instead');
  }

  Future<DownloadEntry?> _refreshEntry(DownloadEntry entry) async {
    if (_sourceResolver == null) return null;
    try {
      final source = await _sourceResolver(entry);
      if (source == null || source.url.isEmpty) {
        return null;
      }
      // The same URL can work again with a fresh header profile. When bytes
      // are already saved, still take the re-query answer once so a 401/403
      // refusal resumes from the saved byte offset instead of failing.
      final identical = source.url == entry.url &&
          source.headers.toString() == entry.headers.toString();
      if (identical && entry.bytesDone <= 0) {
        return null;
      }
      final label = [source.quality, source.serverName, entry.title]
          .where((s) => s != null && s.toString().trim().isNotEmpty)
          .join(' ');
      final probe = await probeSize(
        url: source.url,
        headers: source.headers,
        isHls: source.isHls,
        label: label,
      );
      return entry.copyWith(
        url: source.url,
        headers: probe.headers ?? source.headers,
        kind: source.isHls ? 'hls' : 'file',
        quality: source.quality.isNotEmpty ? source.quality : entry.quality,
        bytesTotal: probe.total > 0 ? probe.total : entry.bytesTotal,
        totalIsEstimate: probe.isEstimate,
        debugLog: '${entry.debugLog ?? ''}\n${probe.debugLog}',
        resumeToken: null,
      );
    } on Object {
      return null;
    }
  }

  String _short(Object error) {
    final text = error.toString();
    return text.length <= 180 ? text : '${text.substring(0, 180)}...';
  }

  int? _parseRetryAfterSeconds(String text) {
    final m = RegExp(r'retry-after:\s*(.+)', caseSensitive: false).firstMatch(text);
    if (m == null) return null;
    final value = m.group(1)!.trim();
    final secs = int.tryParse(value);
    if (secs != null) return secs;
    // HTTP date.
    try {
      final date = HttpDate.parse(value);
      final diff = date.difference(DateTime.now()).inSeconds;
      return diff > 0 ? diff : 0;
    } catch (_) {
      return null;
    }
  }

  String _shortReason(Object error) => shortDownloadReason(error);

  /// Best-effort migration of legacy (segmented) downloads into a single file.
  /// Only completed rows whose saved path is an .m3u8 index are touched; the
  /// original folder is kept if anything fails.
  Future<int> mergeOldDownloads() async {
    var merged = 0;
    final entries = await _db.downloads();
    for (final entry in entries) {
      final id = entry.id;
      if (id == null || entry.status != 'done') continue;
      final path = entry.localPath;
      if (path == null || path.isEmpty) continue;
      if (!path.toLowerCase().endsWith('.m3u8')) continue;
      final indexFile = File(path);
      if (!await indexFile.exists()) continue;
      final dir = indexFile.parent;
      try {
        final text = await indexFile.readAsString();
        final lines = text.split('\n');
        final segNames = <String>[];
        for (final raw in lines) {
          final t = raw.trim();
          if (t.isEmpty || t.startsWith('#')) continue;
          segNames.add(t);
        }
        if (segNames.isEmpty) {
          // Mark tiny/broken playlists.
          await _db.updateDownload(
              entry.copyWith(status: 'failed', error: 'broken - re-download'));
          continue;
        }
        final jobDir = dir;
        final outPath = p.join(jobDir.path, 'merged.ts');
        final out = File(outPath);
        final sink = out.openWrite();
        for (final name in segNames) {
          final segFile = File(p.join(jobDir.path, name));
          if (!await segFile.exists()) throw StateError('missing segment');
          sink.add(await segFile.readAsBytes());
        }
        await sink.flush();
        await sink.close();
        // Remux to mp4 best-effort.
        String resultPath = outPath;
        final mp4Path = p.join(jobDir.path, 'merged.mp4');
        try {
          final session = await FFmpegKit.execute(
            '-y -i "$outPath" -c copy -movflags +faststart "$mp4Path"',
          );
          final rc = await session.getReturnCode();
          if (rc != null &&
              rc.isValueSuccess() &&
              await File(mp4Path).exists()) {
            await out.delete();
            resultPath = mp4Path;
          }
        } catch (e, s) {
          AppLog.caught('adopt the merged mp4', e, s);
        }
        await _db.updateDownload(entry.copyWith(
          status: 'done',
          localPath: resultPath,
          bytesDone: await File(resultPath).length(),
          bytesTotal: await File(resultPath).length(),
          totalIsEstimate: false,
        ));
        // Delete segment folder contents except final file.
        await for (final e in jobDir.list()) {
          if (e is File && e.path != resultPath && e.path != path) {
            final n = p.basename(e.path);
            if (n.startsWith('segment_') ||
                (n.endsWith('.ts') && e.path != resultPath)) {
              try {
                await e.delete();
              } catch (e, s) {
                AppLog.caught('delete a leftover HLS segment', e, s);
              }
            }
          }
        }
        try {
          await indexFile.delete();
        } catch (e, s) {
          AppLog.caught('delete the HLS index file', e, s);
        }
        merged++;
      } catch (_) {
        // Leave original untouched.
      }
    }
    return merged;
  }

  Future<void> migratePartFiles() async {
    final root = await downloadRoot();
    for (final entry in await _db.downloads()) {
      if (entry.status == 'done') continue;
      final folder = safeFolderName(entry.title);
      final dirPath = folder.isEmpty ? root.path : p.join(root.path, folder);
      final dir = Directory(dirPath);
      if (!await dir.exists()) continue;
      final stableName = '${stableJobHash(entry.key)}.part';
      final stableFile = File(p.join(dirPath, stableName));
      if (await stableFile.exists()) continue;
      final candidates = <File>[];
      await for (final e in dir.list()) {
        if (e is File && e.path.endsWith('.part')) {
          final name = p.basename(e.path);
          if (name != stableName) candidates.add(e);
        }
      }
      if (candidates.length == 1) {
        try {
          await candidates.first.rename(stableFile.path);
        } catch (e, s) {
          AppLog.caught('give the finished file a stable name', e, s);
        }
      }
    }
  }

  static String stableJobHash(String key) =>
      sha256.convert(utf8.encode(key)).toString().substring(0, 16);

  Future<void> dispose() async {
    for (final token in _tokens.values) {
      token.cancel('service disposed');
    }
    await _changes.close();
  }
}

class _HlsSegment {
  const _HlsSegment({
    required this.url,
    required this.duration,
    required this.index,
    required this.mediaSequence,
    this.keyMethod,
    this.keyUrl,
    this.keyIvHex,
    this.byteRangeLength,
    this.byteRangeOffset,
    this.discontinuity = false,
  });

  final String url;
  final double duration;
  final int index;
  final int mediaSequence;
  final String? keyMethod;
  final String? keyUrl;
  final String? keyIvHex;
  final int? byteRangeLength;
  final int? byteRangeOffset;
  final bool discontinuity;
}

class _ParsedHls {
  const _ParsedHls({this.initUri, required this.segments});

  final String? initUri;
  final List<_HlsSegment> segments;
}

/// Parses the total file size from a Content-Range header such as
/// `bytes 500-999/1000`. Returns null when missing or `*`.
int? rangeTotalFromContentRange(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (!trimmed.contains('/')) return null;
  final tail = trimmed.split('/').last.trim();
  if (tail == '*' || tail.isEmpty) return null;
  return int.tryParse(tail);
}

/// Resume point (in bytes) to keep after a Range response, so an interrupted
/// download continues instead of restarting. A 206 keeps the partial file; a
/// 200 means the server ignored Range and the caller must restart from zero.
int resumeBytePositionFromRangeResponse({
  required int statusCode,
  String? contentRange,
  required int existingBytes,
}) {
  final total = rangeTotalFromContentRange(contentRange);
  if (statusCode == 200) return 0;
  if (statusCode == 416) {
    if (total != null && total > 0 && existingBytes >= total) return total;
    return existingBytes;
  }
  if (statusCode == 206) {
    if (total != null && total > 0 && existingBytes >= total) return total;
    return existingBytes;
  }
  return existingBytes;
}

/// Next byte index to request after a successful 206 response, derived from
/// the Content-Range end value (`bytes start-end/total`).
int? nextByteAfterContentRange(String? contentRange) {
  if (contentRange == null) return null;
  final trimmed = contentRange.trim();
  if (!trimmed.toLowerCase().startsWith('bytes ')) return null;
  final body = trimmed.substring(6);
  if (!body.contains('/')) return null;
  final rangePart = body.split('/').first.trim();
  if (!rangePart.contains('-')) return null;
  final end = int.tryParse(rangePart.split('-').last.trim());
  if (end == null || end < 0) return null;
  return end + 1;
}

/// Moves a fully downloaded temp file into its final location. Tries a rename
/// first and falls back to copy + delete so the move works across file systems.
Future<File> moveTempFileToFinal(File temp, File finalFile) async {
  if (temp.path == finalFile.path) return finalFile;
  try {
    if (await finalFile.exists()) await finalFile.delete();
    await temp.rename(finalFile.path);
    return finalFile;
  } on Object {
    final bytes = await temp.readAsBytes();
    await finalFile.writeAsBytes(bytes, flush: true);
    try {
      await temp.delete();
    } on Object {
      // Best effort; the temp file may linger but the final file is complete.
    }
    return finalFile;
  }
}

/// Downloads [url] to [target] using several byte ranges when the server
/// supports them. Each finished range is saved to its own file, so a retry
/// continues from the saved bytes instead of starting the file again.
Future<int> downloadFileWithRanges({
  required String url,
  required File target,
  Map<String, String> headers = const <String, String>{},
  CancelToken? token,
  int connections = 4,
  void Function(int done, int total)? onProgress,
}) async {
  final dio = Dio();
  // Probe resume support with a one-byte range.
  final probe = await dio.get<Uint8List>(
    url,
    cancelToken: token,
    options: Options(
      responseType: ResponseType.bytes,
      headers: <String, String>{...headers, 'Range': 'bytes=0-0'},
      validateStatus: (s) => s != null && s < 500,
    ),
  );
  final acceptRanges = (probe.headers.value('accept-ranges') ?? '')
      .toLowerCase()
      .contains('bytes');
  final total = rangeTotalFromContentRange(probe.headers.value('content-range')) ??
      int.tryParse(probe.headers.value('content-length') ?? '') ??
      0;
  final validator = probe.headers.value('etag') ??
      probe.headers.value('last-modified');

  if (!acceptRanges || total <= 0) {
    // Fall back to one stream.
    final resp = await dio.get<ResponseBody>(
      url,
      cancelToken: token,
      options: Options(
        responseType: ResponseType.stream,
        headers: headers,
        validateStatus: (s) => s != null && s < 500,
      ),
    );
    final body = resp.data;
    if (body == null) throw DownloadException('Empty response body.');
    final sink = target.openWrite(mode: FileMode.write);
    var done = 0;
    await for (final chunk in body.stream) {
      if (token?.isCancelled == true) throw DownloadException('Cancelled.');
      sink.add(chunk);
      done += chunk.length;
      onProgress?.call(done, total > 0 ? total : done);
    }
    await sink.flush();
    await sink.close();
    return total > 0 ? total : done;
  }

  final sidecar = File('${target.path}.ranges.json');
  Map<String, dynamic> state = <String, dynamic>{
    'total': total,
    'validator': validator,
    'chunkSize': 0,
    'done': <int>[],
  };
  if (await sidecar.exists()) {
    try {
      state = Map<String, dynamic>.from(
        jsonDecode(await sidecar.readAsString()) as Map,
      );
    } catch (_) {}
  }
  if (state['total'] != total || state['validator'] != validator) {
    // File changed on the server: restart cleanly.
    state = <String, dynamic>{
      'total': total,
      'validator': validator,
      'chunkSize': 0,
      'done': <int>[],
    };
    await sidecar.delete().catchError((_) => sidecar);
    for (var i = 0; i < 1000; i++) {
      final f = File('${target.path}.part.$i');
      if (await f.exists()) await f.delete();
    }
  }

  final chunkCount = connections.clamp(1, 8);
  final baseChunkSize = (total / chunkCount).ceil();
  final chunkSize = baseChunkSize < 64 * 1024 ? 64 * 1024 : baseChunkSize;
  final n = (total / chunkSize).ceil();
  state['chunkSize'] = chunkSize;
  final doneSet = <int>{};
  final rawDone = state['done'];
  if (rawDone is List) {
    for (final v in rawDone) {
      if (v is int) doneSet.add(v);
    }
  }

  var activeConnections = connections.clamp(1, 8);

  // Bytes on disk per piece, so progress moves while data arrives and a
  // pause keeps everything received so far.
  final received = List<int>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final f = File('${target.path}.part.$i');
    if (await f.exists()) received[i] = await f.length();
  }
  void report() {
    final done = received.fold<int>(0, (a, b) => a + b);
    // 100% is only reported once the pieces are assembled.
    if (done > 0 && done < total) onProgress?.call(done, total);
  }

  Future<void> saveState() => sidecar.writeAsString(jsonEncode(<String, dynamic>{
        'total': total,
        'validator': validator,
        'chunkSize': chunkSize,
        'done': doneSet.toList(),
      }));

  await saveState();

  Future<void> downloadChunk(int i) async {
    final start = i * chunkSize;
    final end = ((i + 1) * chunkSize - 1).clamp(0, total - 1);
    final expected = end - start + 1;
    final chunkFile = File('${target.path}.part.$i');

    var attempt = 0;
    while (true) {
      var existing = await chunkFile.exists() ? await chunkFile.length() : 0;
      if (existing >= expected) {
        received[i] = expected;
        doneSet.add(i);
        await saveState();
        report();
        return;
      }
      attempt++;
      try {
        final resp = await dio.get<ResponseBody>(
          url,
          cancelToken: token,
          options: Options(
            responseType: ResponseType.stream,
            headers: <String, String>{
              ...headers,
              'Range': 'bytes=${start + existing}-$end',
              if (validator != null && validator.isNotEmpty)
                'If-Range': validator,
            },
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        final status = resp.statusCode ?? 0;
        if (status == 429 || status == 503) {
          activeConnections = 1;
          final retryAfter = resp.headers.value('retry-after');
          throw DownloadException(
            'Throttled ($status)${retryAfter == null ? '' : ' retry-after: $retryAfter'}',
          );
        }
        // Only a partial answer may be appended; a full file or an error
        // page would corrupt the piece.
        if (status != 206) {
          throw DownloadException('Server returned $status.');
        }
        final body = resp.data;
        if (body == null) throw DownloadException('Empty response body.');
        final sink = chunkFile.openWrite(mode: FileMode.append);
        try {
          await for (final bytes in body.stream) {
            if (token?.isCancelled == true) {
              throw DownloadException('Cancelled.');
            }
            final room = expected - existing;
            final take = bytes.length > room ? bytes.sublist(0, room) : bytes;
            sink.add(take);
            existing += take.length;
            received[i] = existing;
            report();
          }
        } finally {
          await sink.close();
        }
        if (existing < expected) {
          throw DownloadException('Incomplete chunk.');
        }
        doneSet.add(i);
        await saveState();
        return;
      } catch (e) {
        if (token?.isCancelled == true) rethrow;
        if (attempt >= 6) rethrow;
        final backoff = [1, 2, 4, 8, 16][(attempt - 1).clamp(0, 4)];
        await Future<void>.delayed(Duration(seconds: backoff));
      }
    }
  }

  // Download chunks with the current connection count.
  var nextIndex = 0;
  Future<void> worker() async {
    while (true) {
      final i = nextIndex++;
      if (i >= n) return;
      if (doneSet.contains(i)) continue;
      await downloadChunk(i);
    }
  }

  final workers = <Future<void>>[];
  for (var c = 0; c < activeConnections; c++) {
    workers.add(worker());
  }
  await Future.wait(workers);

  // Assemble.
  final sink = target.openWrite(mode: FileMode.write);
  for (var i = 0; i < n; i++) {
    final f = File('${target.path}.part.$i');
    if (await f.exists()) {
      await sink.addStream(f.openRead());
    }
  }
  await sink.flush();
  await sink.close();
  // Cleanup.
  await sidecar.delete().catchError((_) => sidecar);
  for (var i = 0; i < n; i++) {
    final f = File('${target.path}.part.$i');
    if (await f.exists()) await f.delete();
  }
  onProgress?.call(total, total);
  return total;
}
