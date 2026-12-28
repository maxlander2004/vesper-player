import 'dart:convert';
import 'dart:typed_data';

/// Minimal, binary-safe bencode codec used by the torrent engine.
///
/// Byte strings decode to [Uint8List]; dictionary keys decode as latin1
/// strings. Encoding accepts int, bool, String, Uint8List/List<int>,
/// List<Object?> and Map<String, Object?>.
class BencodeParser {
  BencodeParser(this.data);

  final List<int> data;
  int index = 0;

  Object? parseValue() {
    if (index >= data.length) {
      throw const FormatException('bencode: unexpected end');
    }
    final c = data[index];
    if (c == 0x69) return _parseInt();
    if (c == 0x6c) return _parseList();
    if (c == 0x64) return _parseDict();
    if (c >= 0x30 && c <= 0x39) return _parseBytes();
    throw FormatException('bencode: unexpected byte $c');
  }

  int _parseInt() {
    index++; // i
    var end = index;
    while (end < data.length && data[end] != 0x65) {
      end++;
    }
    if (end >= data.length) {
      throw const FormatException('bencode: unterminated integer');
    }
    final text = String.fromCharCodes(data.sublist(index, end));
    final value = int.tryParse(text);
    if (value == null) {
      throw FormatException('bencode: bad integer "$text"');
    }
    index = end + 1;
    return value;
  }

  Uint8List _parseBytes() {
    var colon = index;
    while (colon < data.length && data[colon] != 0x3a) {
      colon++;
    }
    if (colon >= data.length) {
      throw const FormatException('bencode: missing string length');
    }
    final len = int.tryParse(String.fromCharCodes(data.sublist(index, colon)));
    if (len == null || len < 0) {
      throw const FormatException('bencode: bad string length');
    }
    final start = colon + 1;
    final end = start + len;
    if (end > data.length) {
      throw const FormatException('bencode: string past end');
    }
    final bytes = Uint8List.fromList(data.sublist(start, end));
    index = end;
    return bytes;
  }

  List<Object?> _parseList() {
    index++; // l
    final out = <Object?>[];
    while (index < data.length && data[index] != 0x65) {
      out.add(parseValue());
    }
    if (index >= data.length) {
      throw const FormatException('bencode: unterminated list');
    }
    index++; // e
    return out;
  }

  Map<String, Object?> _parseDict() {
    index++; // d
    final out = <String, Object?>{};
    while (index < data.length && data[index] != 0x65) {
      final key = parseValue();
      if (key is! Uint8List) {
        throw const FormatException('bencode: dictionary key is not a string');
      }
      out[latin1.decode(key)] = parseValue();
    }
    if (index >= data.length) {
      throw const FormatException('bencode: unterminated dictionary');
    }
    index++; // e
    return out;
  }
}

Object? bdecode(List<int> data) => BencodeParser(data).parseValue();

/// Decodes the first value and reports how many bytes it used.
({Object? value, int consumed}) bdecodePrefix(List<int> data) {
  final parser = BencodeParser(data);
  final value = parser.parseValue();
  return (value: value, consumed: parser.index);
}

Uint8List bencode(Object? value) {
  final out = BytesBuilder(copy: false);

  void enc(Object? v) {
    if (v is int) {
      out.add(ascii.encode('i${v}e'));
      return;
    }
    if (v is bool) {
      enc(v ? 1 : 0);
      return;
    }
    if (v is Uint8List) {
      out.add(ascii.encode('${v.length}:'));
      out.add(v);
      return;
    }
    if (v is String) {
      final bytes = utf8.encode(v);
      out.add(ascii.encode('${bytes.length}:'));
      out.add(bytes);
      return;
    }
    if (v is List<int>) {
      final bytes = Uint8List.fromList(v);
      out.add(ascii.encode('${bytes.length}:'));
      out.add(bytes);
      return;
    }
    if (v is List) {
      out.addByte(0x6c);
      for (final item in v) {
        enc(item);
      }
      out.addByte(0x65);
      return;
    }
    if (v is Map) {
      out.addByte(0x64);
      final keys = v.keys.map((k) => k.toString()).toList()..sort();
      for (final key in keys) {
        enc(key);
        enc(v[key]);
      }
      out.addByte(0x65);
      return;
    }
    throw ArgumentError('bencode: cannot encode ${v.runtimeType}');
  }

  enc(value);
  return out.takeBytes();
}

/// One dictionary entry as a byte map, preserving binary values.
Map<String, Object?>? bdecodeMap(List<int> data) {
  try {
    final value = bdecode(data);
    if (value is Map<String, Object?>) return value;
  } on Object {
    // Not a dictionary.
  }
  return null;
}

Uint8List? bdecodeBytes(Object? value) =>
    value is Uint8List ? value : null;

String? bdecodeString(Object? value) {
  if (value is Uint8List) return utf8.decode(value, allowMalformed: true);
  if (value is String) return value;
  return null;
}
