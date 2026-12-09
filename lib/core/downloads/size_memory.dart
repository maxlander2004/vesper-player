import 'dart:convert';

/// Exact sizes learned from finished downloads.
///
/// Keys are built from the download's identity (module, item, episode, quality
/// and audio track) instead of its URL, so two episodes that happen to share a
/// host and path can never answer for one another. A signed URL's query changes
/// between sessions, so the old host+path key is kept only as a fallback.
///
/// The store is versioned: an older (or corrupt) payload is dropped instead of
/// being trusted.
class SizeMemory {
  SizeMemory._();

  static const int maxEntries = 200;
  static const String settingKey = 'size_memory';
  static const int formatVersion = 2;

  static final Map<String, int> _sizes = <String, int>{};

  static bool _isUrl(Object? value) {
    final text = value?.toString() ?? '';
    return text.startsWith('http://') || text.startsWith('https://');
  }

  static String _clean(Object? value) => (value?.toString() ?? '').trim();

  static String _keyFromArgs(List<Object?> positionals) {
    final pos = positionals.where((v) => v != null).toList(growable: false);
    String? mid;
    String? iid;
    String? eid;
    String q = 'auto';
    String aud = 'original';
    String u = '';

    if (pos.length >= 4) {
      mid = _clean(pos[0]);
      iid = _clean(pos[1]);
      eid = _clean(pos[2]);
      q = _clean(pos[3]);
      if (pos.length >= 5) aud = _clean(pos[4]);
    } else if (pos.length == 3) {
      if (_isUrl(pos[0])) {
        u = _clean(pos[0]);
        q = _clean(pos[1]);
        aud = _clean(pos[2]);
      } else {
        mid = _clean(pos[0]);
        iid = _clean(pos[1]);
        q = _clean(pos[2]);
      }
    } else if (pos.length == 2) {
      if (_isUrl(pos[0])) {
        u = _clean(pos[0]);
        q = _clean(pos[1]);
      } else {
        mid = _clean(pos[0]);
        iid = _clean(pos[1]);
      }
    } else if (pos.length == 1) {
      if (_isUrl(pos[0])) {
        u = _clean(pos[0]);
      } else {
        mid = _clean(pos[0]);
      }
    }

    if (q.isEmpty) q = 'auto';
    q = q.toLowerCase();
    if (aud.isEmpty) aud = 'original';
    aud = aud.toLowerCase();

    final hasIdentity = (mid != null && mid.isNotEmpty) ||
        (iid != null && iid.isNotEmpty) ||
        (eid != null && eid.isNotEmpty);
    if (hasIdentity) {
      return 'm=${mid ?? ''}|i=${iid ?? ''}|e=${eid ?? ''}|q=$q|a=$aud';
    }

    final uri = Uri.tryParse(u);
    final host = uri?.host ?? '';
    final path = uri?.path ?? u;
    final ep = uri?.queryParameters['ep'];
    final base = ep == null ? '$host$path' : '$host$path?ep=$ep';
    return '$base|$q|$aud';
  }

  static String keyOf([
    Object? a,
    Object? b,
    Object? c,
    Object? d,
    Object? e,
    Object? f,
  ]) =>
      _keyFromArgs([a, b, c, d, e, f]);

  static int? lookup([
    Object? a,
    Object? b,
    Object? c,
    Object? d,
    Object? e,
    Object? f,
  ]) =>
      _sizes[keyOf(a, b, c, d, e, f)];

  static void remember([
    Object? a,
    Object? b,
    Object? c,
    Object? d,
    Object? e,
    Object? f,
  ]) {
    final pos = [a, b, c, d, e, f].where((v) => v != null).toList(growable: true);
    int? bytes;
    for (var i = pos.length - 1; i >= 0; i--) {
      if (pos[i] is int) {
        bytes = pos[i] as int;
        pos.removeAt(i);
        break;
      }
    }
    if (bytes == null || bytes <= 0) return;

    final key = keyOf(
      pos.isEmpty ? null : pos[0],
      pos.length > 1 ? pos[1] : null,
      pos.length > 2 ? pos[2] : null,
      pos.length > 3 ? pos[3] : null,
      pos.length > 4 ? pos[4] : null,
      pos.length > 5 ? pos[5] : null,
    );
    _sizes.remove(key);
    _sizes[key] = bytes;
    while (_sizes.length > maxEntries) {
      _sizes.remove(_sizes.keys.first);
    }
  }

  static String encode() => jsonEncode(<String, Object>{
        'v': formatVersion,
        'sizes': _sizes,
      });

  static void hydrate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      if (decoded['v'] != formatVersion) return;
      final sizes = decoded['sizes'];
      if (sizes is! Map) return;
      for (final entry in sizes.entries) {
        final value = entry.value;
        if (value is int && value > 0) {
          _sizes[entry.key.toString()] = value;
        }
      }
    } catch (_) {
      // Corrupt or old-format memory is simply dropped.
    }
  }

  static void clearForTest() => _sizes.clear();
}
