import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'bencode.dart';
import 'torrent_peer.dart';
import 'torrent_tracker.dart';
import 'torrent_dht.dart';

class TorrentFileEntry {
  const TorrentFileEntry({
    required this.path,
    required this.length,
    required this.offset,
  });

  final String path;
  final int length;
  final int offset;
}

class TorrentSession {
  TorrentSession({
    required this.infoHashHex,
    required List<String> trackers,
    this.fileIndexHint,
    this.targetFile,
    this.onProgress,
    this.onStatus,
  }) : trackers = normalizeTrackerList(
          trackers.length >= 8
              ? trackers
              : <String>[...trackers, ...kDefaultTorrentTrackers],
        );

  final String infoHashHex;
  final List<String> trackers;
  final int? fileIndexHint;
  File? targetFile;
  void Function(int done)? onProgress;
  void Function(String status)? onStatus;

  Uint8List get infoHashBytes {
    final hex = infoHashHex.trim().toLowerCase();
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  final Uint8List peerId = _makePeerId();

  Directory? _workDir;
  File? _metaFile;
  Uint8List? _metadataBytes;

  int pieceLength = 0;
  int totalLength = 0;
  List<Uint8List> pieceHashes = const <Uint8List>[];
  int numPieces = 0;

  TorrentFileEntry? selectedFile;
  int selectedOffset = 0;
  int selectedLength = 0;
  List<int> neededPieces = const <int>[];

  final Set<int> completed = <int>{};
  final Set<int> inProgress = <int>{};
  final List<TorrentPeer> peers = <TorrentPeer>[];

  HttpServer? _server;
  int _port = 0;
  bool _disposed = false;
  String? _error;

  bool get isComplete =>
      neededPieces.isNotEmpty && neededPieces.every(completed.contains);
  bool get disposed => _disposed;
  String? get error => _error;
  File get file => targetFile!;
  int get port => _port;
  String get playbackUrl => 'http://127.0.0.1:$_port/file';
  bool get hasFirstPiece =>
      neededPieces.isEmpty || completed.contains(neededPieces.first);

  Future<void> start() async {
    if (_disposed) return;
    try {
      final base = await getTemporaryDirectory();
      _workDir = targetFile?.parent ??
          Directory(p.join(base.path, 'torrents', infoHashHex));
      if (!await _workDir!.exists()) {
        await _workDir!.create(recursive: true);
      }
      targetFile ??= File(p.join(_workDir!.path, 'content.bin'));
      _metaFile = File(p.join(_workDir!.path, 'info.bencode'));
      if (await _metaFile!.exists()) {
        _metadataBytes = await _metaFile!.readAsBytes();
      } else {
        await _fetchMetadata();
        if (_metadataBytes != null) {
          await _metaFile!.writeAsBytes(_metadataBytes!);
        }
      }
      _parseInfo();
      await _loadCompletedPieces();
      // Make sure the output file exists.
      if (!await targetFile!.exists()) {
        await targetFile!.create(recursive: true);
      }
      await _startServer();
      unawaited(_runDownload());
    } on Object catch (e) {
      _error = e.toString();
      rethrow;
    }
  }

  Future<void> _fetchMetadata() async {
    final addrs = await _announce();
    if (addrs.isEmpty) {
      throw StateError('No peers found for this torrent.');
    }
    Object? lastError;
    for (final addr in addrs.take(40)) {
      TorrentPeer? peer;
      try {
        peer = TorrentPeer(
          host: addr.host,
          port: addr.port,
          infoHash: infoHashBytes,
          localPeerId: peerId,
        );
        final completer = Completer<void>();
        final chunks = <int, Uint8List>{};
        int metadataSize = 0;
        int expectedPieces = 0;

        peer.onExtendedHandshake = (p) {
          if (p.metadataSize > 0 && metadataSize == 0) {
            metadataSize = p.metadataSize;
            expectedPieces = (metadataSize + 16383) ~/ 16384;
            for (var i = 0; i < expectedPieces; i++) {
              peer!.sendMetadataRequest(i);
            }
          }
        };
        peer.onMetadataPiece = (p, piece, data, total) {
          if (total > 0) metadataSize = total;
          chunks[piece] = data;
          if (metadataSize <= 0) return;
          final expected = (metadataSize + 16383) ~/ 16384;
          if (chunks.length < expected) return;
          var allPresent = true;
          for (var i = 0; i < expected; i++) {
            if (!chunks.containsKey(i)) {
              allPresent = false;
              break;
            }
          }
          if (!allPresent) return;
          final builder = BytesBuilder(copy: false);
          for (var i = 0; i < expected; i++) {
            builder.add(chunks[i]!);
          }
          var bytes = builder.takeBytes();
          if (bytes.length > metadataSize) {
            bytes = Uint8List.sublistView(bytes, 0, metadataSize);
          }
          _metadataBytes = bytes;
          if (!completer.isCompleted) completer.complete();
        };
        peer.onDisconnect = (_) {
          if (!completer.isCompleted) {
            completer.completeError(StateError('Peer disconnected'));
          }
        };

        await peer.connect(const Duration(seconds: 8));
        peer.sendExtendedHandshake();
        await completer.future.timeout(const Duration(seconds: 20));
        peers.add(peer);
        return;
      } on Object catch (e) {
        lastError = e;
        try {
          peer?.close();
        } on Object {
          // Already closed.
        }
      }
    }
    throw StateError(
      'Could not fetch torrent metadata: ${lastError ?? 'no responsive peer'}',
    );
  }

  void _parseInfo() {
    final decoded = bdecode(_metadataBytes!);
    if (decoded is! Map) {
      throw StateError('Torrent metadata is not a dictionary.');
    }
    final info = Map<String, Object?>.from(decoded);
    // BEP 9 returns the info dictionary itself.

    pieceLength = (info['piece length'] as num?)?.toInt() ?? 0;
    if (pieceLength <= 0) throw StateError('Torrent has no piece length.');

    final piecesRaw = info['pieces'];
    if (piecesRaw is! Uint8List) {
      throw StateError('Torrent has no piece hashes.');
    }
    numPieces = piecesRaw.length ~/ 20;
    pieceHashes = <Uint8List>[];
    for (var i = 0; i < numPieces; i++) {
      pieceHashes.add(Uint8List.fromList(piecesRaw.sublist(i * 20, (i + 1) * 20)));
    }

    final files = <TorrentFileEntry>[];
    var offset = 0;
    final rawFiles = info['files'];
    if (rawFiles is List) {
      for (final raw in rawFiles) {
        if (raw is! Map) continue;
        final m = Map<String, Object?>.from(raw);
        final length = (m['length'] as num?)?.toInt() ?? 0;
        final pathParts = m['path'];
        final parts = pathParts is List
            ? pathParts.map((e) => e.toString()).toList(growable: false)
            : <String>[pathParts?.toString() ?? 'file'];
        files.add(TorrentFileEntry(
          path: p.joinAll(parts),
          length: length,
          offset: offset,
        ));
        offset += length;
      }
      totalLength = offset;
    } else {
      final length = (info['length'] as num?)?.toInt() ?? 0;
      final name = info['name']?.toString() ?? 'file';
      files.add(TorrentFileEntry(path: name, length: length, offset: 0));
      totalLength = length;
    }
    if (files.isEmpty) throw StateError('Torrent has no files.');

    TorrentFileEntry selected;
    if (fileIndexHint != null) {
      var idx = fileIndexHint!;
      if (idx >= files.length && idx - 1 >= 0 && idx - 1 < files.length) {
        idx -= 1;
      }
      if (idx < 0 || idx >= files.length) idx = 0;
      selected = files[idx];
    } else {
      final videos = files.where((f) => _isVideo(f.path)).toList();
      if (videos.isNotEmpty) {
        selected = videos.reduce((a, b) => a.length >= b.length ? a : b);
      } else {
        selected = files.reduce((a, b) => a.length >= b.length ? a : b);
      }
    }
    selectedFile = selected;
    selectedOffset = selected.offset;
    selectedLength = selected.length;
    final firstPiece = selectedOffset ~/ pieceLength;
    final lastPiece = (selectedOffset + selectedLength - 1) ~/ pieceLength;
    neededPieces = <int>[
      for (var i = firstPiece; i <= lastPiece; i++) i,
    ];
  }

  Future<void> _loadCompletedPieces() async {
    if (_workDir == null) return;
    final sidecar = File(p.join(_workDir!.path, 'pieces.json'));
    if (!await sidecar.exists()) return;
    try {
      final decoded = jsonDecode(await sidecar.readAsString());
      if (decoded is List) {
        for (final item in decoded) {
          if (item is num) completed.add(item.toInt());
        }
      }
      await _restoreFileFromCompleted();
    } on Object {
      completed.clear();
    }
  }

  Future<void> _restoreFileFromCompleted() async {
    // Nothing extra: pieces are written directly to the file as they arrive.
  }

  Future<void> _saveCompletedPieces() async {
    if (_workDir == null) return;
    try {
      await File(p.join(_workDir!.path, 'pieces.json'))
          .writeAsString(jsonEncode(completed.toList()));
    } on Object {
      // Best effort.
    }
  }

  Future<void> _startServer() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _port = _server!.port;
    _server!.listen((request) async {
      await _handleHttpRequest(request);
    });
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    if (request.uri.path != '/file' && request.uri.path != '/') {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final total = selectedLength;
    if (total <= 0) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    var start = 0;
    var end = total - 1;
    var isRange = false;
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      isRange = true;
      final spec = rangeHeader.substring(6).trim();
      final parts = spec.split('-');
      if (parts.isNotEmpty && parts[0].trim().isNotEmpty) {
        start = int.tryParse(parts[0].trim()) ?? 0;
      }
      if (parts.length > 1 && parts[1].trim().isNotEmpty) {
        end = int.tryParse(parts[1].trim()) ?? (total - 1);
      }
      start = start.clamp(0, total - 1);
      end = end.clamp(start, total - 1);
    }

    await _waitBytes(end + 1);
    if (_disposed) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }

    final available = _maxAvailableByte();
    final actualEnd = min(end, max(start, available - 1));
    if (actualEnd < start) {
      // Not enough bytes yet; report what is available.
      request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */$total',
      );
      await request.response.close();
      return;
    }

    request.response.statusCode =
        isRange ? HttpStatus.partialContent : HttpStatus.ok;
    request.response.headers.set(HttpHeaders.contentTypeHeader, _mimeType());
    request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (isRange) {
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$actualEnd/$total',
      );
    }
    request.response.contentLength = actualEnd - start + 1;

    try {
      final raf = await targetFile!.open(mode: FileMode.read);
      await raf.setPosition(start);
      var sent = 0;
      final toSend = actualEnd - start + 1;
      while (sent < toSend && !_disposed) {
        final chunkSize = min(64 * 1024, toSend - sent);
        final data = await raf.read(chunkSize);
        if (data.isEmpty) break;
        request.response.add(data);
        sent += data.length;
      }
      await raf.close();
    } on Object {
      // Client went away; nothing to do.
    }
    try {
      await request.response.close();
    } on Object {
      // Already closed.
    }
  }

  Future<void> _waitBytes(int needed) async {
    var attempts = 0;
    while (!_disposed && _maxAvailableByte() < needed && attempts < 150) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      attempts++;
    }
  }

  int _maxAvailableByte() {
    if (neededPieces.isEmpty) return selectedLength;
    var contiguous = 0;
    for (final piece in neededPieces) {
      if (!completed.contains(piece)) break;
      contiguous++;
    }
    final bytes = contiguous * pieceLength;
    return min(bytes, selectedLength);
  }

  String _mimeType() {
    final ext = p.extension(selectedFile?.path ?? '').toLowerCase();
    switch (ext) {
      case '.mkv':
        return 'video/x-matroska';
      case '.mp4':
      case '.m4v':
        return 'video/mp4';
      case '.avi':
        return 'video/x-msvideo';
      case '.mov':
        return 'video/quicktime';
      case '.webm':
        return 'video/webm';
      case '.ts':
        return 'video/mp2t';
      default:
        return 'application/octet-stream';
    }
  }

  Future<void> _runDownload() async {
    try {
      final addrs = await _announce();
      if (addrs.isEmpty) {
        _error = 'No peers found';
        return;
      }
      final peersToAdd = <TorrentPeerAddr>[];
      final seen = <String>{};
      for (final addr in addrs) {
        if (seen.add(addr.key)) peersToAdd.add(addr);
        if (peersToAdd.length >= 12) break;
      }

      final connected = <TorrentPeer>[];
      for (final addr in peersToAdd) {
        if (_disposed) return;
        try {
          final peer = TorrentPeer(
            host: addr.host,
            port: addr.port,
            infoHash: infoHashBytes,
            localPeerId: peerId,
          );
          await peer.connect(const Duration(seconds: 8));
          connected.add(peer);
          peers.add(peer);
          if (connected.length >= 6) break;
        } on Object {
          // Try the next peer.
        }
      }
      if (connected.isEmpty) {
        _error = 'Could not connect to any peer';
        return;
      }
      await Future.wait(connected.map(_peerLoop));
    } on Object catch (e) {
      _error = e.toString();
    }
  }

  Future<List<TorrentPeerAddr>> _announce() async {
    final out = <TorrentPeerAddr>[];
    final seen = <String>{};
    final trackers = this.trackers;

    // First pass: normal timeout, with progress.
    var index = 0;
    for (final tracker in trackers) {
      if (_disposed) break;
      index++;
      onStatus?.call('Looking for peers... tracker $index/${trackers.length}');
      final peers = await announceTracker(
        trackerUrl: tracker,
        infoHash: infoHashBytes,
        peerId: peerId,
        left: totalLength > 0 ? totalLength : 0,
        timeout: const Duration(seconds: 5),
      );
      for (final addr in peers) {
        if (seen.add(addr.key)) out.add(addr);
      }
      onStatus?.call('Looking for peers... ${out.length} peer(s) found');
      if (out.length >= 20) break;
    }

    // Second pass: longer wait, if nothing found yet.
    if (out.isEmpty && !_disposed) {
      index = 0;
      onStatus?.call('Looking for peers... second pass');
      for (final tracker in trackers) {
        if (_disposed) break;
        index++;
        onStatus?.call('Looking for peers... tracker $index/${trackers.length}');
        final peers = await announceTracker(
          trackerUrl: tracker,
          infoHash: infoHashBytes,
          peerId: peerId,
          left: totalLength > 0 ? totalLength : 0,
          timeout: const Duration(seconds: 10),
        );
        for (final addr in peers) {
          if (seen.add(addr.key)) out.add(addr);
        }
        onStatus?.call('Looking for peers... ${out.length} peer(s) found');
        if (out.length >= 20) break;
      }
    }

    // DHT fallback when trackers return nothing.
    if (out.isEmpty && !_disposed) {
      onStatus?.call('Looking for peers... DHT');
      try {
        final dhtPeers = await dhtGetPeers(
          infoHashBytes,
          onStatus: onStatus,
        );
        for (final addr in dhtPeers) {
          if (seen.add(addr.key)) out.add(addr);
        }
      } on Object {
        // DHT is best-effort.
      }
    }

    if (out.isEmpty) {
      onStatus?.call('No peers found');
    } else {
      onStatus?.call('Found ${out.length} peer(s)');
    }
    return out;
  }

  Future<void> _peerLoop(TorrentPeer peer) async {
    try {
      // Wait for handshake (already done in connect).
      peer.sendInterested();
      for (var i = 0; i < 40 && peer.choked && !_disposed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      if (peer.choked) return;

      while (!_disposed && !isComplete) {
        final piece = _nextNeededPiece();
        if (piece == null) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          continue;
        }
        if (!peer.hasPiece(piece)) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          continue;
        }
        inProgress.add(piece);
        final length = _pieceLength(piece);
        final data = await _requestPiece(peer, piece, length);
        inProgress.remove(piece);
        if (data == null) continue;
        if (!_verifyPiece(piece, data)) continue;
        await _writePiece(piece, data);
        completed.add(piece);
        await _saveCompletedPieces();
        onProgress?.call(_completedBytes());
        if (isComplete) break;
      }
    } on Object {
      // Peer failed; other peers continue.
    }
  }

  int? _nextNeededPiece() {
    for (final piece in neededPieces) {
      if (completed.contains(piece)) continue;
      if (inProgress.contains(piece)) continue;
      return piece;
    }
    return null;
  }

  int _pieceLength(int piece) {
    final start = piece * pieceLength;
    final remaining = totalLength - start;
    if (remaining <= 0) return 0;
    return remaining < pieceLength ? remaining : pieceLength;
  }

  Future<Uint8List?> _requestPiece(
    TorrentPeer peer,
    int piece,
    int length,
  ) async {
    if (length <= 0) return null;
    final blocks = <int, Uint8List>{};
    var received = 0;
    final completer = Completer<Uint8List?>();
    peer.onPiece = (p, index, begin, data) {
      if (index != piece) return;
      if (blocks.containsKey(begin)) return;
      blocks[begin] = data;
      received += data.length;
      if (received >= length && !completer.isCompleted) {
        final out = Uint8List(length);
        for (final entry in blocks.entries) {
          out.setRange(entry.key, entry.key + entry.value.length, entry.value);
        }
        completer.complete(out);
      }
    };
    peer.onDisconnect = (_) {
      if (!completer.isCompleted) completer.complete(null);
    };

    const blockSize = 16384;
    for (var begin = 0; begin < length; begin += blockSize) {
      final size = min(blockSize, length - begin);
      peer.sendRequest(piece, begin, size);
    }

    try {
      return await completer.future.timeout(const Duration(seconds: 30));
    } on TimeoutException {
      return null;
    }
  }

  bool _verifyPiece(int piece, Uint8List data) {
    if (piece < 0 || piece >= pieceHashes.length) return false;
    final digest = sha1.convert(data).bytes;
    final expected = pieceHashes[piece];
    if (digest.length != expected.length) return false;
    for (var i = 0; i < digest.length; i++) {
      if (digest[i] != expected[i]) return false;
    }
    return true;
  }

  Future<void> _writePiece(int piece, Uint8List data) async {
    final pieceStartGlobal = piece * pieceLength;
    final writeStartGlobal = max(pieceStartGlobal, selectedOffset);
    final writeEndGlobal =
        min(pieceStartGlobal + data.length, selectedOffset + selectedLength);
    if (writeEndGlobal <= writeStartGlobal) return;
    final dataOffset = writeStartGlobal - pieceStartGlobal;
    final fileOffset = writeStartGlobal - selectedOffset;
    final length = writeEndGlobal - writeStartGlobal;
    final raf = await targetFile!.open(mode: FileMode.write);
    try {
      await raf.setPosition(fileOffset);
      await raf.writeFrom(data, dataOffset, length);
      await raf.flush();
    } finally {
      await raf.close();
    }
  }

  int _completedBytes() {
    var bytes = 0;
    for (final piece in completed) {
      final pieceStartGlobal = piece * pieceLength;
      final overlapStart = max(pieceStartGlobal, selectedOffset);
      final overlapEnd =
          min(pieceStartGlobal + _pieceLength(piece), selectedOffset + selectedLength);
      if (overlapEnd > overlapStart) {
        bytes += overlapEnd - overlapStart;
      }
    }
    if (bytes > selectedLength) bytes = selectedLength;
    return bytes;
  }

  Future<void> waitUntilPlayable({
    Duration timeout = const Duration(seconds: 60),
  }) async {
    if (neededPieces.isEmpty || completed.contains(neededPieces.first)) {
      return;
    }
    final completer = Completer<void>();
    final timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (completed.contains(neededPieces.first) || isComplete) {
        if (!completer.isCompleted) completer.complete();
      }
    });
    try {
      await completer.future.timeout(timeout);
    } on TimeoutException {
      // Continue anyway; the player may still buffer.
    } finally {
      timer.cancel();
    }
  }

  Future<void> waitUntilComplete({
    Duration timeout = const Duration(hours: 24),
  }) async {
    final completer = Completer<void>();
    final timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (isComplete) {
        if (!completer.isCompleted) completer.complete();
        t.cancel();
        return;
      }
      if (_error != null) {
        if (!completer.isCompleted) {
          completer.completeError(StateError(_error!));
        }
        t.cancel();
        return;
      }
      if (_disposed) {
        if (!completer.isCompleted) {
          completer.completeError(StateError('Torrent session disposed.'));
        }
        t.cancel();
        return;
      }
    });
    try {
      await completer.future.timeout(timeout);
    } on TimeoutException {
      throw StateError('Torrent download timed out.');
    } finally {
      timer.cancel();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    try {
      _server?.close(force: true);
    } on Object {
      // Already closed.
    }
    for (final peer in peers) {
      try {
        peer.close();
      } on Object {
        // Already gone.
      }
    }
  }

  static Uint8List _makePeerId() {
    final random = Random.secure();
    final out = Uint8List(20);
    final prefix = '-VS0001-'.codeUnits;
    for (var i = 0; i < prefix.length; i++) {
      out[i] = prefix[i];
    }
    for (var i = prefix.length; i < out.length; i++) {
      out[i] = random.nextInt(256);
    }
    return out;
  }

  static bool _isVideo(String path) {
    final ext = p.extension(path).toLowerCase();
    return const <String>{
      '.mkv',
      '.mp4',
      '.m4v',
      '.avi',
      '.mov',
      '.wmv',
      '.ts',
      '.webm',
      '.flv',
    }.contains(ext);
  }
}

class TorrentEngine {
  TorrentEngine._();
  static final TorrentEngine instance = TorrentEngine._();

  Future<TorrentSession> start({
    required String infoHashHex,
    required List<String> trackers,
    int? fileIndex,
    File? targetFile,
    void Function(int done)? onProgress,
  }) async {
    final session = TorrentSession(
      infoHashHex: infoHashHex,
      trackers: trackers,
      fileIndexHint: fileIndex,
      targetFile: targetFile,
      onProgress: onProgress,
    );
    await session.start();
    return session;
  }
}
