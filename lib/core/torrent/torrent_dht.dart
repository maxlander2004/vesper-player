import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'bencode.dart';
import 'torrent_tracker.dart';

/// Bootstrap nodes for the mainline DHT (BEP 5).
const List<String> kDhtBootstrapNodes = <String>[
  'router.bittorrent.com:6881',
  'dht.transmissionbt.com:6881',
  'router.utorrent.com:6881',
];

Future<List<TorrentPeerAddr>> dhtGetPeers(
  Uint8List infoHash, {
  void Function(String)? onStatus,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final out = <TorrentPeerAddr>[];
  final seenPeers = <String>{};
  final seenNodes = <String>{};
  final queue = <_DhtNode>[];

  for (final entry in kDhtBootstrapNodes) {
    final parts = entry.split(':');
    if (parts.length != 2) continue;
    final port = int.tryParse(parts[1]);
    if (port == null) continue;
    try {
      final addrs = await InternetAddress.lookup(parts[0]);
      if (addrs.isEmpty) continue;
      final addr = addrs.firstWhere(
        (a) => a.type == InternetAddressType.IPv4,
        orElse: () => addrs.first,
      );
      queue.add(_DhtNode(id: null, address: addr, port: port));
    } on Object {
      // Skip unreachable bootstrap host.
    }
  }

  final nodeId = Uint8List(20);
  final rng = Random.secure();
  for (var i = 0; i < nodeId.length; i++) {
    nodeId[i] = rng.nextInt(256);
  }

  RawDatagramSocket? socket;
  try {
    socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final deadline = DateTime.now().add(timeout);
    var queries = 0;
    const maxQueries = 40;

    while (queue.isNotEmpty && queries < maxQueries && DateTime.now().isBefore(deadline)) {
      final node = queue.removeAt(0);
      final key = '${node.address.address}:${node.port}';
      if (seenNodes.contains(key)) continue;
      seenNodes.add(key);
      queries++;
      onStatus?.call('Looking for peers... DHT ($queries)');

      try {
        final response = await _dhtQuery(
          socket: socket,
          node: node,
          nodeId: nodeId,
          infoHash: infoHash,
          timeout: const Duration(seconds: 3),
        );
        if (response == null) continue;

        // values: compact peers
        final values = response['values'];
        if (values is List) {
          for (final v in values) {
            Uint8List? bytes;
            if (v is Uint8List) bytes = v;
            if (bytes != null && bytes.length >= 6) {
              for (var i = 0; i + 6 <= bytes.length; i += 6) {
                final host =
                    '${bytes[i]}.${bytes[i + 1]}.${bytes[i + 2]}.${bytes[i + 3]}';
                final port = (bytes[i + 4] << 8) | bytes[i + 5];
                if (port > 0 && host != '0.0.0.0') {
                  final addr = TorrentPeerAddr(host, port);
                  if (seenPeers.add(addr.key)) out.add(addr);
                }
              }
            }
          }
        }
        // nodes: compact node info
        final nodesRaw = response['nodes'];
        Uint8List? nodesBytes;
        if (nodesRaw is Uint8List) nodesBytes = nodesRaw;
        if (nodesBytes != null) {
          for (var i = 0; i + 26 <= nodesBytes.length; i += 26) {
            final id = Uint8List.fromList(nodesBytes.sublist(i, i + 20));
            final ip =
                '${nodesBytes[i + 20]}.${nodesBytes[i + 21]}.${nodesBytes[i + 22]}.${nodesBytes[i + 23]}';
            final port = (nodesBytes[i + 24] << 8) | nodesBytes[i + 25];
            if (port <= 0) continue;
            try {
              final addr = InternetAddress(ip);
              queue.add(_DhtNode(id: id, address: addr, port: port));
            } on Object {
              // Skip bad address.
            }
          }
        }
      } on Object {
        // Node did not answer; try the next one.
      }
    }

    onStatus?.call(out.isEmpty
        ? 'No peers found via DHT'
        : 'Found ${out.length} peer(s) via DHT');
    return out;
  } finally {
    try {
      socket?.close();
    } on Object {
      // Already closed.
    }
  }
}

class _DhtNode {
  _DhtNode({required this.id, required this.address, required this.port});
  final Uint8List? id;
  final InternetAddress address;
  final int port;
}

Future<Map<String, Object?>?> _dhtQuery({
  required RawDatagramSocket socket,
  required _DhtNode node,
  required Uint8List nodeId,
  required Uint8List infoHash,
  required Duration timeout,
}) async {
  final tx = Uint8List(2);
  final rng = Random.secure();
  tx[0] = rng.nextInt(256);
  tx[1] = rng.nextInt(256);

  final message = <String, Object?>{
    't': tx,
    'y': 'q',
    'q': 'get_peers',
    'a': <String, Object?>{
      'id': nodeId,
      'info_hash': infoHash,
    },
  };
  final encoded = bencode(message);
  final completer = Completer<Uint8List?>();
  late StreamSubscription<RawSocketEvent> sub;
  Timer? timer;
  void finish() {
    timer?.cancel();
    if (!completer.isCompleted) completer.complete(null);
    try {
      sub.cancel();
    } on Object {
      // Already cancelled.
    }
  }

  timer = Timer(timeout, finish);
  sub = socket.listen((event) {
    if (event != RawSocketEvent.read) return;
    while (true) {
      final dg = socket.receive();
      if (dg == null) break;
      final d = Uint8List.fromList(dg.data);
      Object? decoded;
      try {
        decoded = bdecode(d);
      } on Object {
        continue;
      }
      if (decoded is! Map) continue;
      final m = Map<String, Object?>.from(decoded);
      final t = m['t'];
      Uint8List? tBytes;
      if (t is Uint8List) tBytes = t;
      if (tBytes == null || tBytes.length != tx.length) continue;
      var match = true;
      for (var i = 0; i < tx.length; i++) {
        if (tBytes[i] != tx[i]) {
          match = false;
          break;
        }
      }
      if (!match) continue;
      if (!completer.isCompleted) completer.complete(d);
      finish();
      return;
    }
  });
  socket.send(encoded, node.address, node.port);
  final data = await completer.future;
  if (data == null) return null;
  final decoded = bdecode(data);
  if (decoded is! Map) return null;
  final map = Map<String, Object?>.from(decoded);
  final y = map['y'];
  final yStr = y is Uint8List ? String.fromCharCodes(y) : y?.toString();
  if (yStr != 'r') return null;
  final r = map['r'];
  if (r is! Map) return null;
  return Map<String, Object?>.from(r);
}