import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/header_ladder.dart';
import 'package:vesper_player/core/plugin/stremio_addon.dart';
import 'package:vesper_player/core/plugin/stremio_client.dart';
import 'package:vesper_player/core/plugin/stremio_quality.dart';
import 'package:vesper_player/core/plugin/stremio_service.dart';

Map<String, dynamic> _fixtureMap(String name) => jsonDecode(
      File('test/fixtures/stremio/$name').readAsStringSync(),
    ) as Map<String, dynamic>;

List<Map<String, dynamic>> _fixtureMetas(String name) =>
    (_fixtureMap(name)['metas'] as List)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);

class _FakeStremioClient extends StremioAddonClient {
  final Map<String, Map<String, dynamic>> manifests =
      <String, Map<String, dynamic>>{};
  final Map<String, List<Map<String, dynamic>>> catalogs =
      <String, List<Map<String, dynamic>>>{};
  final Map<String, Map<String, String>> catalogExtras =
      <String, Map<String, String>>{};
  final Map<String, List<Map<String, dynamic>>> streams =
      <String, List<Map<String, dynamic>>>{};
  final Map<String, Map<String, dynamic>> metas =
      <String, Map<String, dynamic>>{};
  final Set<String> failingManifests = <String>{};
  final Set<String> failingCatalogs = <String>{};
  final Set<String> failingStreamAddons = <String>{};
  final List<String> fetchedCatalogs = <String>[];

  @override
  Future<StremioManifest> fetchManifest(String urlOrBase) async {
    final base = normalizeAddonBaseUrl(urlOrBase);
    if (failingManifests.contains(base)) {
      throw StremioException('Add-on unreachable');
    }
    final raw = manifests[base];
    if (raw == null) throw StremioException('No manifest for $base');
    return StremioManifest.fromJson(raw);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchCatalog({
    required String baseUrl,
    required String type,
    required String catalogId,
    Map<String, String> extra = const <String, String>{},
  }) async {
    final base = normalizeAddonBaseUrl(baseUrl);
    final key = '$base|$type|$catalogId';
    fetchedCatalogs.add(key);
    catalogExtras[key] = Map<String, String>.from(extra);
    if (failingCatalogs.contains(key)) {
      throw StremioException('Catalog failed');
    }
    return catalogs[key] ?? const <Map<String, dynamic>>[];
  }

  @override
  Future<List<Map<String, dynamic>>> searchCatalog({
    required String baseUrl,
    required String type,
    required String catalogId,
    required String query,
    Map<String, String> extra = const <String, String>{},
  }) =>
      fetchCatalog(
        baseUrl: baseUrl,
        type: type,
        catalogId: catalogId,
        extra: <String, String>{...extra, 'search': query},
      );

  @override
  Future<List<Map<String, dynamic>>> fetchStreams({
    required String baseUrl,
    required String type,
    required String id,
  }) async {
    final base = normalizeAddonBaseUrl(baseUrl);
    if (failingStreamAddons.contains(base)) {
      throw StremioException('Stream add-on failed');
    }
    return streams['$base|$type|$id'] ?? const <Map<String, dynamic>>[];
  }

  @override
  Future<Map<String, dynamic>?> fetchMeta({
    required String baseUrl,
    required String type,
    required String id,
  }) async =>
      metas['${normalizeAddonBaseUrl(baseUrl)}|$type|$id'];
}

void main() {
  const tcUrl = 'https://tc.example/manifest.json';
  const streamingUrl = 'https://streaming.example/manifest.json';
  const tc = StremioAddonSource(
    id: 'torrentclaw',
    name: 'TorrentClaw',
    url: tcUrl,
    role: StremioRoles.primaryHome,
  );
  const streaming = StremioAddonSource(
    id: 'streamingcatalogs',
    name: 'Streaming Catalogs',
    url: streamingUrl,
    role: StremioRoles.secondaryHome,
  );

  late _FakeStremioClient fake;
  late StremioService service;

  setUp(() {
    fake = _FakeStremioClient();
    service = StremioService(client: fake);
    fake.manifests['https://tc.example'] =
        _fixtureMap('torrentclaw_manifest.json');
    fake.manifests['https://streaming.example'] =
        _fixtureMap('streaming_manifest.json');
    fake.catalogs['https://tc.example|movie|trending'] =
        _fixtureMetas('catalog_trending.json');
    fake.catalogs['https://tc.example|series|series-popular'] =
        const <Map<String, dynamic>>[];
    fake.catalogs['https://streaming.example|series|netflix'] =
        _fixtureMetas('catalog_netflix.json');
    fake.catalogs['https://streaming.example|movie|genre-default'] =
        _fixtureMetas('catalog_trending.json');
  });

  test('Home rows follow source priority, skip empty and filtered catalogs', () async {
    final rows = await service.loadHomeSections(<StremioAddonSource>[
      streaming,
      tc,
    ]);
    expect(rows.length, 3);
    expect(rows.first.title, contains('TorrentClaw'));
    expect(rows.first.title, contains('480p-1080p'));
    expect(rows.first.title, contains('Trending'));
    expect(rows.first.items.first.title, 'The Shawshank Redemption');
    expect(rows.first.items.first.id, startsWith('stremio:torrentclaw|movie|'));
    expect(rows[1].title, contains('Streaming Catalogs'));
    expect(rows[1].title, contains('Netflix'));
    expect(rows.last.title, contains('Streaming Catalogs'));
    expect(rows.last.title, contains('Action'));

    // Empty catalog produced no row.
    expect(fake.fetchedCatalogs,
        contains('https://tc.example|series|series-popular'));
    // Search-only, hidden and required-extra catalogs never drew a row.
    expect(fake.fetchedCatalogs,
        isNot(contains('https://streaming.example|movie|hidden-row')));
    expect(fake.fetchedCatalogs,
        isNot(contains('https://streaming.example|movie|genre-required')));
    expect(fake.fetchedCatalogs,
        isNot(contains('https://streaming.example|series|search')));
    expect(fake.fetchedCatalogs,
        isNot(contains('https://tc.example|movie|search')));
    // Required extra with a default is sent.
    expect(
      fake.catalogExtras['https://streaming.example|movie|genre-default'],
      <String, String>{'genre': 'Action'},
    );
  });

  test('a dead source or failing row never blanks the other rows', () async {
    final dead = const StremioAddonSource(
      id: 'cinetorrent',
      name: 'CineTorrent',
      url: 'https://dead.example/manifest.json',
      role: StremioRoles.primaryHome,
    );
    fake.failingManifests.add('https://dead.example');
    fake.failingCatalogs.add('https://streaming.example|series|netflix');
    final rows = await service.loadHomeSections(<StremioAddonSource>[
      dead,
      streaming,
      tc,
    ]);
    // CineTorrent dead, Netflix row failed, but TMDB-like genre row and
    // TorrentClaw row remain.
    expect(rows.any((r) => r.title.contains('TorrentClaw')), isTrue);
    expect(rows.any((r) => r.title.contains('Netflix')), isFalse);
  });

  test('secondary Home rows can be hidden', () async {
    final rows = await service.loadHomeSections(<StremioAddonSource>[tc]);
    expect(rows.every((r) => r.title.contains('TorrentClaw')), isTrue);
  });

  test('stream mapping filters 480p-1080p and forwards proxy headers', () {
    final raw = (_fixtureMap('streams.json')['streams'] as List)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final filtered = mapStremioStreams(
      raw,
      addonLabel: 'TorrentClaw 480p-1080p',
    );
    expect(filtered.map((s) => s.quality).toList(), <String>['1080p', '480p', 'auto']);
    expect(filtered.first.type, 'hls');
    expect(filtered.first.serverName, 'TorrentClaw 480p-1080p');
    expect(filtered.first.height, 1080);
    final sd = filtered[1];
    expect(sd.type, 'mp4');
    expect(sd.height, 480);
    expect(sd.requiresHeaders, isTrue);
    expect(sd.headers['Referer'], 'https://torrentclaw.example.com/');
    expect(sd.headers['Origin'], 'https://torrentclaw.example.com');
    expect(sd.headers['User-Agent'], 'Stremio/5.0');

    final profiles = HeaderLadder.buildProfiles(
      pluginHeaders: sd.headers,
      requestUrl: sd.url,
    );
    expect(profiles.first['Referer'], 'https://torrentclaw.example.com/');
    expect(profiles.first['Origin'], 'https://torrentclaw.example.com');
    expect(profiles.first['User-Agent'], 'Stremio/5.0');

    final all = mapStremioStreams(
      raw,
      addonLabel: 'TorrentClaw 480p-1080p',
      allowOutOfRange: true,
    );
    expect(all.map((s) => s.quality).toList(),
        <String>['1080p', '480p', '360p', '2160p', 'auto']);
  });

  test('quality parsing reads name, title and description', () {
    expect(qualitiesInText('Movie 720p WEB-DL'), <int>{720});
    expect(qualitiesInText('FHD 1080p description'), <int>{1080});
    expect(bestHeightInText('HD 480p and 1080p'), 1080);
    expect(bestHeightInText('4K release'), 2160);
    expect(isQualityAllowed(360), isFalse);
    expect(isQualityAllowed(480), isTrue);
    expect(isQualityAllowed(1080), isTrue);
    expect(isQualityAllowed(2160), isFalse);
    expect(isQualityAllowed(2160, allowOutOfRange: true), isTrue);
    expect(qualitiesInText('HD-2'), isEmpty);

    final mapped = mapStremioStream(
      <String, dynamic>{
        'name': 'Server',
        'description': 'Stream in 360p',
        'url': 'https://cdn.example.com/a.mp4',
      },
      addonLabel: 'Comet 480p-1080p',
    );
    expect(mapped, isNull);

    final allowed = mapStremioStream(
      <String, dynamic>{
        'name': 'Server',
        'description': 'Stream in 720p',
        'url': 'https://cdn.example.com/a.mp4',
      },
      addonLabel: 'Comet 480p-1080p',
    );
    expect(allowed, isNotNull);
    expect(allowed!.quality, '720p');

    final unknown = mapStremioStream(
      <String, dynamic>{
        'name': 'Direct',
        'url': 'https://cdn.example.com/a.mp4',
      },
      addonLabel: 'Direct 480p-1080p',
    );
    expect(unknown, isNotNull);
    expect(unknown!.quality, 'auto');

    expect(
      addonQualityRange(<String, dynamic>{
        'name': 'X',
        'description': '480p to 1080p',
      }),
      '480p-1080p',
    );
    expect(addonQualityRange(<String, dynamic>{'name': 'X'}), '480p-1080p');
  });

  test('sourcesForItem merges stream add-ons, dedupes and isolates failures', () async {
    const mediaFusion = StremioAddonSource(
      id: 'mediafusion',
      name: 'MediaFusion',
      url: 'https://mf.example/manifest.json',
      role: StremioRoles.streamOnly,
    );
    const comet = StremioAddonSource(
      id: 'comet',
      name: 'Comet',
      url: 'https://comet.example/manifest.json',
      role: StremioRoles.streamOnly,
    );
    fake.manifests['https://mf.example'] = <String, dynamic>{
      'id': 'mf',
      'name': 'MediaFusion',
      'types': ['movie'],
      'resources': ['stream'],
      'catalogs': <dynamic>[],
    };
    fake.failingStreamAddons.add('https://comet.example');
    fake.streams['https://tc.example|movie|tt0111161'] =
        (_fixtureMap('streams.json')['streams'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
    fake.streams['https://mf.example|movie|tt0111161'] = <Map<String, dynamic>>[
      <String, dynamic>{
        'name': 'MediaFusion 720p',
        'title': '720p',
        'url': 'https://cdn.example.com/video/720/file.mp4',
      },
      <String, dynamic>{
        // Duplicate URL of TorrentClaw's 1080p stream must be dropped.
        'name': 'MediaFusion 1080p',
        'url': 'https://cdn.example.com/video/1080/index.m3u8',
      },
    ];

    final sources = await service.sourcesForItem(
      addon: tc,
      type: 'movie',
      id: 'tt0111161',
      extraAddons: <StremioAddonSource>[mediaFusion, comet],
    );
    expect(sources.map((s) => s.url).toList(), <String>[
      'https://cdn.example.com/video/1080/index.m3u8',
      'https://cdn.example.com/video/480/file.mp4',
      'torrent:abc123',
      'https://cdn.example.com/video/720/file.mp4',
    ]);
    expect(sources[3].serverName, contains('MediaFusion'));
    expect(sources[3].quality, '720p');
  });

  test('meta, detail episodes and search map to Vesper models', () async {
    fake.metas['https://streaming.example|series|tt0903747'] =
        <String, dynamic>{
      'id': 'tt0903747',
      'type': 'series',
      'name': 'Breaking Bad',
      'description': 'A chemistry teacher turns to crime.',
      'releaseInfo': '2008-2013',
      'background': 'https://images.example.com/bb-bg.jpg',
      'videos': <dynamic>[
        <String, dynamic>{
          'id': 'tt0903747:1:2',
          'title': 'Cat in the Bag',
          'season': 1,
          'episode': 2,
        },
        <String, dynamic>{
          'id': 'tt0903747:1:1',
          'title': 'Pilot',
          'season': 1,
          'episode': 1,
        },
      ],
    };
    final meta = _fixtureMap('catalog_netflix.json');
    final item = service.mediaItemFromMeta(
      streaming,
      'series',
      Map<String, dynamic>.from((meta['metas'] as List).first as Map),
    );
    expect(item.id, 'stremio:streamingcatalogs|series|tt0903747');
    final ref = StremioRef.decode(item.id)!;
    expect(ref.addonId, 'streamingcatalogs');
    expect(ref.type, 'series');
    expect(ref.itemId, 'tt0903747');

    final detail = await service.detail(source: streaming, item: item);
    expect(detail.overview, 'A chemistry teacher turns to crime.');
    expect(detail.year, 2008);
    expect(detail.episodes.map((e) => e.number).toList(), <int>[1, 2]);
    expect(detail.episodes.first.id, 'tt0903747:1:1');
  });

  test('search runs only search-capable catalogs with defaults', () async {
    fake.catalogs['https://streaming.example|series|search'] =
        _fixtureMetas('catalog_netflix.json');
    final results = await service.search(source: streaming, query: 'breaking');
    expect(results, isNotEmpty);
    expect(results.first.title, 'Breaking Bad');
    expect(results.first.id, startsWith('stremio:streamingcatalogs|series|'));
    expect(
      fake.catalogExtras['https://streaming.example|series|search']?['search'],
      'breaking',
    );
  });
}
