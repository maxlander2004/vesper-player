import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'bencode.dart';

/// One BitTorrent peer wire connection (BEP 3) with the extension protocol
/// (BEP 10) and `ut_metadata` (BEP 9) needed to read a magnet's info dict.
class TorrentPeer {
  TorrentPeer({
    required this.host,
    required this.port,
    required this.infoHash,
    required this.localPeerId,
  });

  final String host;
  final int port;
  final Uint8List infoHash;
  final Uint8List localPeerId;

  Socket? _socket;
  bool connected = false;
  bool handshakeDone = false;
  bool choked = true;
  bool interested = false;
  bool supportsExtended = false;
  int utMetadataId = 0;
  int metadataSize = 0;

  /// Pieces the peer claims to have. Null means it sent no bitfield.
  Set<int>? pieces;

  void Function(TorrentPeer peer)? onExtendedHandshake;
  void Function(TorrentPeer peer, int piece, Uint8List data, int totalSize)?
      onMetadataPiece;
  void Function(TorrentPeer peer, int index, int begin, Uint8List data)?
      onPiece;
  void Function(TorrentPeer peer)? onUnchoke;
  void Function(TorrentPeer peer)? onDisconnect;

  final BytesBuilder _buffer = BytesBuilder(copy: false);
  bool _disposed = false;

  bool hasPiece(int index) {
    final list = pieces;
    if (list == null) return true;
    return list.contains(index);
  }

  Future<void> connect(Duration timeout) async {
    final socket = await Socket.connect(host, port, timeout: timeout);
    _socket = socket;
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Optional tuning.
    }
    socket.listen(
      _onData,
      onError: (_) => _drop(),
      onDone: _drop,
      cancelOnError: false,
    );
    final handshake = BytesBuilder(copy: false);
    handshake.addByte(19);
    handshake.add('BitTorrent protocol'.codeUnits);
    final reserved = Uint8List(8);
    reserved[5] = 0x10; // BEP 10 extension protocol
    handshake.add(reserved);
    handshake.add(infoHash);
    handshake.add(localPeerId);
    socket.add(handshake.takeBytes());
  }

  void _onData(Uint8List chunk) {
    if (_disposed) return;
    _buffer.add(chunk);
    var data = _buffer.takeBytes();
    var offset = 0;
    if (!handshakeDone) {
      if (data.length < 68) {
        _buffer.add(data);
        return;
      }
      final pstrlen = data[0];
      if (pstrlen != 19) {
        _drop();
        return;
      }
      final protocol = String.fromCharCodes(data.sublist(1, 20));
      if (protocol != 'BitTorrent protocol') {
        _drop();
        return;
      }
      var same = true;
      for (var i = 0; i < 20; i++) {
        if (data[28 + i] != infoHash[i]) {
          same = false;
          break;
        }
      }
      if (!same) {
        _drop();
        return;
      }
      supportsExtended = (data[20 + 5] & 0x10) != 0;
      handshakeDone = true;
      connected = true;
      offset = 68;
      sendExtendedHandshake();
    }
    while (offset + 4 <= data.length) {
      final len = ByteData.sublistView(data, offset, offset + 4)
          .getUint32(0, Endian.big);
      if (len > 4 * 1024 * 1024) {
        _drop();
        return;
      }
      if (offset + 4 + len > data.length) break;
      if (len > 0) {
        final type = data[offset + 4];
        final payload = Uint8List.sublistView(
          data,
          offset + 5,
          offset + 4 + len,
        );
        _handleMessage(type, payload);
      }
      offset += 4 + len;
    }
    if (offset < data.length) {
      _buffer.add(Uint8List.sublistView(data, offset));
    }
  }

  void _handleMessage(int type, Uint8List payload) {
    switch (type) {
      case 0:
        choked = true;
        break;
      case 1:
        choked = false;
        onUnchoke?.call(this);
        break;
      case 4:
        if (payload.length >= 4) {
          final index =
              ByteData.sublistView(payload).getUint32(0, Endian.big);
          pieces ??= <int>{};
          pieces!.add(index);
        }
        break;
      case 5:
        final set = <int>{};
        for (var i = 0; i < payload.length; i++) {
          final byte = payload[i];
          for (var bit = 0; bit < 8; bit++) {
            if ((byte & (0x80 >> bit)) != 0) {
              set.add(i * 8 + bit);
            }
          }
        }
        pieces = set;
        break;
      case 7:
        if (payload.length >= 8) {
          final view = ByteData.sublistView(payload);
          final index = view.getUint32(0, Endian.big);
          final begin = view.getUint32(4, Endian.big);
          final block = Uint8List.sublistView(payload, 8);
          onPiece?.call(this, index, begin, block);
        }
        break;
      case 20:
        if (payload.isEmpty) break;
        final extId = payload[0];
        final body = payload.sublist(1);
        if (extId == 0) {
          final map = bdecodeMap(body);
          if (map != null) {
            final m = map['m'];
            if (m is Map) {
              final id = Map<String, Object?>.from(m)['ut_metadata'];
              if (id is int) utMetadataId = id;
            }
            final size = map['metadata_size'];
            if (size is int && size > 0) metadataSize = size;
            onExtendedHandshake?.call(this);
          }
        } else if (extId == 1) {
          // Extension id 1 is the ut_metadata id we advertise.
          try {
            final decoded = bdecodePrefix(body);
            final header = decoded.value;
            if (header is! Map) break;
            final map = Map<String, Object?>.from(header);
            final msgType = map['msg_type'];
            final piece = map['piece'];
            if (msgType == 1 && piece is int) {
              final total = map['total_size'];
              final data = Uint8List.sublistView(body, decoded.consumed);
              onMetadataPiece?.call(
                this,
                piece,
                data,
                total is int ? total : data.length,
              );
            }
          } on Object {
            // Malformed extension message; ignore it.
          }
        }
        break;
      default:
        break;
    }
  }

  void _sendMessage(int type, List<int> payload) {
    final socket = _socket;
    if (socket == null || _disposed) return;
    final length = 1 + payload.length;
    final out = BytesBuilder(copy: false);
    final header = Uint8List(4);
    ByteData.view(header.buffer).setUint32(0, length, Endian.big);
    out.add(header);
    out.addByte(type);
    out.add(payload);
    try {
      socket.add(out.takeBytes());
    } on Object {
      _drop();
    }
  }

  void _sendExtended(int extId, List<int> payload) {
    final out = BytesBuilder(copy: false);
    out.addByte(extId);
    out.add(payload);
    _sendMessage(20, out.takeBytes());
  }

  void sendExtendedHandshake() {
    if (!supportsExtended) return;
    final payload = bencode(<String, Object?>{
      'm': <String, Object?>{'ut_metadata': 1},
      'reqq': 250,
      'v': 'Vesper 0.5.16',
    });
    _sendExtended(0, payload);
  }

  void sendInterested() {
    if (interested || !handshakeDone) return;
    interested = true;
    _sendMessage(2, const <int>[]);
  }

  void sendMetadataRequest(int piece) {
    if (utMetadataId <= 0) return;
    _sendExtended(
      utMetadataId,
      bencode(<String, Object?>{'msg_type': 0, 'piece': piece}),
    );
  }

  void sendRequest(int index, int begin, int length) {
    final payload = Uint8List(12);
    final view = ByteData.view(payload.buffer);
    view.setUint32(0, index, Endian.big);
    view.setUint32(4, begin, Endian.big);
    view.setUint32(8, length, Endian.big);
    _sendMessage(6, payload);
  }

  void sendKeepAlive() {
    final out = Uint8List(4);
    try {
      _socket?.add(out);
    } on Object {
      _drop();
    }
  }

  void _drop() {
    if (_disposed) return;
    _disposed = true;
    connected = false;
    try {
      _socket?.destroy();
    } on Object {
      // Already gone.
    }
    _socket = null;
    onDisconnect?.call(this);
  }

  void close() {
    if (!_disposed) _drop();
  }
}
