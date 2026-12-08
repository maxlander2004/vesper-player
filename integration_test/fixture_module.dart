import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' show deleteDatabase, getDatabasesPath;

import 'package:vesper_player/core/catalogue/catalogue_client.dart';
import 'package:vesper_player/core/db/app_database.dart';
import 'package:vesper_player/core/models.dart';

/// A tiny Contract V4 module that answers from memory.
///
/// The smoke test installs this instead of a catalogue module so the run never
/// depends on the network or on a third party's HTML: what is under test is the
/// host (WebView bridge, Home row, search, download queue), not a scraper.
const String fixtureModuleId = 'fixture-module';
const String fixtureModuleName = 'Fixture Module';
const String fixtureSectionTitle = 'Fixture Picks';
const String fixtureHomeItem = 'Fixture Movie One';
const String fixtureSearchItem = 'Fixture Search Result';

const String _fixtureIndexJs = r'''
// Fixture module for integration_test/smoke_test.dart.
var ITEMS = [
  { href: '/fixture/one', title: 'Fixture Movie One', type: 'movie', year: 2024 },
  { href: '/fixture/two', title: 'Fixture Movie Two', type: 'movie', year: 2023 }
];

globalThis.discoveryHome = function () {
  return { sections: [{ title: 'Fixture Picks', items: ITEMS }] };
};

globalThis.searchResults = function (query, page) {
  return [
    { href: '/fixture/result', title: 'Fixture Search Result', type: 'movie', year: 2024 }
  ];
};

globalThis.extractDetails = function (href) {
  return { title: 'Fixture Movie One', description: 'Fixture description', image: '' };
};

globalThis.extractEpisodes = function (href) {
  return [];
};

globalThis.extractStreamUrl = function (href) {
  return { servers: [{ name: 'fixture', url: 'https://example.invalid/fixture.mp4' }] };
};
''';

/// A catalogue client that answers without a network round trip, so
/// [AppState.init] does not wait on GitHub in the test.
class FixtureCatalogueClient extends CatalogueClient {
  @override
  Future<CatalogueSnapshot> load(
    String repositoryUrl, {
    String sourceUrl = '',
    String sourceName = '',
    bool sourceIsPrimary = false,
  }) async {
    return CatalogueSnapshot(
      repositoryUrl: repositoryUrl,
      repository: const RepositoryIndex(
        schemaVersion: 1,
        repositoryId: 'fixture',
        name: 'Fixture Repository',
        enabled: true,
        modules: <ModuleRelease>[],
      ),
    );
  }
}

/// Wipes the database, preferences and any leftover downloads so every run
/// starts from the same state (a rerun on a developer's emulator included).
Future<void> resetAppState() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.clear();
  final dbPath = p.join(await getDatabasesPath(), 'synthetiq.db');
  await deleteDatabase(dbPath);
  final documents = await getApplicationDocumentsDirectory();
  final downloads = Directory(p.join(documents.path, 'downloads'));
  if (await downloads.exists()) {
    try {
      await downloads.delete(recursive: true);
    } catch (_) {}
  }
}

/// Writes the fixture into the real modules directory and registers it, so the
/// app loads it exactly like an installed module.
Future<InstalledModule> installFixtureModule() async {
  final support = await getApplicationSupportDirectory();
  final dir = Directory(p.join(support.path, 'modules', fixtureModuleId, '1.0.0'));
  await dir.create(recursive: true);
  await File(p.join(dir.path, 'module.json')).writeAsString(
    const JsonEncoder.withIndent('  ').convert({
      'moduleId': fixtureModuleId,
      'name': fixtureModuleName,
      'version': '1.0.0',
      'contractVersion': kSupportedContractVersion,
      'moduleIdentityNumber': 1,
      'moduleFamilyId': fixtureModuleId,
      'moduleIdentity': fixtureModuleId,
      'releaseTrack': 'stable',
      'config': {
        'runtime': {'entry': 'index.js'},
      },
    }),
  );
  await File(p.join(dir.path, 'index.js')).writeAsString(_fixtureIndexJs);
  await File(p.join(dir.path, 'install.json')).writeAsString(
    jsonEncode({
      'moduleId': fixtureModuleId,
      'version': '1.0.0',
      'installedByAppVersion': 'smoke',
      'signatureVerified': false,
      'files': ['module.json', 'index.js'],
    }),
  );

  final module = InstalledModule(
    moduleId: fixtureModuleId,
    familyId: fixtureModuleId,
    name: fixtureModuleName,
    version: '1.0.0',
    category: 'Fixture',
    iconUrl: '',
    contentType: 'video',
    installPath: dir.path,
    sha256: null,
    enabled: true,
    pinned: false,
    installedAt: DateTime.now(),
  );
  await AppDatabase.instance.upsertModule(module);
  return module;
}
