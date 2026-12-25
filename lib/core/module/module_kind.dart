/// Vesper only shows modules for movies, anime, TV series and live TV.
const Set<String> allowedModuleKinds = <String>{
  'movie',
  'movies',
  'film',
  'films',
  'anime',
  'tv',
  'series',
  'tvseries',
  'tv_series',
  'television',
  'show',
  'shows',
  'live',
  'livetv',
  'live_tv',
  'live television',
  'video',
};

/// Kinds that describe a live TV module. These are allowed (so the module can
/// be installed) but they are never shown on Home and their channels surface in
/// the Live tab instead.
const Set<String> liveModuleKinds = <String>{
  'live',
  'livetv',
  'live_tv',
  'live television',
  'livechannel',
  'livechannels',
  'live stream',
  'livestream',
  'iptv',
  'liveiptv',
  'live_tv_channel',
  'livetvchannel',
};

const Set<String> hiddenModuleKinds = <String>{
  'manga',
  'comic',
  'comics',
  'music',
  'audio',
  'novel',
  'book',
  'books',
  'game',
  'games',
  'gaming',
};

/// Normalize a kind value the same way [moduleKindValues] outputs are
/// normalized before comparison.
String _normalizeKind(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');

final Set<String> _allowedNormalized = allowedModuleKinds
    .map(_normalizeKind)
    .where((v) => v.isNotEmpty)
    .toSet();
final Set<String> _hiddenNormalized = hiddenModuleKinds
    .map(_normalizeKind)
    .where((v) => v.isNotEmpty)
    .toSet();
final Set<String> _liveNormalized = liveModuleKinds
    .map(_normalizeKind)
    .where((v) => v.isNotEmpty)
    .toSet();

/// Flatten a module metadata object into the strings that describe its kind.
List<String> moduleKindValues(Object? metadata) {
  if (metadata == null) return const <String>[];
  if (metadata is String) return <String>[metadata];
  if (metadata is Iterable) {
    final out = <String>[];
    for (final item in metadata) {
      out.addAll(moduleKindValues(item));
    }
    return out;
  }
  if (metadata is Map) {
    final out = <String>[];
    // Only read fields that describe the module's kind. Language and other
    // fields must not decide whether the module is shown.
    for (final key in const <String>[
      'type',
      'kind',
      'contentType',
      'content_type',
      'category',
      'categories',
      'supports',
      'supportedTypes',
      'supported_types',
      'contentTypes',
      'content_types',
    ]) {
      if (metadata.containsKey(key)) {
        out.addAll(moduleKindValues(metadata[key]));
      }
    }
    return out;
  }
  return <String>[metadata.toString()];
}

/// Whether a module metadata object describes an allowed kind.
bool isAllowedModuleKind(Object? metadata) {
  final values = moduleKindValues(metadata);
  if (values.isEmpty) {
    // No kind information: keep existing modules working.
    return true;
  }
  final normalized = values
      .map(_normalizeKind)
      .where((v) => v.isNotEmpty)
      .toList(growable: false);
  if (normalized.any(_hiddenNormalized.contains)) return false;
  // If the metadata only says "video", allow it.
  if (normalized.any(_allowedNormalized.contains)) return true;
  // Unknown kind: hide it, so only the supported kinds show.
  return false;
}

/// Whether a module metadata object describes a live TV module.
bool isLiveModuleKind(Object? metadata) {
  final values = moduleKindValues(metadata);
  if (values.isEmpty) return false;
  final normalized = values
      .map(_normalizeKind)
      .where((v) => v.isNotEmpty)
      .toList(growable: false);
  return normalized.any(_liveNormalized.contains);
}

/// Aliases for the live TV module check, so callers can use whichever name
/// their tests or screens expect.
bool isLiveTvModuleKind(Object? metadata) => isLiveModuleKind(metadata);
bool isLiveTvModule(Object? metadata) => isLiveModuleKind(metadata);
bool isLiveModule(Object? metadata) => isLiveModuleKind(metadata);
bool isLiveTv(Object? metadata) => isLiveModuleKind(metadata);

/// Build a metadata map for an installed module.
Map<String, dynamic> installedModuleMetadata(dynamic module) {
  try {
    return <String, dynamic>{
      'type': (module as dynamic).contentType?.toString(),
      'category': (module as dynamic).category?.toString(),
      'name': (module as dynamic).name?.toString(),
    };
  } catch (_) {
    return const <String, dynamic>{};
  }
}

/// Build a metadata map for a catalogue module.
Map<String, dynamic> catalogueModuleMetadata(dynamic module) {
  try {
    return <String, dynamic>{
      'type': (module as dynamic).contentType?.toString(),
      'category': (module as dynamic).category?.toString(),
      'supports': (module as dynamic).entry?.supports,
      'name': (module as dynamic).title?.toString(),
    };
  } catch (_) {
    return const <String, dynamic>{};
  }
}