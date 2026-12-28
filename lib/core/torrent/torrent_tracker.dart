import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'bencode.dart';

/// A peer address returned by a tracker.
class TorrentPeerAddr {
  const TorrentPeerAddr(this.host, this.port);

  final String host;
  final int port;

  String get key => '$host:$port';

  @override
  String toString() => key;
}

/// Trackers that are used when an add-on sends no tracker list (Mico Leao
/// Dublado does this) or too few trackers to find peers. Public, free, and no
/// account is needed.
const List<String> kDefaultTorrentTrackers = <String>[
  'udp://tracker.opentrackr.org:1337/announce',
  'udp://open.demonii.com:1337/announce',
  'udp://open.stealth.si:80/announce',
  'udp://tracker.torrent.eu.org:451/announce',
  'udp://exodus.desync.com:6969/announce',
  'udp://tracker.openbittorrent.com:6969/announce',
  'udp://tracker.dler.org:6969/announce',
  'udp://explodie.org:6969/announce',
  'udp://tracker.tiny-vps.com:6969/announce',
  'udp://tracker.moeking.me:6969/announce',
  'http://tracker.opentrackr.org:1337/announce',
  'http://tracker.openbittorrent.com:80/announce',
];

bool isSupportedTracker(String value) {
  final lower = value.trim().toLowerCase();
  return lower.startsWith('udp://') ||
      lower.startsWith('http://') ||
      lower.startsWith('https://');
}

/// Removes duplicates and keeps only HTTP(S) and UDP trackers.
List<String> normalizeTrackerList(Iterable<String> raw) {
  final out = <String>[];
  final seen = <String>{};
  for (final item in raw) {
    final t = item.trim();
    if (!isSupportedTracker(t)) continue;
    if (seen.add(t)) out.add(t);
  }
  return out;
}

String _urlEncodeBytes(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    if ((b >= 0x30 && b <= 0x39) ||
        (b >= 0x41 && b <= 0x5a) ||
        (b >= 0x61 && b <= 0x7a) ||
        b == 0x2d ||
        b == 0x2e ||
        b == 0x5f ||
        b == 0x7e) {
      sb.writeCharCode(b);
    } else {
      sb.write('%');
      sb.write(b.toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
  }
  return sb.toString();
}

/// Announces [infoHash] to one tracker and returns the peers it reports.
/// Never throws: an unreachable tracker returns an empty list.
Future<List<TorrentPeerAddr>> announceTracker({
  required String trackerUrl,
  required Uint8List infoHash,
  required Uint8List peerId,
  int port = 6881,
  int left = 0,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final url = trackerUrl.trim();
  final lower = url.toLowerCase();
  try {
    if (lower.startsWith('udp://')) {
      return await _announceUdp(
        url: url,
        infoHash: infoHash,
        peerId: peerId,
        port: port,
        left: left,
        timeout: timeout,
      ).timeout(timeout);
    }
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return await _announceHttp(
        url: url,
        infoHash: infoHash,
        peerId: peerId,
        port: port,
        left: left,
      ).timeout(timeout);
    }
  } on Object {
    // Dead or blocked tracker: try the next one.
  }
  return const <TorrentPeerAddr>[];
}

List<TorrentPeerAddr> _parseCompactPeers(Object? peers, [Object? peers6]) {
  final out = <TorrentPeerAddr>[];
  if (peers is Uint8List) {
    for (var i = 0; i + 6 <= peers.length; i += 6) {
      final host =
          '${peers[i]}.${peers[i + 1]}.${peers[i + 2]}.${peers[i + 3]}';
      final port = (peers[i + 4] << 8) | peers[i + 5];
      if (port > 0 && host != '0.0.0.0') out.add(TorrentPeerAddr(host, port));
    }
  } else if (peers is List) {
    for (final item in peers) {
      if (item is! Map) continue;
      final map = Map<String, Object?>.from(item);
      final ip = bdecodeString(map['ip']) ?? '';
      final port = map['port'];
      if (ip.isNotEmpty && port is int && port > 0) {
        out.add(TorrentPeerAddr(ip, port));
      }
    }
  }
  if (peers6 is Uint8List) {
    for (var i = 0; i + 18 <= peers6.length; i += 18) {
      final parts = <String>[];
      for (var g = 0; g < 8; g++) {
        final word = (peers6[i + g * 2] << 8) | peers6[i + g * 2 + 1];
        parts.add(word.toRadixString(16));
      }
      final port = (peers6[i + 16] << 8) | peers6[i + 17];
      if (port > 0) {
        out.add(TorrentPeerAddr('[${parts.join(':')}]', port));
      }
    }
  }
  return out;
}

Future<List<TorrentPeerAddr>> _announceHttp({
  required String url,
  required Uint8List infoHash,
  required Uint8List peerId,
  required int port,
  required int left,
}) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..userAgent = 'Vesper/0.5.16';
  try {
    final sep = url.contains('?') ? '&' : '?';
    final full = '$url$sep'
        'info_hash=${_urlEncodeBytes(infoHash)}'
        '&peer_id=${_urlEncodeBytes(peerId)}'
        '&port=$port'
        '&uploaded=0'
        '&downloaded=0'
        '&left=$left'
        '&compact=1'
        '&event=started&numwant=80';
    final request = await client.getUrl(Uri.parse(full));
    final response = await request.close();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
      if (builder.length > 512 * 1024) break;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return const <TorrentPeerAddr>[];
    }
    final body = builder.takeBytes();
    if (body.isEmpty) return const <TorrentPeerAddr>[];
    final decoded = bdecode(body);
    if (decoded is! Map) return const <TorrentPeerAddr>[];
    final map = Map<String, Object?>.from(decoded);
    final failure = bdecodeString(map['failure reason']);
    if (failure != null && failure.isNotEmpty) {
      return const <TorrentPeerAddr>[];
    }
    return _parseCompactPeers(map['peers'], map['peers6']);
  } finally {
    client.close(force: true);
  }
}

Uint8List _u64(int value) {
  final b = Uint8List(8);
  final data = ByteData.view(b.buffer);
  data.setUint64(0, value, Endian.big);
  return b;
}

Uint8List _u32(int value) {
  final b = Uint8List(4);
  ByteData.view(b.buffer).setUint32(0, value, Endian.big);
  return b;
}

Future<List<TorrentPeerAddr>> _announceUdp({
  required String url,
  required Uint8List infoHash,
  required Uint8List peerId,
  required int port,
  required int left,
  required Duration timeout,
}) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return const <TorrentPeerAddr>[];
  final host = uri.host;
  final trackerPort = uri.hasPort ? uri.port : 80;
  final addresses = await InternetAddress.lookup(host);
  if (addresses.isEmpty) return const <TorrentPeerAddr>[];
  final address = addresses.firstWhere(
    (a) => a.type == InternetAddressType.IPv4,
    orElse: () => addresses.first,
  );
  final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  socket.broadcastEnabled = true;
  StreamSubscription<RawSocketEvent>? subscription;
  try {
    final random = Random();
    // One shared listener for the whole announce: a RawDatagramSocket is a
    // single-subscription stream, so creating a new listener per request
    // (as the old code did) throws "Stream has already been listened to."
    Completer<Uint8List?>? currentCompleter;
    int currentTx = 0;
    int currentAction = 0;
    Timer? currentTimer;
    subscription = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      while (true) {
        final datagram = socket.receive();
        if (datagram == null) break;
        final d = datagram.data;
        if (d.length < 8) continue;
        final view = ByteData.sublistView(d);
        final action = view.getUint32(0, Endian.big);
        final tx = view.getUint32(4, Endian.big);
        final c = currentCompleter;
        if (c != null &&
            !c.isCompleted &&
            tx == currentTx &&
            action == currentAction) {
          currentTimer?.cancel();
          if (!c.isCompleted) c.complete(d);
        }
      }
    });

    Future<Uint8List?> exchange(
      Uint8List request,
      int expectedAction,
      int txId,
    ) {
      currentTx = txId;
      currentAction = expectedAction;
      final completer = Completer<Uint8List?>();
      currentCompleter = completer;
      currentTimer = Timer(const Duration(seconds: 4), () {
        if (!completer.isCompleted) completer.complete(null);
      });
      socket.send(request, address, trackerPort);
      return completer.future;
    }

    // Connect request: protocol id, action 0, transaction id.
    final connectTx = random.nextInt(0x7fffffff);
    final connect = BytesBuilder(copy: false)
      ..add(<int>[0x00, 0x00, 0x04, 0x17, 0x27, 0x10, 0x19, 0x80])
      ..add(_u32(0))
      ..add(_u32(connectTx));
    final connectReply = await exchange(connect.takeBytes(), 0, connectTx).timeout(timeout);
    if (connectReply == null || connectReply.length < 16) {
      return const <TorrentPeerAddr>[];
    }
    // Read the connection id as two unsigned 32-bit halves so a high bit set
    // in the top half does not turn it into a negative Dart int.
    final connView = ByteData.sublistView(connectReply);
    final connHigh = connView.getUint32(8, Endian.big);
    final connLow = connView.getUint32(12, Endian.big);

    // Announce request.
    final announceTx = random.nextInt(0x7fffffff);
    final announce = BytesBuilder(copy: false)
      ..add(_u32(connHigh))
      ..add(_u32(connLow))
      ..add(_u32(1))
      ..add(_u32(announceTx))
      ..add(infoHash)
      ..add(peerId)
      ..add(_u64(0)) // downloaded
      ..add(_u64(left))
      ..add(_u64(0)) // uploaded
      ..add(_u32(2)) // started
      ..add(_u32(0)) // ip
      ..add(_u32(random.nextInt(0x7fffffff))) // key
      ..add(_u32(0xffffffff)) // num_want = -1
      ..add(<int>[(port >> 8) & 0xff, port & 0xff]);
    final reply = await exchange(announce.takeBytes(), 1, announceTx).timeout(timeout);
    if (reply == null || reply.length < 20) return const <TorrentPeerAddr>[];
    final peers = Uint8List.sublistView(reply, 20);
    return _parseCompactPeers(peers);
  } finally {
    try {
      subscription?.cancel();
    } on Object {
      // Already cancelled.
    }
    socket.close();
  }
}
