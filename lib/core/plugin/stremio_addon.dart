import 'dart:convert';

import 'stremio_quality.dart';

/// Fixed roles for Stremio add-on sources.
class StremioRoles {
  static const String primaryHome = 'primaryHome';
  static const String secondaryHome = 'secondaryHome';
  static const String streamOnly = 'streamOnly';
  static const String optional = 'optional';
  static const String directHttp = 'directHttp';

  static const List<String> homeRoles = <String>[primaryHome, secondaryHome];

  static const Map<String, int> priority = <String, int>{
    primaryHome: 0,
    secondaryHome: 1,
    streamOnly: 2,
    optional: 3,
    directHttp: 4,
  };

  static String label(String role) {
    switch (role) {
      case primaryHome:
        return 'Primary Home';
      case secondaryHome:
        return 'Secondary Home';
      case streamOnly:
        return 'Stream only';
      case optional:
        return 'Optional / paid';
      case directHttp:
        return 'Direct HTTP (Stream & Download)';
      default:
        return role;
    }
  }
}

/// A configured Stremio add-on slot (JSON manifest source).
///
/// This is deliberately separate from signed `.zip` modules: add-ons never
/// pass through `module_signature.dart` and `.zip` verification is untouched.
class StremioAddonSource {
  const StremioAddonSource({
    required this.id,
    required this.name,
    this.url = '',
    this.role = StremioRoles.streamOnly,
    this.enabled = true,
    this.builtin = false,
    this.qualityRange = '',
  });

  final String id;
  final String name;

  /// Manifest URL or base URL; empty means the slot is not configured yet.
  final String url;
  final String role;
  final bool enabled;
  final bool builtin;

  /// Optional explicit range; when empty it comes from the manifest or the
  /// default 480p–1080p filter window.
  final String qualityRange;

  bool get isHomeRole => StremioRoles.homeRoles.contains(role);
  bool get isStreamRole =>
      role == StremioRoles.streamOnly ||
      role == StremioRoles.optional ||
      role == StremioRoles.directHttp;
  bool get hasUrl => isValidAddonUrl(url);
  bool get isActive => enabled && hasUrl;

  String get baseUrl => normalizeAddonBaseUrl(url);
  String get manifestUrl => '$baseUrl/manifest.json';

  StremioAddonSource copyWith({
    String? name,
    String? url,
    String? role,
    bool? enabled,
    bool? builtin,
    String? qualityRange,
  }) =>
      StremioAddonSource(
        id: id,
        name: name ?? this.name,
        url: url ?? this.url,
        role: role ?? this.role,
        enabled: enabled ?? this.enabled,
        builtin: builtin ?? this.builtin,
        qualityRange: qualityRange ?? this.qualityRange,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'url': url,
        'role': role,
        'enabled': enabled,
        if (builtin) 'builtin': true,
        if (qualityRange.trim().isNotEmpty) 'qualityRange': qualityRange,
      };

  factory StremioAddonSource.fromJson(Map<String, dynamic> json) =>
      StremioAddonSource(
        id: (json['id'] ?? '').toString().trim(),
        name: (json['name'] ?? json['id'] ?? '').toString().trim(),
        url: (json['url'] ?? '').toString().trim(),
        role: StremioRoles.priority.containsKey(json['role'])
            ? json['role'] as String
            : StremioRoles.directHttp,
        enabled: json['enabled'] != false,
        builtin: json['builtin'] == true,
        qualityRange: (json['qualityRange'] ?? '').toString().trim(),
      );

  @override
  bool operator ==(Object other) =>
      other is StremioAddonSource &&
      other.id == id &&
      other.name == name &&
      other.url == url &&
      other.role == role &&
      other.enabled == enabled &&
      other.qualityRange == qualityRange;

  @override
  int get hashCode => Object.hash(id, name, url, role, enabled, qualityRange);
}

/// Normalizes an add-on manifest URL to its base URL (no trailing slash and
/// no `/manifest.json`).
String normalizeAddonBaseUrl(String value) {
  var url = value.trim();
  while (url.endsWith('/')) {
    url = url.substring(0, url.length - 1);
  }
  final lower = url.toLowerCase();
  const suffix = '/manifest.json';
  if (lower.endsWith(suffix)) {
    url = url.substring(0, url.length - suffix.length);
  }
  while (url.endsWith('/')) {
    url = url.substring(0, url.length - 1);
  }
  return url;
}

bool isValidAddonUrl(String value) {
  final normalized = normalizeAddonBaseUrl(value);
  if (normalized.isEmpty) return false;
  final uri = Uri.tryParse(normalized);
  if (uri == null || uri.host.isEmpty) return false;
  final scheme = uri.scheme.toLowerCase();
  return scheme == 'http' || scheme == 'https';
}

/// Reference stored in Vesper item ids so a Stremio title keeps its add-on and
/// content type through detail, play and download screens.
class StremioRef {
  static const String prefix = 'stremio:';
  static const String modulePrefix = '@stremio/';

  static String encode({
    required String addonId,
    required String type,
    required String itemId,
  }) =>
      '$prefix${Uri.encodeComponent(addonId)}|$type|$itemId';

  static StremioRefData? decode(String id) {
    if (!id.startsWith(prefix)) return null;
    final rest = id.substring(prefix.length);
    final first = rest.indexOf('|');
    if (first <= 0) return null;
    final second = rest.indexOf('|', first + 1);
    if (second < 0) return null;
    final itemId = rest.substring(second + 1);
    if (itemId.isEmpty) return null;
    String addonId;
    try {
      addonId = Uri.decodeComponent(rest.substring(0, first));
    } on Object {
      addonId = rest.substring(0, first);
    }
    return StremioRefData(
      addonId: addonId,
      type: rest.substring(first + 1, second),
      itemId: itemId,
    );
  }

  static bool isRef(String id) => id.startsWith(prefix);

  static String moduleIdFor(String addonId) => '$modulePrefix$addonId';

  static String? addonIdFromModuleId(String moduleId) =>
      moduleId.startsWith(modulePrefix)
          ? moduleId.substring(modulePrefix.length)
          : null;

  static bool isModuleId(String id) => id.startsWith(modulePrefix);
}

class StremioRefData {
  const StremioRefData({
    required this.addonId,
    required this.type,
    required this.itemId,
  });

  final String addonId;
  final String type;
  final String itemId;
}

/// One `catalog` entry from `manifest.json`.
class StremioCatalog {
  const StremioCatalog({
    required this.type,
    required this.id,
    required this.name,
    this.extra = const <StremioExtra>[],
    this.showInHome = true,
  });

  final String type;
  final String id;
  final String name;
  final List<StremioExtra> extra;
  final bool showInHome;

  factory StremioCatalog.fromJson(Map<String, dynamic> json) {
    final rawExtra = json['extra'];
    final rawShow = json['showInHome'];
    return StremioCatalog(
      type: (json['type'] ?? '').toString().trim(),
      id: (json['id'] ?? '').toString().trim(),
      name: (json['name'] ?? json['id'] ?? '').toString().trim(),
      showInHome: rawShow != false && rawShow?.toString().toLowerCase() != 'false',
      extra: rawExtra is List
          ? rawExtra
              .whereType<Map>()
              .map((e) => StremioExtra.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false)
          : const <StremioExtra>[],
    );
  }

  /// Whether this catalog is allowed to draw a Home row.
  ///
  /// Skips `showInHome: false`, search-only catalogs and catalogs with a
  /// required extra parameter that has no default value.
  bool get supportsHome {
    if (!showInHome) return false;
    if (type.isEmpty || id.isEmpty) return false;
    for (final e in extra) {
      final hasDefault = e.defaultValue.trim().isNotEmpty;
      if (e.isRequired && !hasDefault) return false;
      if (e.name.toLowerCase() == 'search' && e.isRequired) return false;
    }
    return true;
  }

  bool get supportsSearch =>
      extra.any((e) => e.name.toLowerCase() == 'search');

  /// Extra parameters sent with the first Home page.
  Map<String, String> get defaultExtra => <String, String>{
        for (final e in extra)
          if (e.defaultValue.trim().isNotEmpty) e.name: e.defaultValue.trim(),
      };
}

class StremioExtra {
  const StremioExtra({
    required this.name,
    this.isRequired = false,
    this.defaultValue = '',
  });

  final String name;
  final bool isRequired;
  final String defaultValue;

  factory StremioExtra.fromJson(Map<String, dynamic> json) {
    final rawRequired = json['isRequired'];
    final rawDefault = json['default'] ?? json['defaultValue'] ?? '';
    return StremioExtra(
      name: (json['name'] ?? '').toString().trim(),
      isRequired:
          rawRequired == true || rawRequired?.toString().toLowerCase() == 'true',
      defaultValue: rawDefault.toString().trim(),
    );
  }
}

/// Parsed `manifest.json`.
class StremioManifest {
  const StremioManifest({
    required this.id,
    required this.name,
    this.version = '',
    this.description = '',
    this.types = const <String>[],
    this.resources = const <String>[],
    this.catalogs = const <StremioCatalog>[],
    this.raw = const <String, dynamic>{},
  });

  final String id;
  final String name;
  final String version;
  final String description;
  final List<String> types;

  /// Resource names (`catalog`, `meta`, `stream`).
  final List<String> resources;
  final List<StremioCatalog> catalogs;
  final Map<String, dynamic> raw;

  factory StremioManifest.fromJson(Map<String, dynamic> json) {
    final rawTypes = json['types'];
    final rawResources = json['resources'];
    final resources = <String>[];
    if (rawResources is List) {
      for (final item in rawResources) {
        if (item is Map) {
          final name = (item['name'] ?? '').toString().trim();
          if (name.isNotEmpty) resources.add(name);
        } else {
          final name = item.toString().trim();
          if (name.isNotEmpty) resources.add(name);
        }
      }
    }
    final rawCatalogs = json['catalogs'];
    return StremioManifest(
      id: (json['id'] ?? '').toString().trim(),
      name: (json['name'] ?? json['id'] ?? '').toString().trim(),
      version: (json['version'] ?? '').toString().trim(),
      description: (json['description'] ?? '').toString().trim(),
      types: rawTypes is List
          ? rawTypes
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList(growable: false)
          : const <String>[],
      resources: List<String>.unmodifiable(resources),
      catalogs: rawCatalogs is List
          ? rawCatalogs
              .whereType<Map>()
              .map((e) => StremioCatalog.fromJson(Map<String, dynamic>.from(e)))
              .where((c) => c.type.isNotEmpty && c.id.isNotEmpty)
              .toList(growable: false)
          : const <StremioCatalog>[],
      raw: Map<String, dynamic>.unmodifiable(json),
    );
  }

  bool supportsResource(String name) =>
      resources.isEmpty || resources.contains(name);

  bool supportsType(String type) {
    if (types.isEmpty) return true;
    return types.contains(type);
  }

  /// Manifest quality range label, e.g. `480p-1080p`.
  String get qualityRange => addonQualityRange(raw);
}

/// Fixed source hierarchy. Primary Home sources come first, then Secondary,
/// then stream-only resolvers and optional/debrid slots.
List<StremioAddonSource> defaultStremioSources() => const <StremioAddonSource>[
      StremioAddonSource(
        id: 'torrentclaw',
        name: 'TorrentClaw',
        url: 'https://torrentclaw.com/api/stremio/manifest.json',
        role: StremioRoles.primaryHome,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'cinetorrent',
        name: 'CineTorrent',
        url:
            'https://150203dd784e-cinetorrent-addon.baby-beamup.club/manifest.json',
        role: StremioRoles.primaryHome,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'micoleao',
        name: 'Mico Leao Dublado',
        url:
            'https://27a5b2bfe3c0-stremio-brazilian-addon.baby-beamup.club/manifest.json',
        role: StremioRoles.primaryHome,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'streamingcatalogs',
        name: 'Streaming Catalogs',
        url:
            'https://7a82163c306e-stremio-netflix-catalog-addon.baby-beamup.club/manifest.json',
        role: StremioRoles.secondaryHome,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'tmdb',
        name: 'TMDB',
        role: StremioRoles.secondaryHome,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'plaviohd',
        name: 'PlavioHD',
        url: 'https://hd.plavio.site/manifest.json',
        role: StremioRoles.directHttp,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'moviezz',
        name: 'Moviezz',
        url: 'https://moviezz.pxxl.pro/manifest.json',
        role: StremioRoles.directHttp,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'yastream',
        name: 'Yastream',
        url: 'https://yastream.tamthai.de/manifest.json',
        role: StremioRoles.directHttp,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'notorrent',
        name: 'NoTorrent',
        url: 'https://addon.notorrent2.workers.dev/manifest.json',
        role: StremioRoles.directHttp,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'webstreamrmbg',
        name: 'WebStreamrMBG',
        url: 'https://87d6a6ef6b58-webstreamrmbg.baby-beamup.club/manifest.json',
        role: StremioRoles.directHttp,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'superflix',
        name: 'Superflix',
        url:
            'https://23dfbfad8cb2-stremio-addon-superflix.baby-beamup.club/177757301048317615872/manifest.json',
        role: StremioRoles.directHttp,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'penguplay',
        name: 'PenguPlay',
        url: 'https://pengu.uk/manifest.json',
        role: StremioRoles.directHttp,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'flixstreams',
        name: 'Flix-Streams Free',
        url: 'https://flixnest.app/flix-streams/manifest.json',
        role: StremioRoles.directHttp,
        builtin: true,
      ),
      StremioAddonSource(
        id: 'customdirecthttp',
        name: 'Custom Direct HTTP',
        role: StremioRoles.directHttp,
        enabled: false,
        builtin: true,
      ),
    ];

/// Decodes the saved source list, merging in any built-in slot that the saved
/// JSON does not mention so new releases bring new slots without a migration.
List<StremioAddonSource> decodeStremioSources(String? raw) {
  final defaults = defaultStremioSources();
  if (raw == null || raw.trim().isEmpty) return defaults;
  late final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on Object {
    return defaults;
  }
  if (decoded is! List) return defaults;
  const removedIds = <String>{
    'aiostreams',
    'mediafusion',
    'comet',
    'torrentio',
    'directhttp',
  };
  const removedRoles = <String>{
    StremioRoles.streamOnly,
    StremioRoles.optional,
  };
  final saved = <String, StremioAddonSource>{};
  final custom = <StremioAddonSource>[];
  for (final item in decoded.whereType<Map>()) {
    final source =
        StremioAddonSource.fromJson(Map<String, dynamic>.from(item));
    if (source.id.isEmpty) continue;
    if (removedIds.contains(source.id) || removedRoles.contains(source.role)) {
      continue;
    }
    final isBuiltin = defaults.any((d) => d.id == source.id);
    if (isBuiltin) {
      saved[source.id] = source.copyWith(builtin: true);
    } else {
      custom.add(source);
    }
  }
  final merged = <StremioAddonSource>[
    for (final d in defaults) saved[d.id] ?? d,
    ...custom,
  ];
  return List<StremioAddonSource>.unmodifiable(merged);
}

String encodeStremioSources(List<StremioAddonSource> sources) => jsonEncode(
      sources.map((s) => s.toJson()).toList(growable: false),
    );

int _roleOrder(String role) => StremioRoles.priority[role] ?? 99;

/// Enabled, configured Home sources in the fixed priority order.
List<StremioAddonSource> orderedStremioHomeSources(
  List<StremioAddonSource> sources, {
  bool showSecondaryHome = true,
}) {
  final indexed = <(int, StremioAddonSource)>[];
  for (var i = 0; i < sources.length; i++) {
    final s = sources[i];
    if (!s.isActive || !s.isHomeRole) continue;
    if (s.role == StremioRoles.secondaryHome && !showSecondaryHome) continue;
    indexed.add((i, s));
  }
  indexed.sort((a, b) {
    final byRole = _roleOrder(a.$2.role).compareTo(_roleOrder(b.$2.role));
    if (byRole != 0) return byRole;
    return a.$1.compareTo(b.$1);
  });
  return List<StremioAddonSource>.unmodifiable(indexed.map((e) => e.$2));
}

/// Enabled, configured stream providers (stream-only, optional and direct).
List<StremioAddonSource> orderedStremioStreamSources(
  List<StremioAddonSource> sources,
) {
  final indexed = <(int, StremioAddonSource)>[];
  for (var i = 0; i < sources.length; i++) {
    final s = sources[i];
    if (!s.isActive) continue;
    if (!(s.isStreamRole || s.isHomeRole)) continue;
    if (s.isHomeRole) continue; // Home add-ons are queried as the primary.
    indexed.add((i, s));
  }
  indexed.sort((a, b) {
    final byRole = _roleOrder(a.$2.role).compareTo(_roleOrder(b.$2.role));
    if (byRole != 0) return byRole;
    return a.$1.compareTo(b.$1);
  });
  return List<StremioAddonSource>.unmodifiable(indexed.map((e) => e.$2));
}
