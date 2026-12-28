import 'dart:async';

import '../downloads/header_ladder.dart';
import '../models.dart';
import 'plugin.dart';
import 'stremio_addon.dart';
import 'stremio_client.dart';
import 'stremio_quality.dart';

/// Maps one Stremio `stream` object to a Vesper [StreamSource].
///
/// Only direct HTTP(S) URLs are supported; torrent infoHashes are skipped
/// because this player does not run a torrent engine. Quality is read from
/// `name`, `title` and `description`; `behaviorHints.proxyHeaders.request` is
/// forwarded as request headers.
StreamSource? mapStremioStream(
  Map<String, dynamic> stream, {
  required String addonLabel,
  bool allowOutOfRange = false,
}) {
  final url = (stream['url'] ?? '').toString().trim();
  final infoHash = (stream['infoHash'] ?? stream['info_hash'] ?? '')
      .toString()
      .trim();
  final isTorrent = url.isEmpty && infoHash.isNotEmpty;
  if (!isTorrent) {
    if (url.isEmpty) return null;
    final lowerUrl = url.toLowerCase();
    if (!lowerUrl.startsWith('http://') && !lowerUrl.startsWith('https://')) {
      return null;
    }
  }
  final name = (stream['name'] ?? '').toString().trim();
  final title = (stream['title'] ?? '').toString().trim();
  final description = (stream['description'] ?? '').toString().trim();
  final hints = stream['behaviorHints'] is Map
      ? Map<String, dynamic>.from(stream['behaviorHints'] as Map)
      : null;
  final filename = (hints?['filename'] ?? '').toString();
  final text = '$name $title $description $filename';
  final heights = qualitiesInText(text);
  int? chosen;
  if (heights.isNotEmpty) {
    final allowed = heights
        .where((h) => isQualityAllowed(h, allowOutOfRange: allowOutOfRange))
        .toList()
      ..sort();
    if (allowed.isEmpty) return null;
    chosen = allowed.last;
  }
  final headers = Map<String, String>.from(HeaderLadder.fromProxyHints(hints));
  final direct = stream['headers'];
  if (direct is Map) {
    headers.addAll(
      HeaderLadder.fromProxyHints(<String, dynamic>{'headers': direct}),
    );
  }
  final lowerUrl = url.toLowerCase();
  final path = Uri.tryParse(url)?.path.toLowerCase() ?? lowerUrl;
  final isHls = !isTorrent && (path.endsWith('.m3u8') || lowerUrl.contains('.m3u8'));
  // Trackers from Stremio `sources` (e.g. "tracker:udp://...").
  final trackers = <String>[];
  final rawSources = stream['sources'];
  if (rawSources is List) {
    for (final item in rawSources) {
      var t = item.toString().trim();
      if (t.toLowerCase().startsWith('tracker:')) {
        t = t.substring('tracker:'.length).trim();
      }
      if (t.toLowerCase().startsWith('dht:')) continue;
      if (t.isNotEmpty) trackers.add(t);
    }
  }
  final rawTrackers = stream['trackers'] ?? stream['announce'];
  if (rawTrackers is List) {
    for (final item in rawTrackers) {
      final t = item.toString().trim();
      if (t.isNotEmpty) trackers.add(t);
    }
  }
  int? fileIndex;
  final rawFileIdx = stream['fileIdx'] ?? stream['file_idx'] ?? stream['fileIndex'];
  if (rawFileIdx is num) {
    fileIndex = rawFileIdx.toInt();
  } else {
    fileIndex = int.tryParse(rawFileIdx?.toString() ?? '');
  }
  return StreamSource(
    url: isTorrent ? 'torrent:$infoHash' : url,
    type: isHls ? 'hls' : 'mp4',
    streamType: isHls ? 'hls' : 'mp4',
    quality: chosen != null ? '${chosen}p' : 'auto',
    height: chosen,
    headers: headers,
    requiresHeaders: headers.isNotEmpty,
    serverName: addonLabel,
    label: name.isNotEmpty ? name : (title.isNotEmpty ? title : null),
    torrentInfoHash: isTorrent ? infoHash : null,
    torrentTrackers: isTorrent ? trackers : const <String>[],
    torrentFileIndex: isTorrent ? fileIndex : null,
    torrentFileName: isTorrent ? (filename.isNotEmpty ? filename : null) : null,
  );
}

List<StreamSource> mapStremioStreams(
  List<Map<String, dynamic>> streams, {
  required String addonLabel,
  bool allowOutOfRange = false,
}) {
  final out = <StreamSource>[];
  final seen = <String>{};
  for (final stream in streams) {
    final mapped = mapStremioStream(
      stream,
      addonLabel: addonLabel,
      allowOutOfRange: allowOutOfRange,
    );
    if (mapped == null) continue;
    if (seen.add(mapped.url)) out.add(mapped);
  }
  return out;
}

/// Stremio add-on operations normalized to Vesper's models.
///
/// Home rows are built only for Home-capable sources, in the fixed role order,
/// with a per-request timeout and per-row error isolation. Stream resolution
/// filters 480p–1080p by default and forwards proxy headers.
class StremioService {
  StremioService({StremioAddonClient? client})
      : client = client ?? StremioAddonClient();

  final StremioAddonClient client;

  static const Duration requestTimeout = Duration(seconds: 9);
  static const int maxCatalogRowsPerSource = 2;
  static const int maxItemsPerRow = 20;
  static const Set<String> _videoTypes = <String>{'movie', 'series', 'anime'};

  final Map<String, StremioManifest> _manifests = <String, StremioManifest>{};

  StremioManifest? cachedManifest(StremioAddonSource source) =>
      _manifests[source.baseUrl];

  void clearManifestCache() => _manifests.clear();

  /// Fetches and caches the manifest, or returns null when unreachable.
  Future<StremioManifest?> tryManifest(
    StremioAddonSource source, {
    bool refresh = false,
  }) async {
    if (!source.hasUrl) return null;
    final key = source.baseUrl;
    if (!refresh) {
      final hit = _manifests[key];
      if (hit != null) return hit;
    }
    try {
      final manifest = await client.fetchManifest(key).timeout(requestTimeout);
      _manifests[key] = manifest;
      return manifest;
    } on Object {
      return null;
    }
  }

  /// Quality range label shown next to the source name.
  String qualityRangeFor(StremioAddonSource source) {
    if (source.qualityRange.trim().isNotEmpty) {
      return source.qualityRange.trim();
    }
    final manifest = _manifests[source.baseUrl];
    return manifest?.qualityRange ?? kDefaultQualityRangeLabel;
  }

  /// `TorrentClaw 480p-1080p`.
  String labelFor(StremioAddonSource source, {StremioManifest? manifest}) {
    final range = source.qualityRange.trim().isNotEmpty
        ? source.qualityRange.trim()
        : (manifest?.qualityRange ?? qualityRangeFor(source));
    final name = source.name.trim().isNotEmpty
        ? source.name.trim()
        : (manifest?.name.trim() ?? '');
    return addonDisplayLabel(name, range);
  }

  List<StremioAddonSource> _homeOrder(List<StremioAddonSource> sources) {
    final indexed = <(int, StremioAddonSource)>[];
    for (var i = 0; i < sources.length; i++) {
      final s = sources[i];
      if (!s.isActive || !s.isHomeRole) continue;
      indexed.add((i, s));
    }
    indexed.sort((a, b) {
      final pa = StremioRoles.priority[a.$2.role] ?? 99;
      final pb = StremioRoles.priority[b.$2.role] ?? 99;
      if (pa != pb) return pa.compareTo(pb);
      return a.$1.compareTo(b.$1);
    });
    return indexed.map((e) => e.$2).toList(growable: false);
  }

  /// Builds Home rows from every Home-capable source, primary first.
  ///
  /// Empty catalogs, search-only catalogs, `showInHome: false` catalogs and
  /// catalogs with a required extra parameter lacking a default are skipped.
  /// A dead or slow source contributes no rows and never blanks the others.
  Future<List<HomeSection>> loadHomeSections(
    List<StremioAddonSource> sources, {
    int maxRows = 8,
  }) async {
    final ordered = _homeOrder(sources);
    if (ordered.isEmpty) return const <HomeSection>[];
    // Sources run in parallel and each gets one overall deadline, so several
    // dead add-ons cost about one timeout instead of one timeout per source.
    final perSource = await Future.wait(ordered.map((source) async {
      try {
        return await _rowsForSource(source)
            .timeout(const Duration(seconds: 12));
      } on Object {
        return const <HomeSection>[];
      }
    }));
    final out = <HomeSection>[];
    for (final rows in perSource) {
      for (final row in rows) {
        if (out.length >= maxRows) break;
        out.add(row);
      }
    }
    return List<HomeSection>.unmodifiable(out);
  }

  Future<List<HomeSection>> _rowsForSource(StremioAddonSource source) async {
    final manifest = await tryManifest(source);
    if (manifest == null) return const <HomeSection>[];
    final label = source.name.trim().isNotEmpty
        ? source.name.trim()
        : labelFor(source, manifest: manifest);
    final catalogs = manifest.catalogs
        .where((c) => c.supportsHome && _videoTypes.contains(c.type))
        .take(maxCatalogRowsPerSource)
        .toList(growable: false);
    if (catalogs.isEmpty) return const <HomeSection>[];
    final rows = await Future.wait(catalogs.map((catalog) async {
      try {
        final items =
            await _rowItems(source, manifest, catalog).timeout(requestTimeout);
        if (items.isEmpty) return null;
        return HomeSection(
          title: '$label · ${catalog.name}',
          items: items.take(maxItemsPerRow).toList(growable: false),
        );
      } on Object {
        return null;
      }
    }));
    return List<HomeSection>.unmodifiable(rows.whereType<HomeSection>());
  }

  Future<List<HomeSection>> homeSectionsForAddon(
    StremioAddonSource source, {
    int maxRows = 4,
  }) async {
    if (!source.isActive) return const <HomeSection>[];
    try {
      final rows =
          await _rowsForSource(source).timeout(const Duration(seconds: 12));
      return List<HomeSection>.unmodifiable(rows.take(maxRows));
    } on Object {
      return const <HomeSection>[];
    }
  }

  Future<List<ContentItem>> _rowItems(
    StremioAddonSource source,
    StremioManifest manifest,
    StremioCatalog catalog,
  ) async {
    final metas = await client.fetchCatalog(
      baseUrl: source.baseUrl,
      type: catalog.type,
      catalogId: catalog.id,
      extra: catalog.defaultExtra,
    );
    final out = <ContentItem>[];
    final seen = <String>{};
    for (final meta in metas) {
      final item = contentItemFromMeta(source, catalog.type, meta);
      if (item == null) continue;
      if (seen.add(item.id)) out.add(item);
    }
    return out;
  }

  ContentItem? contentItemFromMeta(
    StremioAddonSource source,
    String fallbackType,
    Map<String, dynamic> meta,
  ) {
    final itemId = (meta['id'] ?? '').toString().trim();
    if (itemId.isEmpty) return null;
    final type = (meta['type'] ?? fallbackType).toString().trim().toLowerCase();
    final title = (meta['name'] ?? meta['title'] ?? itemId).toString().trim();
    if (title.isEmpty) return null;
    final poster = _absolute(source.baseUrl, meta['poster'] ?? meta['thumbnail']);
    final backdrop = _absolute(
      source.baseUrl,
      meta['background'] ?? meta['backdrop'] ?? meta['poster'],
    );
    final genres = meta['genres'] is List
        ? (meta['genres'] as List)
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false)
        : const <String>[];
    final rating = _doubleOrNull(meta['imdbRating'] ?? meta['rating']);
    final year = _yearFrom(meta['releaseInfo'] ?? meta['year']);
    return ContentItem(
      id: StremioRef.encode(
        addonId: source.id,
        type: type.isEmpty ? fallbackType : type,
        itemId: itemId,
      ),
      title: title,
      type: (type == 'anime') ? 'anime' : (type == 'series' ? 'series' : 'movie'),
      poster: poster,
      backdrop: backdrop,
      genres: genres,
      rating: rating,
      year: year,
      subtitle: meta['releaseInfo']?.toString(),
    );
  }

  MediaItem mediaItemFromMeta(
    StremioAddonSource source,
    String fallbackType,
    Map<String, dynamic> meta,
  ) {
    final content = contentItemFromMeta(source, fallbackType, meta);
    final itemId = (meta['id'] ?? '').toString().trim();
    final type = (meta['type'] ?? fallbackType).toString().trim().toLowerCase();
    final title = (meta['name'] ?? meta['title'] ?? itemId).toString().trim();
    final composite = content?.id ??
        StremioRef.encode(
          addonId: source.id,
          type: type.isEmpty ? fallbackType : type,
          itemId: itemId,
        );
    return MediaItem(
      id: composite,
      title: title.isEmpty ? itemId : title,
      subtitle: content?.subtitle ?? meta['releaseInfo']?.toString(),
      poster: content?.poster,
      payload: <String, dynamic>{
        ...meta,
        'id': composite,
        'href': composite,
        'type': type.isEmpty ? fallbackType : type,
        'title': title.isEmpty ? itemId : title,
        'section': meta['name'] ?? meta['title'] ?? '',
      },
    );
  }

  /// Searches the add-on's search-capable catalogs.
  Future<List<MediaItem>> search({
    required StremioAddonSource source,
    required String query,
    int limit = 30,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || !source.hasUrl) return const <MediaItem>[];
    final manifest = await tryManifest(source);
    if (manifest == null) return const <MediaItem>[];
    final catalogs = manifest.catalogs
        .where((c) =>
            c.supportsSearch &&
            _videoTypes.contains(c.type) &&
            catalogSearchAllowed(c))
        .take(3)
        .toList(growable: false);
    final out = <MediaItem>[];
    final seen = <String>{};
    for (final catalog in catalogs) {
      try {
        final metas = await client
            .searchCatalog(
              baseUrl: source.baseUrl,
              type: catalog.type,
              catalogId: catalog.id,
              query: trimmed,
              extra: catalog.defaultExtra,
            )
            .timeout(requestTimeout);
        for (final meta in metas) {
          final item = mediaItemFromMeta(source, catalog.type, meta);
          if (seen.add(item.id)) out.add(item);
          if (out.length >= limit) return out;
        }
      } on Object {
        // One failing catalog must not hide the others.
      }
    }
    return out;
  }

  /// Fetches `/meta/{type}/{id}.json` and maps it to a [MediaDetail].
  Future<MediaDetail> detail({
    required StremioAddonSource source,
    required MediaItem item,
  }) async {
    final ref = StremioRef.decode(item.id);
    if (ref == null || !source.hasUrl) return MediaDetail(item: item);
    Map<String, dynamic>? meta;
    try {
      meta = await client
          .fetchMeta(
            baseUrl: source.baseUrl,
            type: ref.type,
            id: ref.itemId,
          )
          .timeout(requestTimeout);
    } on Object {
      meta = null;
    }
    if (meta == null) return MediaDetail(item: item);
    final episodes = <Episode>[];
    if (ref.type != 'movie') {
      final videos = meta['videos'];
      if (videos is List) {
        for (final raw in videos.whereType<Map>()) {
          final v = Map<String, dynamic>.from(raw);
          final id = (v['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final season =
              (v['season'] as num?)?.toInt() ?? int.tryParse('${v['season'] ?? ''}') ?? 1;
          final number =
              (v['episode'] as num?)?.toInt() ?? int.tryParse('${v['episode'] ?? ''}') ?? 0;
          final title = (v['title'] ?? v['name'] ?? (number > 0 ? 'Episode $number' : id))
              .toString()
              .trim();
          episodes.add(Episode(
            id: id,
            title: title.isEmpty ? id : title,
            number: number,
            season: season,
            overview: v['overview']?.toString(),
            thumbnail: _absolute(source.baseUrl, v['thumbnail']),
          ));
        }
      }
      episodes.sort((a, b) {
        final bySeason = a.season.compareTo(b.season);
        if (bySeason != 0) return bySeason;
        return a.number.compareTo(b.number);
      });
    }
    final rawTitle = (meta['name'] ?? meta['title'] ?? item.title).toString().trim();
    final mappedItem = MediaItem(
      id: item.id,
      title: rawTitle.isEmpty ? item.title : rawTitle,
      subtitle: meta['releaseInfo']?.toString() ?? item.subtitle,
      poster: _absolute(source.baseUrl, meta['poster'] ?? meta['thumbnail']) ?? item.poster,
      payload: <String, dynamic>{
        ...item.payload,
        ...meta,
        'id': item.id,
        'href': item.id,
        'title': rawTitle.isEmpty ? item.title : rawTitle,
      },
    );
    return MediaDetail(
      item: mappedItem,
      overview: meta['description']?.toString(),
      backdrop: _absolute(
        source.baseUrl,
        meta['background'] ?? meta['backdrop'] ?? meta['poster'],
      ),
      year: _yearFrom(meta['releaseInfo'] ?? meta['year']),
      episodes: List<Episode>.unmodifiable(episodes),
    );
  }

  /// Resolves streams from the item's own add-on plus every enabled stream
  /// add-on. Each add-on has its own timeout; a refusal is isolated.
  Future<List<StreamSource>> sourcesForItem({
    required StremioAddonSource addon,
    required String type,
    required String id,
    bool allowOutOfRange = false,
    List<StremioAddonSource> extraAddons = const <StremioAddonSource>[],
  }) async {
    final addons = <StremioAddonSource>[];
    final seenAddons = <String>{};
    void add(StremioAddonSource s) {
      if (!s.hasUrl) return;
      if (!seenAddons.add(s.id)) return;
      addons.add(s);
    }

    add(addon);
    for (final s in extraAddons) {
      add(s);
    }
    if (addons.isEmpty) return const <StreamSource>[];
    final results = await Future.wait(addons.map((s) async {
      final manifest = await tryManifest(s);
      if (manifest != null && !manifest.supportsResource('stream')) {
        return const <StreamSource>[];
      }
      final label = labelFor(s, manifest: manifest);
      try {
        final rows = await client
            .fetchStreams(baseUrl: s.baseUrl, type: type, id: id)
            .timeout(requestTimeout);
        return mapStremioStreams(
          rows,
          addonLabel: label,
          allowOutOfRange: allowOutOfRange,
        );
      } on Object {
        return const <StreamSource>[];
      }
    }));
    final out = <StreamSource>[];
    final seenUrls = <String>{};
    for (final list in results) {
      for (final source in list) {
        if (seenUrls.add(source.url)) out.add(source);
      }
    }
    return List<StreamSource>.unmodifiable(out);
  }

  String? _absolute(String baseUrl, Object? value) {
    final raw = value?.toString().trim() ?? '';
    if (raw.isEmpty) return null;
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    if (raw.startsWith('//')) return 'https:$raw';
    try {
      return Uri.parse('$baseUrl/').resolve(raw).toString();
    } on Object {
      return raw;
    }
  }

  double? _doubleOrNull(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  int? _yearFrom(Object? value) {
    if (value is num) return value.toInt();
    final match = RegExp(r'(19|20)\d{2}').firstMatch(value?.toString() ?? '');
    if (match == null) return null;
    return int.tryParse(match.group(0)!);
  }
}

/// A search catalog must expose a `search` extra and must not require another
/// extra parameter with no default.
bool catalogSearchAllowed(StremioCatalog catalog) {
  if (!catalog.supportsSearch) return false;
  for (final e in catalog.extra) {
    if (e.name.toLowerCase() == 'search') continue;
    if (e.isRequired && e.defaultValue.trim().isEmpty) return false;
  }
  return true;
}
