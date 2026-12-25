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
      .map((v) => v.trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), ''))
      .where((v) => v.isNotEmpty)
      .toList(growable: false);
  if (normalized.any(hiddenModuleKinds.contains)) return false;
  // If the metadata only says "video", allow it.
  if (normalized.any(allowedModuleKinds.contains)) return true;
  // Unknown kind: hide it, so only the supported kinds show.
  return false;
}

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
    };
  } catch (_) {
    return const <String, dynamic>{};
  }
}
