import 'package:pub_semver/pub_semver.dart';

/// Data shapes for the Synthetiq module catalogue.
///
/// Hand-written on purpose: the repository publishes two indexes that overlap
/// but do not agree field for field, so generated codecs would promise a
/// stability the wire format does not have.

/// A signed module package as listed in `repository.json`.
class ModuleRelease {
  const ModuleRelease({
    required this.moduleId,
    required this.familyId,
    required this.identity,
    required this.contentType,
    required this.version,
    required this.minAppVersion,
    required this.packageUrl,
    required this.packagePath,
    this.sha256,
    this.signature,
    this.moduleFamilyId,
    this.identityNumber,
  });

  final String moduleId;
  final String familyId;
  final String identity;
  final String contentType;
  final String version;
  final String minAppVersion;
  final String packageUrl;
  final String packagePath;
  final String? sha256;
  final String? signature;

  /// Raw `moduleFamilyId` from the index, or null when the field is absent.
  /// The signed message uses an empty string in that case, while [familyId]
  /// falls back to the module id for display and matching.
  final String? moduleFamilyId;

  /// Raw `moduleIdentityNumber` from the index, when present.
  final int? identityNumber;

  /// Zip filename: the only key shared with `catalogue.json` and
  /// `SHA256SUMS`.
  String get fileName {
    final p = packagePath.isNotEmpty ? packagePath : packageUrl;
    return p.split('/').last;
  }

  factory ModuleRelease.fromJson(Map<String, dynamic> json) {
    final path = (json['packagePath'] as String?)?.trim() ?? '';
    final url = (json['packageUrl'] as String?)?.trim() ?? '';
    final id = (json['moduleId'] as String?) ??
        (json['moduleFamilyId'] as String?) ??
        '';
    return ModuleRelease(
      moduleId: id,
      familyId: (json['moduleFamilyId'] as String?) ?? id,
      identity: (json['moduleIdentity'] as String?) ?? '',
      contentType: (json['contentType'] as String?) ?? 'video',
      version: (json['version'] as String?) ?? '0',
      minAppVersion: (json['minAppVersion'] as String?) ?? '0',
      packageUrl: url.isNotEmpty ? url : path,
      packagePath: path.isNotEmpty ? path : url,
      sha256: json['sha256'] as String?,
      signature: json['signature'] as String?,
      moduleFamilyId: json['moduleFamilyId'] as String?,
      identityNumber: json['moduleIdentityNumber'] is num
          ? (json['moduleIdentityNumber'] as num).toInt()
          : int.tryParse('${json['moduleIdentityNumber'] ?? ''}'),
    );
  }
}

/// The shared runtime package some modules may link against.
class BundleRef {
  const BundleRef({
    required this.version,
    required this.minAppVersion,
    required this.packageUrl,
    this.sha256,
    this.signature,
  });

  final int version;
  final String minAppVersion;
  final String packageUrl;
  final String? sha256;
  final String? signature;

  factory BundleRef.fromJson(Map<String, dynamic> json) => BundleRef(
        version: (json['version'] as num?)?.toInt() ?? 0,
        minAppVersion: (json['minAppVersion'] as String?) ?? '0',
        packageUrl: (json['packageUrl'] as String?) ?? '',
        sha256: json['sha256'] as String?,
        signature: json['signature'] as String?,
      );
}

/// `repository.json`: signed releases plus the bundle pointer.
class RepositoryIndex {
  const RepositoryIndex({
    required this.schemaVersion,
    required this.repositoryId,
    required this.name,
    required this.enabled,
    required this.modules,
    this.publishedAtMs = 0,
    this.bundle,
  });

  final int schemaVersion;
  final String repositoryId;
  final String name;
  final bool enabled;
  final int publishedAtMs;
  final BundleRef? bundle;
  final List<ModuleRelease> modules;

  DateTime? get publishedAt => publishedAtMs == 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(publishedAtMs);

  Map<String, ModuleRelease> get byFileName =>
      {for (final m in modules) m.fileName: m};

  factory RepositoryIndex.fromJson(Map<String, dynamic> json) {
    final rawModules = json['modules'];
    return RepositoryIndex(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
      repositoryId: (json['repositoryId'] as String?) ?? '',
      name: (json['name'] as String?) ?? 'Repository',
      enabled: (json['enabled'] as bool?) ?? true,
      publishedAtMs: (json['publishedAtMs'] as num?)?.toInt() ?? 0,
      bundle: json['bundle'] is Map
          ? BundleRef.fromJson(Map<String, dynamic>.from(json['bundle'] as Map))
          : null,
      modules: rawModules is List
          ? rawModules
              .whereType<Map>()
              .map((m) => ModuleRelease.fromJson(Map<String, dynamic>.from(m)))
              .where((m) => m.fileName.isNotEmpty)
              .toList(growable: false)
          : const <ModuleRelease>[],
    );
  }
}

/// One entry of `catalogue.json`: presentation and changelog only. No hashes.
class CatalogueEntry {
  const CatalogueEntry({
    required this.file,
    required this.category,
    required this.purpose,
    required this.recommended,
    required this.language,
    required this.languages,
    this.supports = const <String>[],
    required this.iconUrl,
    this.siteUrl = '',
    required this.changelog,
  });

  final String file;
  final String category;
  final String purpose;
  final bool recommended;
  final String language;
  final List<String> languages;
  final List<String> supports;
  final String iconUrl;
  final String siteUrl;
  final List<String> changelog;

  String get fileName => file.split('/').last;

  factory CatalogueEntry.fromJson(Map<String, dynamic> json) {
    final presentation = json['presentation'] is Map
        ? Map<String, dynamic>.from(json['presentation'] as Map)
        : <String, dynamic>{};
    final langs = presentation['languages'];
    final changes = json['changelog'];
    return CatalogueEntry(
      file: (json['file'] as String?) ?? '',
      category: (presentation['category'] as String?) ?? 'Other',
      purpose: (presentation['purpose'] as String?) ?? '',
      recommended: (presentation['recommended'] as bool?) ?? false,
      language: (presentation['language'] as String?) ?? '',
      supports: presentation['supports'] is List
          ? (presentation['supports'] as List)
              .map((e) => e.toString())
              .toList(growable: false)
          : const <String>[],
      languages: langs is List
          ? langs.map((e) => e.toString()).toList(growable: false)
          : const <String>[],
      iconUrl: (presentation['iconUrl'] as String?) ?? '',
      siteUrl: (presentation['siteUrl'] as String?) ??
          (presentation['baseUrl'] as String?) ??
          '',
      changelog: changes is List
          ? changes.map((e) => e.toString()).toList(growable: false)
          : const <String>[],
    );
  }
}

/// `catalogue.json`.
class CatalogueIndex {
  const CatalogueIndex({
    required this.schemaVersion,
    required this.repositoryId,
    required this.name,
    required this.enabled,
    required this.modules,
    this.bundleVersion = 0,
    this.bundleFile = '',
    this.minAppVersion = '0',
    this.defaultModules = const {},
  });

  final int schemaVersion;
  final String repositoryId;
  final String name;
  final bool enabled;
  final int bundleVersion;
  final String bundleFile;
  final String minAppVersion;
  final Map<String, String> defaultModules;
  final List<CatalogueEntry> modules;

  Map<String, CatalogueEntry> get byFileName =>
      {for (final m in modules) m.fileName: m};

  factory CatalogueIndex.fromJson(Map<String, dynamic> json) {
    final rawModules = json['modules'];
    final defaults = json['defaultModules'];
    return CatalogueIndex(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
      repositoryId: (json['repositoryId'] as String?) ?? '',
      name: (json['name'] as String?) ?? 'Catalogue',
      enabled: (json['enabled'] as bool?) ?? true,
      bundleVersion: (json['bundleVersion'] as num?)?.toInt() ?? 0,
      bundleFile: (json['bundleFile'] as String?) ?? '',
      minAppVersion: (json['minAppVersion'] as String?) ?? '0',
      defaultModules: defaults is Map
          ? defaults.map((k, v) => MapEntry(k.toString(), v.toString()))
          : const <String, String>{},
      modules: rawModules is List
          ? rawModules
              .whereType<Map>()
              .map((m) => CatalogueEntry.fromJson(Map<String, dynamic>.from(m)))
              .where((m) => m.fileName.isNotEmpty)
              .toList(growable: false)
          : const <CatalogueEntry>[],
    );
  }
}

/// A release joined to its presentation entry and its best-known checksum.
class CatalogueModule {
  const CatalogueModule({
    required this.release,
    this.entry,
    this.checksumFromSums,
    this.sourceUrl = '',
    this.sourceName = '',
    this.sourceIsPrimary = true,
    this.repositoryPublishedAtMs = 0,
  });

  final ModuleRelease release;
  final CatalogueEntry? entry;
  final String? checksumFromSums;

  /// `publishedAtMs` of the repository index this release came from. It is
  /// part of the signed message, so install checks it with the signature.
  final int repositoryPublishedAtMs;

  /// Repository this module came from.
  final String sourceUrl;
  final String sourceName;

  /// Primary source modules keep their normal module id. Secondary source
  /// modules are installed under a source-specific id so the same plugin from
  /// two repositories can coexist and back each other up during search.
  final bool sourceIsPrimary;

  String get sourceLabel => sourceName.isNotEmpty ? sourceName : sourceUrl;

  String get fileName => release.fileName;
  String get moduleId => release.moduleId;
  String get version => release.version;
  String get category => entry?.category ?? 'Other';
  String get iconUrl => entry?.iconUrl ?? '';
  String get siteUrl => entry?.siteUrl ?? '';
  String get purpose => entry?.purpose ?? '';
  bool get recommended => entry?.recommended ?? false;
  String get contentType => release.contentType;

  /// Strips the version out of the zip name: `Synthetiq-Anime-1.0.5-beta.8.zip`
  /// becomes `Synthetiq Anime`.
  String get title {
    var name = fileName;
    if (name.toLowerCase().endsWith('.zip')) {
      name = name.substring(0, name.length - 4);
    }
    name = name.replaceAll(RegExp(r'-\d+(\.\d+)+(\.[A-Za-z0-9]+)*$'), '');
    return name.replaceAll('-', ' ').trim();
  }

  /// The checksum to verify against: `SHA256SUMS` first, release metadata next.
  String? get checksum {
    if (checksumFromSums != null && checksumFromSums!.isNotEmpty) {
      return checksumFromSums!.toLowerCase();
    }
    final fallback = release.sha256;
    return (fallback == null || fallback.isEmpty)
        ? null
        : fallback.toLowerCase();
  }

  /// Installed module id. Secondary sources get a stable source-specific
  /// suffix so duplicate plugins from different repositories can both be
  /// installed and queried during search.
  String get installationModuleId {
    if (sourceIsPrimary || sourceUrl.trim().isEmpty) return moduleId;
    final hash = sourceUrl.hashCode.abs().toRadixString(16);
    return '$moduleId@$hash';
  }

  /// True when the two published checksums disagree, which means the
  /// repository is mid-publish and installing now is a coin flip.
  bool get checksumConflict {
    final a = checksumFromSums?.toLowerCase();
    final b = release.sha256?.toLowerCase();
    return a != null && a.isNotEmpty && b != null && b.isNotEmpty && a != b;
  }
}

/// A playable/searchable item returned by a module.
class MediaItem {
  const MediaItem({
    required this.id,
    required this.title,
    this.subtitle,
    this.poster,
    this.payload = const {},
    this.isLive = false,
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? poster;
  final Map<String, dynamic> payload;
  final bool isLive;

  factory MediaItem.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? json['href'] ?? json['url'] ?? json['link'] ?? '')
        .toString()
        .trim();
    if (id.isEmpty) {
      throw ArgumentError('MediaItem.fromJson: missing id/href/url/link');
    }
    return MediaItem(
      id: id,
      title: (json['title'] ?? json['name'] ?? '').toString(),
      subtitle: json['subtitle']?.toString() ?? json['year']?.toString(),
      poster: json['poster']?.toString() ?? json['image']?.toString(),
      payload: json,
      isLive: json['isLive'] == true || json['live'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        ...payload,
        'id': id,
        'title': title,
        if (subtitle != null) 'subtitle': subtitle,
        if (poster != null) 'poster': poster,
        'isLive': isLive,
      };
}

class Episode {
  const Episode({
    required this.id,
    required this.title,
    this.number = 0,
    this.season = 1,
    this.overview,
    this.thumbnail,
    this.isLive = false,
  });

  final String id;
  final String title;
  final int number;
  final int season;
  final String? overview;
  final String? thumbnail;
  final bool isLive;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'number': number,
        'season': season,
        if (overview != null) 'overview': overview,
        if (thumbnail != null) 'thumbnail': thumbnail,
        'isLive': isLive,
      };

  String get label {
    if (number <= 0) return title;
    if (season > 0) {
      return 'S$season:E${number.toString().padLeft(2, '0')}';
    }
    return 'E${number.toString().padLeft(2, '0')}';
  }

  factory Episode.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? json['href'] ?? json['url'] ?? json['link'] ?? '')
        .toString()
        .trim();
    if (id.isEmpty) {
      throw ArgumentError('Episode.fromJson: missing id/href/url/link');
    }
    return Episode(
      id: id,
      title: (json['title'] ?? json['name'] ?? '').toString(),
      number: (json['number'] as num?)?.toInt() ??
          int.tryParse(json['number']?.toString() ?? '') ??
          0,
      season: (json['season'] as num?)?.toInt() ?? 1,
      overview: json['overview']?.toString(),
      thumbnail: json['thumbnail']?.toString() ?? json['image']?.toString(),
      isLive: json['isLive'] == true || json['live'] == true,
    );
  }
}

class MediaDetail {
  const MediaDetail({
    required this.item,
    this.overview,
    this.backdrop,
    this.year,
    this.episodes = const [],
  });

  final MediaItem item;
  final String? overview;
  final String? backdrop;
  final int? year;
  final List<Episode> episodes;

  String get title => item.title;
  String get poster => item.poster ?? '';
}

/// One subtitle track a module offered.
///
/// Modules send either a plain URL string or an object such as
/// `{url, language, label, format}`. Both become a [SubtitleRef] so the URL is
/// never flattened into text like `"{url: ...}"` before it reaches the
/// downloader or the player.
class SubtitleRef {
  const SubtitleRef({
    required this.url,
    this.language = '',
    this.label = '',
    this.format = '',
  });

  final String url;
  final String language;
  final String label;
  final String format;

  bool get isEmpty => url.trim().isEmpty;

  /// Accepts a string URL, a map from a module, or an existing ref.
  factory SubtitleRef.fromAny(Object? raw) {
    if (raw is SubtitleRef) return raw;
    if (raw is Map) {
      final m = Map<String, dynamic>.from(raw);
      return SubtitleRef(
        url: (m['url'] ?? m['file'] ?? m['src'] ?? '').toString().trim(),
        language: (m['language'] ?? m['lang'] ?? '').toString().trim(),
        label: (m['label'] ?? m['name'] ?? '').toString().trim(),
        format: (m['format'] ?? '').toString().trim(),
      );
    }
    return SubtitleRef(url: raw?.toString().trim() ?? '');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'url': url,
        if (language.isNotEmpty) 'language': language,
        if (label.isNotEmpty) 'label': label,
        if (format.isNotEmpty) 'format': format,
      };
}

/// One playable URL plus what is needed to play it.
class StreamSource {
  const StreamSource({
    required this.url,
    required this.type,
    this.quality = 'auto',
    this.headers = const {},
    this.subtitles = const [],
    this.streamType,
    this.contentType,
    this.serverName,
    this.label,
    this.height,
    this.language,
    this.requiresHeaders = false,
    this.audio = '',
    this.torrentInfoHash,
    this.torrentTrackers = const <String>[],
    this.torrentFileIndex,
    this.torrentFileName,
  });

  /// `hls` or `mp4`.
  final String type;
  final String url;
  final String quality;
  final Map<String, String> headers;
  final List<SubtitleRef> subtitles;
  final String? streamType;
  final String? contentType;
  final String? serverName;
  final String? label;
  final int? height;
  final String? language;
  final bool requiresHeaders;

  /// `sub` (original audio with subtitles), `dub` (English dub), or empty when
  /// the module does not say. Two servers that differ only here are two audio
  /// versions of the same episode.
  final String audio;

  /// Torrent metadata for Stremio streams that have no direct HTTP URL.
  final String? torrentInfoHash;
  final List<String> torrentTrackers;
  final int? torrentFileIndex;
  final String? torrentFileName;

  bool get isDub => audio == 'dub';

  bool get isHls {
    final explicit = (streamType ?? type).toLowerCase();
    if (explicit == 'hls' || explicit.contains('m3u')) return true;
    if (explicit == 'mp4' || explicit == 'file' || explicit == 'direct') {
      return false;
    }
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('mpegurl') || ct.contains('x-mpegurl')) return true;
    final uri = Uri.tryParse(url);
    final path = (uri?.path ?? url).toLowerCase();
    if (path.endsWith('.m3u8')) return true;
    return false;
  }

  bool get isTorrent =>
      torrentInfoHash != null && torrentInfoHash!.trim().isNotEmpty;

  factory StreamSource.fromJson(Map<String, dynamic> json) {
    final url = (json['url'] ?? json['file'] ?? '').toString();
    final rawHeaders = json['headers'];
    final subs = json['subtitles'];
    return StreamSource(
      type: (json['type'] as String?) ??
          (json['streamType']?.toString().toLowerCase().contains('m3u') == true
              ? 'hls'
              : (url.toLowerCase().endsWith('.m3u8') ? 'hls' : 'mp4')),
      streamType:
          json['streamType']?.toString() ?? json['stream_type']?.toString(),
      contentType:
          json['contentType']?.toString() ?? json['content_type']?.toString(),
      serverName: json['serverName']?.toString() ?? json['server']?.toString(),
      label: json['label']?.toString() ?? json['name']?.toString(),
      height: (json['height'] as num?)?.toInt() ??
          int.tryParse(json['height']?.toString() ?? ''),
      language: json['language']?.toString(),
      audio: (json['audio'] ?? '').toString().trim().toLowerCase(),
      torrentInfoHash: json['torrentInfoHash']?.toString(),
      torrentTrackers: json['torrentTrackers'] is List
          ? (json['torrentTrackers'] as List)
              .map((e) => e.toString())
              .toList(growable: false)
          : const <String>[],
      torrentFileIndex: (json['torrentFileIndex'] as num?)?.toInt() ??
          int.tryParse(json['torrentFileIndex']?.toString() ?? ''),
      torrentFileName: json['torrentFileName']?.toString(),
      requiresHeaders:
          json['requiresHeaders'] == true || json['requires_headers'] == true,
      url: url,
      quality: (json['quality']?.toString() ?? 'auto'),
      headers: rawHeaders is Map
          ? rawHeaders.map((k, v) => MapEntry(k.toString(), v.toString()))
          : const {},
      subtitles: subs is List
          ? subs
              .map(SubtitleRef.fromAny)
              .where((s) => !s.isEmpty)
              .toList(growable: false)
          : const <SubtitleRef>[],
    );
  }

  /// Round-trips through [fromJson]; used to store alternate download servers.
  Map<String, dynamic> toJson() => {
        'url': url,
        'type': type,
        'quality': quality,
        if (headers.isNotEmpty) 'headers': headers,
        if (subtitles.isNotEmpty)
          'subtitles': [for (final s in subtitles) s.toJson()],
        if (streamType != null) 'streamType': streamType,
        if (contentType != null) 'contentType': contentType,
        if (serverName != null) 'serverName': serverName,
        if (language != null) 'language': language,
        if (requiresHeaders) 'requiresHeaders': true,
        if (audio.isNotEmpty) 'audio': audio,
        if (torrentInfoHash != null) 'torrentInfoHash': torrentInfoHash,
        if (torrentTrackers.isNotEmpty) 'torrentTrackers': torrentTrackers,
        if (torrentFileIndex != null) 'torrentFileIndex': torrentFileIndex,
        if (torrentFileName != null) 'torrentFileName': torrentFileName,
      };
}

/// A friendly module name for lists: never the zip filename or a version
/// string. `AniKoto.5.0.6-beta.3.v5.0.6-beta.3` becomes `AniKoto`.
String moduleDisplayName(String raw, {String version = ''}) {
  var name = raw.trim();
  if (name.toLowerCase().endsWith('.zip')) {
    name = name.substring(0, name.length - 4);
  }
  if (version.trim().isNotEmpty) {
    name = name.replaceAll(version.trim(), '');
  }
  // Strip one or more trailing version tokens (e.g. `-1.0.5-beta.3` or
  // `.5.0.6-beta.3.v5.0.6-beta.3`). Repeat because a name can carry the
  // version twice, dotted and prefixed with `v`.
  final trailing = RegExp(
    r'[._\-\s]*v?\d+\.\d+(\.\d+)?([.\-+][A-Za-z0-9]+)*$',
    caseSensitive: false,
  );
  for (var i = 0; i < 3; i++) {
    final match = trailing.firstMatch(name);
    if (match == null || match.start <= 0) break;
    name = name.substring(0, match.start);
  }
  name = name
      .replaceAll(RegExp(r'[._]+'), ' ')
      .replaceAll(RegExp(r'\s{2,}'), ' ')
      .trim();
  return name.isEmpty ? raw.trim() : name;
}

/// The newest module contract this build can host.
///
/// Every module ships `module.json` with a `contractVersion`, which is the
/// host API the code actually calls. That is the number worth enforcing;
/// `minAppVersion` in the catalogue is the publishing app's version and is
/// pinned to 9.0.112 across the whole repository.
const int kSupportedContractVersion = 4;

/// Compares dotted versions, treating `-beta.3` and similar suffixes as older
/// than the plain release. Returns negative, zero or positive as usual.
int compareVersions(String a, String b) {
  Version? va;
  Version? vb;
  try {
    va = Version.parse(a.trim());
  } on Object {
    va = null;
  }
  try {
    vb = Version.parse(b.trim());
  } on Object {
    vb = null;
  }
  if (va != null && vb != null) return va.compareTo(vb);
  // Fallback for non-semver strings.
  final coreA = a.split('-').first.split('.');
  final coreB = b.split('-').first.split('.');
  final len = coreA.length > coreB.length ? coreA.length : coreB.length;
  for (var i = 0; i < len; i++) {
    final x = i < coreA.length ? int.tryParse(coreA[i]) ?? 0 : 0;
    final y = i < coreB.length ? int.tryParse(coreB[i]) ?? 0 : 0;
    if (x != y) return x.compareTo(y);
  }
  final preA = a.contains('-');
  final preB = b.contains('-');
  if (preA == preB) return 0;
  return preA ? -1 : 1;
}

/// Stable key for a stream source, used to track which servers have failed
/// during playback. Matches the player's own [_sourceKey].
String streamSourceKey(StreamSource source) =>
    '${source.serverName ?? ''}|${source.url}';

/// Returns the index of the next server that has not failed yet, or null when
/// every other server has already been tried. Used for playback server
/// fallback.
int? nextServerIndex(
  List<StreamSource> sources,
  int current,
  Set<String> failedKeys,
) {
  for (var i = 0; i < sources.length; i++) {
    if (i == current) continue;
    final key = streamSourceKey(sources[i]);
    if (failedKeys.contains(key)) continue;
    return i;
  }
  return null;
}
