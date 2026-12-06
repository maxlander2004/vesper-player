import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'catalogue/catalogue_client.dart';
import 'feature_flags.dart';
import 'catalogue/module_installer.dart';
import 'db/app_database.dart';
import 'downloads/download_service.dart';
import 'models.dart';
import 'module/module_runtime.dart';
import 'module/webview_runtime.dart';
import 'update/update_checker.dart';

/// The single mutable place in the app.
///
/// Screens read this through `provider` and call methods on it; nothing else
/// holds a reference to the database, the queue or the module runtime.
class AppState extends ChangeNotifier {
  AppState({
    CatalogueClient? catalogueClient,
    DownloadService? downloadService,
    ModuleInstaller? moduleInstaller,
  })  : catalogue = catalogueClient ?? CatalogueClient(),
        installer = moduleInstaller ?? ModuleInstaller() {
    downloads = downloadService ??
        DownloadService(sourceResolver: _resolveDownloadSource);
  }

  static const String _kRepositoryUrl = 'repositoryUrl';
  static const String _kUpdateUrl = 'updateUrl';
  static const String _kWifiOnly = 'wifiOnly';
  static const String _kAllowIncompatible = 'allowIncompatible';
  static const String _kDefaultQuality = 'defaultQuality';
  static const String _kDownloadDir = 'downloadDir';
  static const String _kDownloadConcurrency = 'downloadConcurrency';
  static const String _kDownloadDirChosen = 'downloadDirChosen';

  final AppDatabase db = AppDatabase.instance;
  final CatalogueClient catalogue;
  late final DownloadService downloads;
  final ModuleInstaller installer;

  CatalogueSnapshot? snapshot;
  List<InstalledModule> installed = const [];
  List<SavedItem> library = const [];
  List<DownloadEntry> downloadList = const [];
  List<ContinueWatchingEntry> continueWatchingList = const [];
  final Set<String> failedPlaybackHosts = <String>{};

  List<ContinueWatchingEntry> get continueWatching => continueWatchingList;
  Map<String, String> settings = const {};
  UpdateInfo? pendingUpdate;
  UpdateCheckResult? lastUpdateCheck;

  /// True once the first download list has been read, so the screen can show
  /// skeleton rows instead of an empty state while the queue loads.
  bool downloadsLoaded = false;

  bool loadingCatalogue = false;
  String? catalogueError;
  String appVersion = '0.1.0';

  ModuleRuntime? _runtime;
  InstalledModule? _runtimeModule;
  final Set<String> _installingModules = <String>{};

  /// One WebView runtime per loaded module. A single shared runtime used to be
  /// swapped on every call, so a parallel search across plugins disposed the
  /// other plugins' WebViews mid-request and only one plugin ever answered.
  final Map<String, ModuleRuntime> _runtimes = <String, ModuleRuntime>{};
  final Map<String, Future<ModuleRuntime>> _runtimeLoads =
      <String, Future<ModuleRuntime>>{};
  final List<String> _runtimeOrder = <String>[];
  final Set<String> _busyModules = <String>{};
  static const int _maxLiveRuntimes = 4;

  /// The most recently used module runtime, exposed so the UI can keep its
  /// WebView attached to the widget tree (an unattached WebView never runs JS).
  ModuleRuntime? get currentRuntime => _runtime;

  /// Every live module runtime, so the UI can attach all of their WebViews.
  List<ModuleRuntime> get liveRuntimes => List<ModuleRuntime>.unmodifiable(
        _runtimeOrder
            .map((id) => _runtimes[id])
            .whereType<ModuleRuntime>(),
      );
  StreamSubscription<void>? _downloadSubscription;

  String get repositoryUrl =>
      settings[_kRepositoryUrl] ?? CatalogueClient.defaultRepositoryUrl;
  String get updateUrl => settings[_kUpdateUrl] ?? UpdateChecker.defaultCheckUrl;
  bool get wifiOnly => settings[_kWifiOnly] == '1';
  bool get allowIncompatible => settings[_kAllowIncompatible] == '1';
  String get defaultQuality => settings[_kDefaultQuality] ?? '720';

  /// How many episodes/files download at the same time, chosen in
  /// Settings → Downloads. Clamped to 1–8 so a stale backup cannot break the
  /// queue.
  int get downloadConcurrency {
    final raw = int.tryParse(settings[_kDownloadConcurrency] ?? '');
    return (raw ?? 4)
        .clamp(
          DownloadService.minConcurrentDownloads,
          DownloadService.maxConcurrentLimit,
        )
        .toInt();
  }

  Future<void> setDownloadConcurrency(int value) async {
    final clamped = value
        .clamp(
          DownloadService.minConcurrentDownloads,
          DownloadService.maxConcurrentLimit,
        )
        .toInt();
    await setSetting(_kDownloadConcurrency, '$clamped');
    downloads.maxConcurrentDownloads = clamped;
  }

  /// The directory downloads are written to. Empty means "use the default
  /// app storage location".
  String get downloadDir => settings[_kDownloadDir] ?? '';
  bool get hasChosenDownloadDir => settings[_kDownloadDirChosen] == '1';

  /// Catalogue entries that can actually be browsed: a release joined to a
  /// presentation entry.
  List<CatalogueModule> get browseable =>
      snapshot?.modules.where((m) => m.entry != null).toList(growable: false) ??
      const [];

  List<InstalledModule> get enabledModules =>
      installed.where((m) => m.enabled).toList(growable: false);

  Set<String> get installedIds => installed.map((m) => m.moduleId).toSet();

  Future<void> init({String? version}) async {
    if (version != null) appVersion = version;
    settings = await db.allSettings();
    downloads.maxConcurrentDownloads = downloadConcurrency;
    installed = await db.installedModules();
    library = await db.savedItems();
    downloadList = await db.downloads();
    // Rescue partials from older builds: adopt the largest stray .part file.
    await downloads.migratePartFiles();
    // Recover rows left 'running' after a kill.
    for (final e in downloadList.where((d) => d.status == 'running')) {
      await db.updateDownload(e.copyWith(status: 'queued'));
    }
    downloadList = await db.downloads();
    downloadsLoaded = true;
    continueWatchingList = await db.continueWatching();
    _downloadSubscription = downloads.changes.listen((_) {
      unawaited(_reloadDownloads());
    });
    notifyListeners();
    await refreshCatalogue();
  }

  Future<void> refreshCatalogue() async {
    loadingCatalogue = true;
    catalogueError = null;
    notifyListeners();
    try {
      snapshot = await catalogue.load(repositoryUrl);
      catalogueError = null;
    } on Object catch (error) {
      catalogueError = 'Catalogue refresh failed; showing last successful '
          'catalogue. $error';
    } finally {
      loadingCatalogue = false;
      notifyListeners();
    }
  }

  Future<InstalledModule> installModule(CatalogueModule module) async {
    if (_installingModules.contains(module.moduleId)) {
      throw StateError('Installation already in progress for ${module.moduleId}.');
    }
    _installingModules.add(module.moduleId);
    try {
      final result = await installer.install(
        module,
        appVersion: appVersion,
        allowIncompatible: allowIncompatible,
      );
      await _disposeRuntimeFor(result.moduleId);
      installed = await db.installedModules();
      notifyListeners();
      return result;
    } finally {
      _installingModules.remove(module.moduleId);
    }
  }

  Future<void> uninstallModule(InstalledModule module) async {
    await _disposeRuntimeFor(module.moduleId);
    await installer.uninstall(module);
    installed = await db.installedModules();
    notifyListeners();
  }

  Future<void> setModuleEnabled(InstalledModule module, bool enabled) async {
    await db.setModuleEnabled(module.moduleId, enabled);
    installed = await db.installedModules();
    notifyListeners();
  }

  Future<void> setModulePinned(InstalledModule module, bool pinned) async {
    await (db.db).then((d) => d.update(
          'modules',
          {'pinned': pinned ? 1 : 0},
          where: 'module_id = ?',
          whereArgs: [module.moduleId],
        ));
    installed = await db.installedModules();
    notifyListeners();
  }

  /// Loads (or reuses) the runtime for a module: the WebView host that runs the
  /// module's `index.js`. Throws [ModuleRuntimeException] with a readable reason
  /// when the package is broken or has no script.
  Future<ModuleRuntime> runtimeFor(InstalledModule module) =>
      _runtimeFor(module);

  /// Runs [body] against this module's own runtime and marks it busy, so a
  /// parallel call for another plugin cannot evict it halfway through.
  Future<T> withRuntime<T>(
    InstalledModule module,
    Future<T> Function(ModuleRuntime runtime) body,
  ) async {
    final id = module.moduleId;
    _busyModules.add(id);
    try {
      final runtime = await _runtimeFor(module);
      return await body(runtime);
    } finally {
      _busyModules.remove(id);
    }
  }

  Future<ModuleRuntime> _runtimeFor(InstalledModule module) async {
    final id = module.moduleId;
    final existing = _runtimes[id];
    if (existing != null) {
      _touchRuntime(id);
      _runtime = existing;
      _runtimeModule = module;
      return existing;
    }
    final pending = _runtimeLoads[id];
    if (pending != null) return pending;
    final loading = _createRuntime(module);
    _runtimeLoads[id] = loading;
    try {
      return await loading;
    } finally {
      if (identical(_runtimeLoads[id], loading)) _runtimeLoads.remove(id);
    }
  }

  Future<ModuleRuntime> _createRuntime(InstalledModule module) async {
    final id = module.moduleId;
    await _makeRoomForRuntime();
    final runtime = ModuleWebViewRuntime();
    _runtimes[id] = runtime;
    _touchRuntime(id);
    // Expose the runtime (and its WebView controller) before loading so the
    // host widget mounts the WebView; otherwise the platform view is never
    // created and the module's JavaScript never runs.
    _runtime = runtime;
    _runtimeModule = module;
    notifyListeners();
    try {
      await WidgetsBinding.instance.endOfFrame;
      await runtime.load(module);
    } catch (error) {
      await runtime.dispose();
      if (identical(_runtimes[id], runtime)) _runtimes.remove(id);
      _runtimeOrder.remove(id);
      if (identical(_runtime, runtime)) {
        _runtime = null;
        _runtimeModule = null;
      }
      notifyListeners();
      rethrow;
    }
    notifyListeners();
    return runtime;
  }

  void _touchRuntime(String id) {
    _runtimeOrder.remove(id);
    _runtimeOrder.add(id);
  }

  /// Keeps at most [_maxLiveRuntimes] WebViews alive. WebViews are memory
  /// hungry, so the least recently used idle one is released for a new module.
  Future<void> _makeRoomForRuntime() async {
    while (_runtimes.length >= _maxLiveRuntimes) {
      String? victim;
      for (final id in _runtimeOrder) {
        if (!_busyModules.contains(id)) {
          victim = id;
          break;
        }
      }
      if (victim == null) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        continue;
      }
      final runtime = _runtimes.remove(victim);
      _runtimeOrder.remove(victim);
      if (identical(_runtime, runtime)) {
        _runtime = null;
        _runtimeModule = null;
      }
      await runtime?.dispose();
      notifyListeners();
      return;
    }
  }

  Future<void> _disposeRuntimeFor(String moduleId) async {
    final runtime = _runtimes.remove(moduleId);
    _runtimeOrder.remove(moduleId);
    _runtimeLoads.remove(moduleId);
    if (identical(_runtime, runtime)) {
      _runtime = null;
      _runtimeModule = null;
    }
    await runtime?.dispose();
  }

  Future<void> saveToLibrary({
    required String moduleId,
    required MediaItem item,
  }) async {
    await db.saveItem(
      key: '$moduleId:${item.id}',
      moduleId: moduleId,
      title: item.title,
      poster: item.poster,
      payload: jsonEncode(item.toJson()),
    );
    library = await db.savedItems();
    notifyListeners();
  }

  Future<void> removeFromLibrary(SavedItem item) async {
    await db.unsaveItem(item.key);
    library = await db.savedItems();
    notifyListeners();
  }

  bool isSaved(String moduleId, String itemId) =>
      library.any((e) => e.key == '$moduleId:$itemId');

  Future<int?> resumeFor(String moduleId, String itemId) =>
      db.resumePosition('$moduleId:$itemId');

  Future<void> saveProgress(
    String moduleId,
    String itemId,
    int positionMs,
    int durationMs, {
    String? episodeId,
    String? title,
    String? subtitle,
    String? poster,
    String? payload,
    String? episodeJson,
    int? season,
    int? episodeNumber,
    String? lastQuality,
    String? thumbUrl,
    String? audioLang,
    String? subtitleLang,
    bool completed = false,
  }) async {
    await db.saveProgress(
      '$moduleId:$itemId${episodeId == null ? '' : ':$episodeId'}',
      positionMs,
      durationMs,
      moduleId: moduleId,
      itemId: itemId,
      episodeId: episodeId,
      title: title,
      subtitle: subtitle,
      poster: poster,
      payload: payload,
      episodeJson: episodeJson,
      season: season,
      episodeNumber: episodeNumber,
      lastQuality: lastQuality,
      thumbUrl: thumbUrl,
      audioLang: audioLang,
      subtitleLang: subtitleLang,
      completed: completed,
    );
    // Refresh continue watching (throttled lightly by caller).
    continueWatchingList = await db.continueWatching();
    notifyListeners();
  }

  Future<void> queueDownload({
    required String moduleId,
    required String itemId,
    required String title,
    required StreamSource source,
    String? poster,
    String? payload,
    String? quality,
  }) async {
    final key = '$moduleId:$itemId';
    final existing = downloadList.where((e) => e.key == key).toList();
    final blocking = existing.where((e) =>
        e.status == 'queued' ||
        e.status == 'running' ||
        e.status == 'paused' ||
        e.status == 'done').toList();
    if (blocking.isNotEmpty) {
      throw StateError('Already in your downloads');
    }
    await downloads.enqueue(
      DownloadRequest(
        itemKey: key,
        moduleId: moduleId,
        title: title,
        source: source,
        directory: downloadDir,
        quality: quality ?? defaultQuality,
        wifiOnly: wifiOnly,
        poster: poster,
        payload: payload ?? '{}',
      ),
    );
    await _reloadDownloads();
  }

  Future<void> deleteDownload(DownloadEntry entry) async {
    await downloads.deleteDownload(entry);
    await _reloadDownloads();
  }

  Future<void> hideFromContinueWatching(String key) async {
    await db.hideFromContinueWatching(key);
    continueWatchingList = await db.continueWatching();
    notifyListeners();
  }

  Future<void> markWatched(String key) async {
    await db.markWatched(key);
    continueWatchingList = await db.continueWatching();
    notifyListeners();
  }

  Future<void> pauseDownload(DownloadEntry entry) async {
    final id = entry.id;
    if (id == null) return;
    await downloads.pause(id);
    await _reloadDownloads();
  }

  Future<void> resumeDownload(DownloadEntry entry) async {
    final id = entry.id;
    if (id == null) return;
    await downloads.resume(id);
    await _reloadDownloads();
  }

  /// Restarts a download from the beginning: deletes the partial file and
  /// resets the row's progress to zero.
  Future<void> restartDownload(DownloadEntry entry) async {
    final id = entry.id;
    if (id == null) return;
    // Delete any partial file for this job.
    try {
      final root = await downloads.downloadRoot();
      final folder = DownloadService.safeFolderName(entry.title);
      final dirPath = folder.isEmpty ? root.path : p.join(root.path, folder);
      final partFile =
          File(p.join(dirPath, '${DownloadService.stableJobHash(entry.key)}.part'));
      if (await partFile.exists()) await partFile.delete();
    } catch (_) {}
    await db.updateDownload(entry.copyWith(
      status: 'queued',
      bytesDone: 0,
      resumeSegment: 0,
      resumeOffset: 0,
      error: '',
      speedBps: 0,
    ));
    await _reloadDownloads();
    unawaited(downloads.resume(id));
  }

  void markPlaybackHostFailed(String url) {
    try {
      failedPlaybackHosts.add(Uri.parse(url).host);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> cancelDownload(DownloadEntry entry) async {
    final id = entry.id;
    if (id == null) return;
    downloads.cancel(id);
    await db.updateDownload(entry.copyWith(status: 'canceled', error: 'canceled'));
    await _reloadDownloads();
  }

  Future<void> pauseAllDownloads() async {
    await downloads.pauseAll();
    await _reloadDownloads();
  }

  Future<void> resumeAllDownloads() async {
    await downloads.resumeAll();
    await _reloadDownloads();
  }

  Future<void> cancelAllDownloads() async {
    await downloads.cancelAll();
    await _reloadDownloads();
  }

  Future<StreamSource?> _resolveDownloadSource(DownloadEntry entry) async {
    InstalledModule? module;
    for (final m in installed) {
      if (m.moduleId == entry.moduleId) {
        module = m;
        break;
      }
    }
    if (module == null) return null;
    if (entry.payload.trim().isEmpty || entry.payload.trim() == '{}') return null;
    try {
      final decoded = jsonDecode(entry.payload);
      if (decoded is! Map) return null;
      final item = MediaItem.fromJson(Map<String, dynamic>.from(decoded));
      final runtime = await runtimeFor(module);
      final parts = entry.key.split(':');
      final itemId = parts.length > 1 ? parts.sublist(1).join(':') : '';
      Episode? episode;
      if (itemId.contains(':')) {
        final idx = itemId.lastIndexOf(':');
        episode = Episode(id: itemId.substring(idx + 1), title: '');
      }
      final sources = await runtime.sources(item, episode: episode);
      if (sources.isEmpty) return null;
      var chosen = sources.first;
      for (final s in sources) {
        if (s.quality == entry.quality) {
          chosen = s;
          break;
        }
      }
      return chosen;
    } on Object {
      return null;
    }
  }

  Future<int> pruneDownloads() async {
    final removed = await downloads.pruneOrphans();
    await _reloadDownloads();
    return removed;
  }

  Future<int> mergeOldDownloads() async {
    final merged = await downloads.mergeOldDownloads();
    await _reloadDownloads();
    return merged;
  }

  Future<List<({String query, DateTime time, String? key})>> searchHistory() =>
      db.searchHistory();

  Future<List<SearchHistoryEntry>> searchHistoryEntries() =>
      db.searchHistoryEntries();

  /// Saving can be turned off in Settings; searching still works, it just
  /// leaves no trace.
  bool get saveSearchHistory => settings['search.history'] != '0';

  /// Grouped result blocks per plugin (default) versus one merged grid.
  bool get groupedSearchResults => settings['search.grouped'] != '0';

  /// The new search screen, unless this device turned it off.
  bool get searchV2 => kSearchV2 && settings['search.v2'] != '0';

  Future<void> addSearchHistory(String query, {String? cacheKey}) {
    if (!saveSearchHistory) return Future<void>.value();
    return db.addSearchHistory(query, cacheKey: cacheKey);
  }

  Future<void> deleteSearchHistory(String query) => db.deleteSearchHistory(query);

  Future<void> clearSearchHistory() => db.clearSearchHistory();

  Set<String> get selectedSearchPlugins {
    final raw = settings['search.selectedPlugins'];
    if (raw == null || raw.isEmpty) return <String>{};
    return raw.split(',').where((e) => e.isNotEmpty).toSet();
  }

  Set<String> get selectedSearchTypes {
    final raw = settings['search.selectedTypes'];
    if (raw == null || raw.isEmpty) return {'movie', 'series', 'anime'};
    return raw.split(',').where((e) => e.isNotEmpty).toSet();
  }

  Future<void> saveSearchSelection(Set<String> plugins, Set<String> types) async {
    await setSetting('search.selectedPlugins', plugins.join(','));
    await setSetting('search.selectedTypes', types.join(','));
  }

  /// The compact downloads layout, unless this device turned it off.
  bool get downloadsV2 => kDownloadsV2 && settings['downloads.v2'] != '0';

  /// Single-file downloads: every download becomes one playable file.
  bool get singleFileDownloads =>
      kSingleFileDownloads && settings['downloads.singleFile'] != '0';

  /// Multi-select on the Downloads screen.
  bool get downloadsMultiSelect =>
      kDownloadsMultiSelect && settings['downloads.multiSelect'] != '0';

  /// Playback resilience (retries, fallback, tolerant buffering).
  bool get playerResilience =>
      kPlayerResilience && settings['player.resilience'] != '0';

  /// Ask which source before playing (default OFF): auto-play otherwise.
  bool get askSourceBeforePlay => settings['player.askSource'] == '1';
  String get preferredAudioLang => settings['player.audioLang'] ?? '';
  String get preferredSubtitleLang => settings['player.subtitleLang'] ?? '';

  /// Update download progress UI.
  bool get updateProgressUI =>
      kUpdateProgressUI && settings['update.progressUI'] != '0';

  /// Redesigned player controls.
  bool get playerControlsV2 =>
      kPlayerControlsV2 && settings['player.controlsV2'] != '0';

  /// Download state badges on episode rows.
  bool get downloadBadges =>
      kDownloadBadges && settings['downloads.badges'] != '0';

  /// Live update download indicator.
  bool get updateIndicator =>
      kUpdateIndicator && settings['update.indicator'] != '0';

    /// Safe resume: never discard a partial download unless the user asks.
  bool get safeResume =>
      kSafeResume && settings['downloads.safeResume'] != '0';

  /// Redesigned title details page.
  bool get detailsV2 => kDetailsV2 && settings['details.v2'] != '0';

  /// Unified audio/subtitle track sheet in the player.
  bool get playerTrackSheet =>
      kPlayerTrackSheet && settings['player.trackSheet'] != '0';

  bool get advancedSearch => settings['search.advanced'] != '0';
  bool get searchSuggestions => settings['search.suggestions'] != '0';

  String get tmdbApiKey {
    const fromEnv = String.fromEnvironment('TMDB_API_KEY');
    if (fromEnv.isNotEmpty) return fromEnv;
    return settings['tmdbApiKey'] ?? '';
  }

  Future<void> setSetting(String key, String value) async {
    await db.setSetting(key, value);
    settings = await db.allSettings();
    notifyListeners();
  }

  /// Writes a best-effort JSON backup of settings, library, progress and
  /// downloads to the app documents directory and returns its path.
  Future<String> exportBackup() async {
    final data = <String, dynamic>{
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'settings': settings,
      'library': library
          .map((e) => {
                'key': e.key,
                'moduleId': e.moduleId,
                'title': e.title,
                'poster': e.poster,
                'payload': e.payload,
              })
          .toList(),
      'continueWatching': (await db.continueWatching(limit: 1000))
          .map((e) => {
                'key': e.key,
                'moduleId': e.moduleId,
                'itemId': e.itemId,
                'episodeId': e.episodeId,
                'title': e.title,
                'subtitle': e.subtitle,
                'poster': e.poster,
                'payload': e.payload,
                'episodeJson': e.episodeJson,
                'season': e.season,
                'episodeNumber': e.episodeNumber,
                'lastQuality': e.lastQuality,
                'thumbUrl': e.thumbUrl,
                'audioLang': e.audioLang,
                'subtitleLang': e.subtitleLang,
                'positionMs': e.positionMs,
                'durationMs': e.durationMs,
              })
          .toList(),
    };
    Directory dir;
    try {
      dir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    } catch (_) {
      dir = await getApplicationDocumentsDirectory();
    }
    final file = File('${dir.path}/vesper_backup.json');
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(data));
    await db.setSetting('lastBackupAt', DateTime.now().toIso8601String());
    settings = await db.allSettings();
    notifyListeners();
    return file.path;
  }

  /// Restores settings, library and progress from a backup file produced by
  /// [exportBackup]. Downloads themselves are not re-fetched.
  ///
  /// Throws [FormatException] when the file is not a valid Vesper backup so the
  /// caller can show a useful error instead of silently doing nothing.
  Future<void> importBackup(File file) async {
    final raw = await file.readAsString();
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Backup file is not a JSON object.');
    }
    if (decoded['version'] != 1) {
      throw FormatException(
        'Unsupported backup version: ${decoded['version']}',
      );
    }
    final s = decoded['settings'];
    if (s is Map) {
      for (final entry in s.entries) {
        await db.setSetting(entry.key.toString(), entry.value.toString());
      }
    }
    final lib = decoded['library'];
    if (lib is List) {
      for (final row in lib.whereType<Map>()) {
        await db.saveItem(
          key: (row['key'] ?? '').toString(),
          moduleId: (row['moduleId'] ?? '').toString(),
          title: (row['title'] ?? '').toString(),
          poster: row['poster']?.toString(),
          payload: (row['payload'] ?? '{}').toString(),
        );
      }
    }
    final cw = decoded['continueWatching'];
    if (cw is List) {
      for (final row in cw.whereType<Map>()) {
        await db.saveProgress(
          (row['key'] ?? '').toString(),
          (row['positionMs'] as num?)?.toInt() ?? 0,
          (row['durationMs'] as num?)?.toInt() ?? 0,
          moduleId: row['moduleId']?.toString(),
          itemId: row['itemId']?.toString(),
          episodeId: row['episodeId']?.toString(),
          title: row['title']?.toString(),
          subtitle: row['subtitle']?.toString(),
          poster: row['poster']?.toString(),
          payload: row['payload']?.toString(),
          episodeJson: row['episodeJson']?.toString(),
          season: (row['season'] as num?)?.toInt(),
          episodeNumber: (row['episodeNumber'] as num?)?.toInt(),
          lastQuality: row['lastQuality']?.toString(),
          thumbUrl: row['thumbUrl']?.toString(),
          audioLang: row['audioLang']?.toString(),
          subtitleLang: row['subtitleLang']?.toString(),
        );
      }
    }
    settings = await db.allSettings();
    library = await db.savedItems();
    continueWatchingList = await db.continueWatching();
    notifyListeners();
  }

  /// Ensures the user has picked a download location at least once. Returns
  /// false only when the user cancels the very first prompt and we should not
  /// proceed with a download.
  Future<bool> ensureDownloadLocation(BuildContext context) async {
    if (hasChosenDownloadDir) return true;
    return _chooseDownloadLocation(context, allowCancel: true);
  }

  /// Lets the user change the download location from Settings at any time.
  Future<void> changeDownloadLocation(BuildContext context) async {
    await _chooseDownloadLocation(context, allowCancel: true);
  }

  Future<bool> _chooseDownloadLocation(
    BuildContext context, {
    required bool allowCancel,
  }) async {
    final externalDir = await getExternalStorageDirectory();
    if (!context.mounted) return false;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(
                'Where should downloads be saved?',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.folder_open),
              title: const Text('Choose a folder'),
              subtitle: const Text(
                'Browse this phone and pick the folder yourself',
              ),
              onTap: () => Navigator.of(context).pop('pick'),
            ),
            ListTile(
              leading: const Icon(Icons.smartphone),
              title: const Text('App storage (private)'),
              subtitle: Text(
                externalDir == null
                    ? 'Not available on this device'
                    : 'Hidden from your file manager · ${externalDir.path}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => Navigator.of(context).pop('app'),
            ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
    if (choice == null) return false;

    String value;
    if (choice == 'app') {
      value = '';
    } else if (choice == 'pick') {
      if (!context.mounted) return false;
      final picked = await _pickDownloadFolder(context);
      if (picked == null) return false;
      value = picked;
    } else {
      return false;
    }
    await setSetting(_kDownloadDir, value);
    await setSetting(_kDownloadDirChosen, '1');
    return true;
  }

  /// Opens the system folder picker, proves the app can write inside the
  /// chosen folder, then asks the user to confirm before saving the choice.
  ///
  /// The write probe matters: Android hands back a folder path for folders the
  /// app may not be allowed to write to, and [DownloadService] silently falls
  /// back to app storage when a path is unusable, which would look like the
  /// setting being ignored. Better to say so at pick time.
  Future<String?> _pickDownloadFolder(BuildContext context) async {
    // Deliberately the deprecated path-based picker: downloads are written with
    // dart:io, so a real directory path is needed, not the content:// tree URI
    // that pickDirectory() returns.
    // ignore: deprecated_member_use
    final picked = await FilePicker.getDirectoryPath(
      dialogTitle: 'Choose a download folder',
    );
    if (picked == null || picked.trim().isEmpty) return null;
    final directory = Directory(picked.trim());

    var writable = await _canWriteTo(directory);
    if (!writable) {
      if (!context.mounted) return null;
      await _askForAllFilesAccess(context);
      writable = await _canWriteTo(directory);
    }
    if (!writable) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text(
              'Android still blocks Synthra from writing there, so that folder '
              'was not used.',
            ),
          ),
        );
      }
      return null;
    }

    if (!context.mounted) return null;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Use this folder?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              directory.path,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            const Text(
              'New downloads are saved here. You can change it again in '
              'Settings.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('No'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Yes, use this folder'),
          ),
        ],
      ),
    );
    return confirmed == true ? directory.path : null;
  }

  /// Writes and removes a tiny probe file: the only reliable way to know a
  /// folder is usable, since the picker happily returns folders the app cannot
  /// write to.
  Future<bool> _canWriteTo(Directory directory) async {
    try {
      if (!await directory.exists()) await directory.create(recursive: true);
      final probe = File(p.join(directory.path, '.synthra-write-test'));
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
      return true;
    } on Object {
      return false;
    }
  }

  /// Explains the Android restriction and offers the one system switch that
  /// lifts it. Returns whether the user went to grant it.
  Future<bool> _askForAllFilesAccess(BuildContext context) async {
    if (!context.mounted) return false;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Android needs permission for that folder'),
        content: const Text(
          'Folders outside Synthra\'s own storage can only be written to with '
          '"All files access". Grant it on the next screen, come back, and pick '
          'the folder again.\n\nPrefer not to? App storage always works.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Open settings'),
          ),
        ],
      ),
    );
    if (go != true) return false;
    await Permission.manageExternalStorage.request();
    return true;
  }

  Future<void> resetRepositoryUrl() async {
    await setSetting(_kRepositoryUrl, CatalogueClient.defaultRepositoryUrl);
    await refreshCatalogue();
  }

  Future<UpdateCheckResult> checkForUpdate() async {
    final result = await UpdateChecker(checkUrl: updateUrl).check();
    lastUpdateCheck = result;
    pendingUpdate = result is UpdateAvailable ? result.info : null;
    notifyListeners();
    return result;
  }

  Future<String?> _reloadDownloads() async {
    downloadList = await db.downloads();
    notifyListeners();
    return null;
  }

  @override
  void dispose() {
    _downloadSubscription?.cancel();
    for (final runtime in _runtimes.values) {
      unawaited(runtime.dispose());
    }
    _runtimes.clear();
    _runtimeOrder.clear();
    downloads.dispose();
    super.dispose();
  }
}
