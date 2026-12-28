import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/plugin/stremio_addon.dart';
import 'package:vesper_player/core/plugin/stremio_quality.dart';

void main() {
  test('default hierarchy follows the fixed priority order', () {
    final sources = defaultStremioSources();
    expect(
      sources.map((s) => s.id).toList(),
      <String>[
        'torrentclaw',
        'cinetorrent',
        'micoleao',
        'streamingcatalogs',
        'tmdb',
        'plaviohd',
        'moviezz',
        'yastream',
        'notorrent',
        'webstreamrmbg',
        'superflix',
        'penguplay',
        'flixstreams',
        'customdirecthttp',
      ],
    );
    final primary = sources
        .where((s) => s.role == StremioRoles.primaryHome)
        .map((s) => s.name)
        .toList();
    expect(primary, <String>['TorrentClaw', 'CineTorrent', 'Mico Leao Dublado']);
    final secondary = sources
        .where((s) => s.role == StremioRoles.secondaryHome)
        .toList();
    expect(secondary.map((s) => s.name), <String>['Streaming Catalogs', 'TMDB']);
    expect(
      secondary.first.url,
      'https://7a82163c306e-stremio-netflix-catalog-addon.baby-beamup.club/manifest.json',
    );
    final directHttp = sources
        .where((s) => s.role == StremioRoles.directHttp)
        .map((s) => s.name)
        .toList();
    expect(
      directHttp,
      contains('PlavioHD'),
    );
    expect(primary.every((n) => n.isNotEmpty), isTrue);
    expect(
      sources.firstWhere((s) => s.id == 'torrentclaw').url,
      'https://torrentclaw.com/api/stremio/manifest.json',
    );
    final custom = sources.firstWhere((s) => s.id == 'customdirecthttp');
    expect(custom.role, StremioRoles.directHttp);
    expect(custom.enabled, isFalse);
    expect(sources.any((s) => s.id == 'plaviohd'), isTrue);
  });

  test('source label shows the quality range before opening', () {
    final source = defaultStremioSources().first;
    expect(source.name, 'TorrentClaw');
    expect(
      addonDisplayLabel(source.name, kDefaultQualityRangeLabel),
      'TorrentClaw 480p-1080p',
    );
  });

  test('encode/decode keeps builtins and adds custom slots', () {
    final encoded = jsonEncode(<Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'torrentclaw',
        'name': 'TorrentClaw',
        'url': 'https://tc.example/manifest.json',
        'role': StremioRoles.primaryHome,
        'enabled': true,
      },
      <String, dynamic>{
        'id': 'custom_1',
        'name': 'My HTTP',
        'url': 'https://http.example/manifest.json',
        'role': StremioRoles.directHttp,
        'enabled': true,
      },
    ]);
    final decoded = decodeStremioSources(encoded);
    expect(decoded.first.id, 'torrentclaw');
    expect(decoded.first.url, 'https://tc.example/manifest.json');
    expect(decoded.first.builtin, isTrue);
    expect(decoded.any((s) => s.id == 'cinetorrent'), isTrue);
    final custom = decoded.firstWhere((s) => s.id == 'custom_1');
    expect(custom.role, StremioRoles.directHttp);
    expect(custom.builtin, isFalse);

    expect(decodeStremioSources('not json').length, defaultStremioSources().length);
  });

  test('home sources are ordered primary then secondary and secondary can hide', () {
    final sources = <StremioAddonSource>[
      const StremioAddonSource(
        id: 'tmdb',
        name: 'TMDB',
        url: 'https://tmdb.example/manifest.json',
        role: StremioRoles.secondaryHome,
      ),
      const StremioAddonSource(
        id: 'cinetorrent',
        name: 'CineTorrent',
        url: 'https://cine.example/manifest.json',
        role: StremioRoles.primaryHome,
      ),
      const StremioAddonSource(
        id: 'torrentclaw',
        name: 'TorrentClaw',
        url: 'https://tc.example/manifest.json',
        role: StremioRoles.primaryHome,
      ),
      const StremioAddonSource(
        id: 'aiostreams',
        name: 'AIOStreams',
        url: 'https://aio.example/manifest.json',
        role: StremioRoles.streamOnly,
      ),
      const StremioAddonSource(
        id: 'blank',
        name: 'Blank',
        role: StremioRoles.primaryHome,
      ),
    ];
    final ordered = orderedStremioHomeSources(sources);
    expect(ordered.map((s) => s.id).toList(), <String>[
      'cinetorrent',
      'torrentclaw',
      'tmdb',
    ]);
    final noSecondary = orderedStremioHomeSources(
      sources,
      showSecondaryHome: false,
    );
    expect(noSecondary.map((s) => s.id).toList(), <String>[
      'cinetorrent',
      'torrentclaw',
    ]);
    expect(
      orderedStremioStreamSources(sources).map((s) => s.id).toList(),
      <String>['aiostreams'],
    );
  });

  test('manifest catalog filter skips search-only, required-extra and hidden', () {
    final manifest = StremioManifest.fromJson(
      jsonDecode(
        File('test/fixtures/stremio/streaming_manifest.json').readAsStringSync(),
      ) as Map<String, dynamic>,
    );
    final home = manifest.catalogs.where((c) => c.supportsHome).toList();
    expect(home.map((c) => c.id).toList(), <String>['netflix', 'genre-default']);
    expect(home.last.defaultExtra, <String, String>{'genre': 'Action'});
    expect(
      manifest.catalogs.firstWhere((c) => c.id == 'search').supportsSearch,
      isTrue,
    );
  });

  test('sample repository.json and catalogue.json keep the exact order', () {
    final repo = jsonDecode(File('docs/stremio/repository.json').readAsStringSync())
        as Map<String, dynamic>;
    final repoIds = (repo['stremioAddons'] as List)
        .map((e) => (e as Map)['id'].toString())
        .toList();
    final defaults = defaultStremioSources();
    expect(repoIds, defaults.map((s) => s.id).toList());
    final roles = (repo['stremioAddons'] as List)
        .map((e) => (e as Map)['role'].toString())
        .toList();
    expect(roles, defaults.map((s) => s.role).toList());

    final cat = jsonDecode(File('docs/stremio/catalogue.json').readAsStringSync())
        as Map<String, dynamic>;
    final catIds = (cat['stremioAddons'] as List)
        .map((e) => (e as Map)['id'].toString())
        .toList();
    expect(catIds, defaults.map((s) => s.id).toList());

    final priority = jsonDecode(
      File('docs/stremio/priority-sources.json').readAsStringSync(),
    ) as List;
    expect(
      priority.map((e) => (e as Map)['id'].toString()).toList(),
      defaults.map((s) => s.id).toList(),
    );
  });
}
