import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalogue/catalogue_client.dart';
import 'module/module_kind.dart';
import 'backup/backup_format.dart';
import 'server_preference.dart';
import 'subtitles/online_subtitles.dart';
import 'catalogue/repository_source.dart';
import 'feature_flags.dart';
import 'catalogue/module_installer.dart';
import 'db/app_database.dart';
import 'downloads/download_service.dart';
import 'downloads/source_diagnostics.dart';
import 'downloads/size_memory.dart';
import 'downloads/size_probe.dart';
import 'log.dart';
import 'models.dart';
import 'media_helpers.dart';
import 'module/module_runtime.dart';
import 'module/webview_runtime.dart';
import 'cloudflare_clearance.dart';
import 'plugin/home_cache.dart';
import 'plugin/plugin.dart';
import 'plugin/plugin_router.dart';
import 'title_matcher.dart';
import 'plugin/stremio_addon.dart';
import 'plugin/stremio_runtime.dart';
import 'plugin/stremio_service.dart';
import 'plugin/stream_resolve_cache.dart';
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
  static const String _kSecondaryRepositoryUrl = 'secondaryRepositoryUrl';
  static const String _kRepositorySources = 'repositorySources';
  static const String _kUpdateUrl = 'updateUrl';
  static const String _kWifiOnly = 'wifiOnly';
  static const String _kAllowIncompatible = 'allowIncompatible';
  static const String _kDefaultQuality = 'defaultQuality';
  static const String _kDownloadAudio = 'download.audio';
  static const String _kDownloadDir = 'downloadDir';
  static const String _kDownloadConcurrency = 'downloadConcurrency';
  static const String _kDownloadDirChosen = 'downloadDirChosen';
  static const String _kPlayerAutoRotate = 'player.autoRotate';
  static const String _kPlayerAutoplayNext = 'player.autoplayNext';
  static const String _kPlayerSkipIntro = 'player.skipIntroSeconds';
  static const String _kPlayerHoldSpeed = 'player.holdSpeed';
  static const String _kPlayerAudioLang = 'player.audioLang';
  static const String _kPlayerSubtitleLang = 'player.subtitleLang';
  static const String _kPlayerSubtitleSize = 'player.subtitleSize';
  static const String _kPlayerSubtitleBg = 'player.subtitleBg';
  static const String _kPlayerHwdec = 'player.hwdec';
  static const String _kBackupPlugins = 'plugins.backup';
  static const String _kPluginPriority = 'plugins.priority';
  static const String _kDownloadPluginScope = 'plugins.downloadScope';
  static const String _kStremioSources = 'stremio.sources';
  static const String _kStremioShowSecondaryHome = 'stremio.showSecondaryHome';
  static const String _kStremioShowAllQualities = 'stremio.showAllQualities';

  final AppDatabase db = AppDatabase.instance;

  /// Cloudflare clearance coordinator for this phone. Shared with network code.
  CloudflareClearanceManager cloudflare = CloudflareClearanceManager.shared;
  final CatalogueClient catalogue;
  late final DownloadService downloads;
  final ModuleInstaller installer;

  /// Routes a title across the primary and backup plugins.
  late final PluginRouter router = PluginRouter(this);

  /// Shared stream resolution cache (Play, picker and Download).
  final StreamResolveCache resolves = StreamResolveCache();

  /// Session cache: whether an item has a playable stream. Avoids checking the
  /// same title twice in one session. A timeout, error or cancel is cached as
  /// "available" so the title is kept in search results instead of hidden.
  final Map<String, bool> streamAvailability = <String, bool>{};

  /// Stremio JSON add-on client/service (separate from signed `.zip` modules).
  final StremioService stremio = StremioService();

  CatalogueSnapshot? snapshot;

  /// Last catalogue that loaded successfully, used for rollback when a refresh
  /// fails completely.
  CatalogueSnapshot? _lastSuccessfulSnapshot;

  /// Per-URL cache of the last successful catalogue, used when a source is
  /// temporarily unreachable.
  final Map<String, CatalogueSnapshot> _catalogueCache =
      <String, CatalogueSnapshot>{};

  /// Separate per-source status, available even before/without a snapshot.
  List<RepositorySourceStatus> _repositorySourceStatuses =
      const <RepositorySourceStatus>[];

  /// Last error per source URL.
  final Map<String, String> _repositoryErrors = <String, String>{};

  List<InstalledModule> installed = const [];
  List<SavedItem> library = const [];
  List<DownloadEntry> downloadList = const [];
  List<ContinueWatchingEntry> continueWatchingList = const [];
  final Set<String> failedPlaybackHosts = <String>{};

  List<ContinueWatchingEntry> get continueWatching => continueWatchingList;

  /// Reloads Continue Watching from the database and rebuilds listeners.
  Future<void> reloadContinueWatching() async {
    continueWatchingList = await db.continueWatching();
    notifyListeners();
  }

  /// Cloudflare helpers used by screens and modules.
  Future<CloudflareClearance?> ensureCloudflareClearance(
    String url, {
    bool userAction = false,
    bool background = false,
    bool force = false,
  }) =>
      cloudflare.ensureClearance(
        url,
        userAction: userAction,
        background: background,
        force: force,
      );

  void beginCloudflareVisit(String host) => cloudflare.beginVisit(host);

  Future<String?> audioChoiceForTitle(String title) async {
    if (title.trim().isEmpty) return null;
    return db.setting('audio_choice:${title.trim().toLowerCase()}');
  }

  Future<void> setAudioChoice(String title, String choice) async {
    if (title.trim().isEmpty) return;
    await db.setSetting('audio_choice:${title.trim().toLowerCase()}', choice);
  }

  Future<CloudflareSolveResult> solveSite(
    String url, {
    bool interactive = false,
    bool hidden = true,
    Duration timeout = const Duration(seconds: 25),
  }) =>
      cloudflare.solveSite(
        url,
        interactive: interactive,
        hidden: hidden,
        timeout: timeout,
      );

  Future<List<ContinueWatchingEntry>> allContinueWatching() async {
    return db.continueWatching(limit: 100);
  }
  Map<String, String> settings = const {};
  UpdateInfo? pendingUpdate;
  UpdateCheckResult? lastUpdateCheck;

  /// True once the first download list has been read, so the screen can show
  /// skeleton rows instead of an empty state while the queue loads.
  bool downloadsLoaded = false;

  bool loadingCatalogue = false;
  String? catalogueError;
  String appVersion = '0.1.0';

  /// Last Home load's per-section URL and status, shown from the App version
  /// row in Settings so a failing Home can be reported with one number.
  List<String> homeDebugLines = const <String>[];

  void setHomeDebug(List<String> lines) {
    homeDebugLines = List<String>.unmodifiable(lines);
  }

  /// True once the installed modules and Stremio add-ons have been read from
  /// storage. Home, Search and Detail wait for this instead of starting with an
  /// empty source list (which used to say "Can't find source" on a cold start).
  bool sourcesLoaded = false;
  final Completer<void> _sourcesReady = Completer<void>();

  Future<void> ensureSourcesLoaded() async {
    if (sourcesLoaded) return;
    await _sourcesReady.future;
  }

  ModuleRuntime? _runtime;
  final Set<String> _installingModules = <String>{};

  /// One WebView runtime per loaded module. A single shared runtime used to be
  /// swapped on every call, so a parallel search across plugins disposed the
  /// other plugins' WebViews mid-request and only one plugin ever answered.
  final Map<String, ModuleRuntime> _runtimes = <String, ModuleRuntime>{};
  final Map<String, Future<ModuleRuntime>> _runtimeLoads =
      <String, Future<ModuleRuntime>>{};
  final List<String> _runtimeOrder = <String>[];
  final Set<String> _busyModules = <String>{};

  /// Last known per-module health result, keyed by module id. Populated by
  /// [checkModuleHealth] and by the full source-diagnostics run. Never blocks
  /// the UI: an absent entry simply means "not probed yet".
  final Map<String, PluginSourceDiagnostics> moduleHealth =
      <String, PluginSourceDiagnostics>{};
  static const int _maxLiveRuntimes = 25;

  /// Every live module runtime, so the UI can attach all of their WebViews.
  List<ModuleRuntime> get liveRuntimes => List<ModuleRuntime>.unmodifiable(
        _runtimeOrder.map((id) => _runtimes[id]).whereType<ModuleRuntime>(),
      );
  StreamSubscription<void>? _downloadSubscription;

  String get repositoryUrl =>
      settings[_kRepositoryUrl] ?? CatalogueClient.defaultRepositoryUrl;

  /// Optional second catalogue. Empty means "disabled". Its modules are merged
  /// into the primary catalogue, with the primary winning on duplicate module
  /// ids, so an experimental source can be tried and removed without losing the
  /// default one.
  String get secondaryRepositoryUrl =>
      (settings[_kSecondaryRepositoryUrl] ?? '').trim();

  /// All configured sources, primary first. The primary source is always
  /// enabled; additional sources can be enabled or disabled individually.
  List<RepositorySource> get repositorySources {
    final primary = normalizeRepositoryUrl(repositoryUrl);
    final extras = decodeRepositorySources(settings[_kRepositorySources]);
    final result = <RepositorySource>[
      RepositorySource(url: primary, enabled: true, name: 'Primary'),
    ];
    final seen = <String>{primary};
    for (final source in extras) {
      final normalized = normalizeRepositoryUrl(source.url);
      if (normalized.isEmpty || seen.contains(normalized)) continue;
      seen.add(normalized);
      result.add(source.copyWith(url: normalized));
    }
    // Migrate the old single secondary URL into the source list view.
    final legacy = normalizeRepositoryUrl(secondaryRepositoryUrl);
    if (legacy.isNotEmpty &&
        legacy != primary &&
        !result.any((s) => s.normalizedUrl == legacy)) {
      result
          .add(RepositorySource(url: legacy, enabled: true, name: 'Secondary'));
    }
    return List<RepositorySource>.unmodifiable(result);
  }

  List<RepositorySourceStatus> get repositorySourceStatuses =>
      List<RepositorySourceStatus>.unmodifiable(_repositorySourceStatuses);

  static String normalizeRepositoryUrl(String value) {
    var url = value.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (url.toLowerCase().endsWith('.git')) {
      url = url.substring(0, url.length - 4);
    }
    return url;
  }

  static bool isValidRepositoryUrl(String value) {
    final normalized = normalizeRepositoryUrl(value);
    final uri = Uri.tryParse(normalized);
    if (uri == null) return false;
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (uri.host.toLowerCase() != 'github.com') return false;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    return segments.length >= 2;
  }

  String get updateUrl =>
      settings[_kUpdateUrl] ?? UpdateChecker.defaultCheckUrl;
  bool get wifiOnly => settings[_kWifiOnly] == '1';

  static const String _kServerPrefs = 'serverPrefs';

  Map<String, String> get serverPrefs {
    final raw = settings[_kServerPrefs];
    if (raw == null || raw.trim().isEmpty) return const <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        );
      }
    } catch (_) {}
    return const <String, String>{};
  }

  String? preferredServer(String moduleId, String itemId) =>
      preferredServerFor(serverPrefs, moduleId, itemId);

  Future<void> setPreferredServer(
    String moduleId,
    String itemId,
    String? serverKey,
  ) async {
    final next = serverKey == null || serverKey.trim().isEmpty
        ? Map<String, String>.from(serverPrefs)
        : savePreferredServer(serverPrefs, moduleId, itemId, serverKey);
    if (serverKey == null || serverKey.trim().isEmpty) {
      next.remove('$moduleId::$itemId');
      next.remove('$moduleId::*');
    }
    await db.setSetting(_kServerPrefs, jsonEncode(next));
    settings = await db.allSettings();
    notifyListeners();
  }
  bool get allowIncompatible => settings[_kAllowIncompatible] == '1';
  bool get moduleNetworkEnabled =>
      settings['moduleNetworkEnabled'] != '0' &&
      settings['moduleNetworkEnabled'] != 'false';
  String get defaultQuality => settings[_kDefaultQuality] ?? '720';

  /// What bulk/series downloads fetch: `original` (original audio + subtitles),
  /// `dub` (English dub), or `both` (one row each).
  String get downloadAudio => settings[_kDownloadAudio] ?? 'original';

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
      snapshot?.modules
          .where((m) => m.entry != null)
          .where((m) => isAllowedModuleKind(catalogueModuleMetadata(m)))
          .toList(growable: false) ??
      const [];

  List<InstalledModule> get enabledModules =>
      installed
          .where((m) => m.enabled)
          .where((m) => !isLiveModuleKind(installedModuleMetadata(m)))
          .toList(growable: false);

  bool _sameModuleFamily(String a, String b) =>
      a.trim().toLowerCase().replaceAll(RegExp(r'[-_]'), '') ==
      b.trim().toLowerCase().replaceAll(RegExp(r'[-_]'), '');

  String _normalizedName(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  InstalledModule? installedForModule(CatalogueModule module) {
    for (final m in installed) {
      if (m.moduleId == module.installationModuleId) return m;
      if (m.familyId.isNotEmpty &&
          _sameModuleFamily(m.familyId, module.moduleId)) {
        return m;
      }
      if (m.moduleId.isNotEmpty &&
          _sameModuleFamily(m.moduleId, module.moduleId)) {
        return m;
      }
      if (_normalizedName(m.name) == _normalizedName(module.title) &&
          _normalizedName(m.name).isNotEmpty) {
        return m;
      }
    }
    return null;
  }

  List<CatalogueModule> get updatableModules {
    final out = <CatalogueModule>[];
    for (final module in browseable) {
      final inst = installedForModule(module);
      if (inst != null &&
          inst.pinnedVersion == null &&
          compareVersions(module.version, inst.version) > 0) {
        out.add(module);
      }
    }
    return out;
  }

  Future<void> updateModules() async {
    await updateInstalledModules();
  }

  Future<void> updateInstalledModules() async {
    await checkForModuleUpdates();
  }

  Future<void> checkForModuleUpdates() async {
    try {
      for (final m in List<CatalogueModule>.from(updatableModules)) {
        try {
          await installModule(m);
        } on Object {
          // Keep going; one failure must not stop the rest.
        }
      }
    } on Object {
      // Ignore; updates are best-effort.
    }
  }

  Future<void> _autoUpdateInstalledModules() async {
    await checkForModuleUpdates();
  }

  Future<void> _loadInstalledModules() async {
    final all = await db.installedModules();
    installed = all
        .where((m) => isAllowedModuleKind(installedModuleMetadata(m)))
        .toList(growable: false);
    sourcesLoaded = true;
    if (!_sourcesReady.isCompleted) _sourcesReady.complete();
  }

  Set<String> get installedIds => installed.map((m) => m.moduleId).toSet();

  /// Whether the primary plugin's failure may be backed up by another
  /// installed plugin. Default ON.
  bool get backupPlugins => settings[_kBackupPlugins] != '0';

  Future<void> setBackupPlugins(bool value) async {
    await setSetting(_kBackupPlugins, value ? '1' : '0');
  }

  /// Secondary-repository modules are installed as `moduleId@hash` so the
  /// same plugin from both repositories can coexist.
  bool isSecondaryModule(String moduleId) => moduleId.contains('@');

  /// Switch an installed module between the Primary and Secondary source by
  /// installing the matching module from the other source (and removing the
  /// old one). Returns true on success.
  Future<bool> switchModuleSource(InstalledModule module) async {
    final baseId = module.moduleId.split('@').first;
    final currentlySecondary = isSecondaryModule(module.moduleId);
    final counterpart = browseable
        .where((m) =>
            m.moduleId == baseId &&
            m.sourceIsPrimary == currentlySecondary)
        .firstOrNull;
    if (counterpart == null) return false;
    final installed = await installModule(counterpart);
    try {
      await uninstallModule(module);
    } on Object {
      // Keep going; the new one is installed either way.
    }
    return installed.moduleId.isNotEmpty;
  }

  List<InstalledModule> get primaryPlugins => enabledModules
      .where((m) => !isSecondaryModule(m.moduleId))
      .toList(growable: false);

  List<InstalledModule> get secondaryPlugins => enabledModules
      .where((m) => isSecondaryModule(m.moduleId))
      .toList(growable: false);

  /// Which plugin set a new download should ask first: `primary` or
  /// `secondary`. Set from the Downloads screen's source toggle.
  String get downloadPluginScope =>
      settings[_kDownloadPluginScope] ?? 'primary';

  Future<void> setDownloadPluginScope(String scope) async {
    await setSetting(
        _kDownloadPluginScope, scope == 'secondary' ? 'secondary' : 'primary');
  }

  // ---- Stremio add-on sources (JSON protocol, separate from .zip modules) ----

  /// Fixed source slots merged with whatever the user configured.
  List<StremioAddonSource> get stremioSources =>
      decodeStremioSources(settings[_kStremioSources]);

  /// Secondary Home rows (Streaming Catalogs, TMDB) can be hidden on Home
  /// without disabling the source.
  bool get showStremioSecondaryHome =>
      settings[_kStremioShowSecondaryHome] != '0';

  Future<void> setShowStremioSecondaryHome(bool value) async {
    await setSetting(_kStremioShowSecondaryHome, value ? '1' : '0');
  }

  /// Opt-in to qualities below 480p and above 1080p.
  bool get showStremioAllQualities =>
      settings[_kStremioShowAllQualities] == '1';

  Future<void> setShowStremioAllQualities(bool value) async {
    await setSetting(_kStremioShowAllQualities, value ? '1' : '0');
  }

  /// Enabled, configured Home sources in the fixed priority order.
  List<StremioAddonSource> get stremioHomeSources =>
      orderedStremioHomeSources(
        stremioSources,
        showSecondaryHome: showStremioSecondaryHome,
      );

  bool get hasStremioHomeSources => stremioHomeSources.isNotEmpty;

  /// Enabled stream-only / optional / direct HTTP add-ons.
  List<StremioAddonSource> get stremioStreamSources =>
      orderedStremioStreamSources(stremioSources);

  /// `TorrentClaw 480p-1080p`.
  String stremioLabel(StremioAddonSource source) => stremio.labelFor(source);

  StremioAddonSource? stremioSourceById(String id) =>
      stremioSources.where((s) => s.id == id).firstOrNull;

  Future<void> saveStremioSources(List<StremioAddonSource> sources) async {
    await setSetting(_kStremioSources, encodeStremioSources(sources));
  }

  Future<void> setStremioSourceEnabled(String id, bool enabled) async {
    final current = stremioSources;
    await saveStremioSources(<StremioAddonSource>[
      for (final s in current) s.id == id ? s.copyWith(enabled: enabled) : s,
    ]);
  }

  Future<void> upsertStremioSource(StremioAddonSource source) async {
    final current = List<StremioAddonSource>.from(stremioSources);
    final index = current.indexWhere((s) => s.id == source.id);
    if (index >= 0) {
      current[index] = source.copyWith(builtin: current[index].builtin);
    } else {
      current.add(source);
    }
    await saveStremioSources(current);
  }

  Future<void> removeStremioSource(String id) async {
    final current = stremioSources;
    await saveStremioSources(
      current.where((s) => s.id != id).toList(growable: false),
    );
  }

  /// Pseudo [InstalledModule] for a Stremio add-on, so existing detail, play
  /// and download screens can open its titles.
  InstalledModule stremioModuleForAddon(StremioAddonSource source) =>
      InstalledModule(
        moduleId: StremioRef.moduleIdFor(source.id),
        familyId: 'stremio',
        name: stremioLabel(source),
        version: stremio.cachedManifest(source)?.version ?? 'stremio',
        category: 'Stremio',
        contentType: 'video',
        installPath: '',
        enabled: true,
        installedAt: DateTime.fromMillisecondsSinceEpoch(0),
      );

  InstalledModule? stremioModuleForItemId(String itemId) {
    final ref = StremioRef.decode(itemId);
    if (ref == null) return null;
    final source = stremioSourceById(ref.addonId);
    if (source == null) return null;
    return stremioModuleForAddon(source);
  }

  InstalledModule? stremioModuleById(String moduleId) {
    final addonId = StremioRef.addonIdFromModuleId(moduleId);
    if (addonId == null) return null;
    final source = stremioSourceById(addonId);
    if (source == null) return null;
    return stremioModuleForAddon(source);
  }

  StremioModuleRuntime? _stremioRuntimeForModule(InstalledModule module) {
    final addonId = StremioRef.addonIdFromModuleId(module.moduleId);
    if (addonId == null) return null;
    final source = stremioSourceById(addonId);
    if (source == null || !source.hasUrl) return null;
    return StremioModuleRuntime(
      addon: source,
      service: stremio,
      streamAddons: stremioStreamSources,
      allowOutOfRange: showStremioAllQualities,
    );
  }

  /// Home rows for all enabled Stremio Home sources, primary first. Errors are
  /// isolated per row/source so a dead add-on never blanks the other rows.
  Future<List<HomeSection>> loadStremioHomeSections() async {
    final sources = stremioHomeSources;
    if (sources.isEmpty) return const <HomeSection>[];
    try {
      return await stremio.loadHomeSections(sources);
    } on Object catch (e, s) {
      AppLog.caught('load Stremio Home rows', e, s);
      return const <HomeSection>[];
    }
  }

  Future<List<HomeSection>> loadStremioHomeForAddon(
    StremioAddonSource addon,
  ) async {
    try {
      return await stremio.homeSectionsForAddon(addon);
    } on Object catch (e, s) {
      AppLog.caught('load Stremio add-on Home rows', e, s);
      return const <HomeSection>[];
    }
  }

  /// Last-resort route through enabled Stremio stream add-ons when module
  /// plugins return no source for a title.
  Future<RoutedSources?> routeStremioSources(
    String query, {
    int? episodeNumber,
    int? seasonNumber,
    int? year,
    String? type,
    String scope = 'primary',
  }) async {
    final home = stremioHomeSources;
    if (home.isEmpty) return null;
    final preferred = scope == 'secondary'
        ? home.where((s) => s.role == StremioRoles.secondaryHome).toList()
        : home.where((s) => s.role == StremioRoles.primaryHome).toList();
    final pool = preferred.isNotEmpty ? preferred : home;
    for (final source in pool) {
      try {
        final items = await stremio
            .search(source: source, query: cleanModuleQuery(query))
            .timeout(const Duration(seconds: 12));
        MediaItem? best;
        final wanted = TitleIdentity(
          title: stripYearFromTitle(query),
          year: year ?? yearFromTitle(query),
          type: type,
        );
        for (final item in items) {
          final candidate = TitleIdentity.fromMediaItem(item, type: type);
          if (!sameTitle(wanted, candidate)) continue;
          best = item;
          break;
        }
        if (best == null) continue;
        final runtime = StremioModuleRuntime(
          addon: source,
          service: stremio,
          streamAddons: stremioStreamSources,
          allowOutOfRange: showStremioAllQualities,
        );
        Episode? episode;
        if (episodeNumber != null) {
          final detail = await runtime
              .detail(best)
              .timeout(const Duration(seconds: 12));
          episode = detail.episodes
              .where((e) =>
                  e.number == episodeNumber &&
                  (seasonNumber == null ||
                      sameEpisode(e, seasonNumber, episodeNumber)))
              .firstOrNull;
          if (episode == null) continue;
        }
        final sources = await runtime
            .sources(best, episode: episode)
            .timeout(const Duration(seconds: 15));
        if (sources.isEmpty) continue;
        return RoutedSources(
          module: stremioModuleForAddon(source),
          item: best,
          sources: sources,
          usedFallback: true,
          primaryReason: 'module plugins gave no stream',
          attempts: const <PluginAttempt>[],
          episode: episode,
        );
      } on Object catch (e, s) {
        AppLog.caught('route a Stremio add-on', e, s);
      }
    }
    return null;
  }

  /// Installed plugin ids in the user's priority order (Settings → Plugins).
  List<String> get pluginPriority {
    final raw = settings[_kPluginPriority] ?? '';
    return raw
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> setPluginPriority(List<String> ids) async {
    await setSetting(_kPluginPriority, ids.join(','));
  }

  /// Every enabled plugin, ordered by the user's priority; anything not listed
  /// keeps its install order at the end.
  List<InstalledModule> get pluginsByPriority {
    final enabled = enabledModules;
    final ordered = <InstalledModule>[];
    for (final id in pluginPriority) {
      for (final m in enabled) {
        if (m.moduleId == id && !ordered.any((e) => e.moduleId == id)) {
          ordered.add(m);
        }
      }
    }
    for (final m in enabled) {
      if (!ordered.any((e) => e.moduleId == m.moduleId)) ordered.add(m);
    }
    return List<InstalledModule>.unmodifiable(ordered);
  }

  Future<void> init({String? version}) async {
    if (version != null) appVersion = version;
    settings = await db.allSettings();
    if (kHomeCacheV2) await HomeCache.prime(db);
    await _migrateLegacyPlayerSettings();
    settings = await db.allSettings();
    SizeMemory.hydrate(settings[SizeMemory.settingKey]);
    downloads.maxConcurrentDownloads = downloadConcurrency;
    await _loadInstalledModules();
    library = await db.savedItems();
    downloadList = await db.downloads();
    // Rescue partials from older builds: adopt the largest stray .part file.
    await downloads.migratePartFiles();
    // Recover rows left 'running'/'preparing' after a kill.
    for (final e in downloadList.where(
      (d) => d.status == 'running' || d.status == 'preparing',
    )) {
      await db.updateDownload(e.copyWith(status: 'queued'));
    }
    downloadList = await db.downloads();
    downloadsLoaded = true;
    continueWatchingList = await db.continueWatching();
    _downloadSubscription = downloads.changes.listen((_) {
      unawaited(_reloadDownloads());
    });
    notifyListeners();
    await _migrateRepositorySources();
    // Do not hold the first frame on the network: a slow or offline repository
    // used to keep the app on the launch screen for up to two minutes. The
    // catalogue loads with the loading state Home already draws, and every
    // caller that needs it awaits refreshCatalogue() directly.
    unawaited(refreshCatalogue());
  }

  Future<void> _migrateRepositorySources() async {
    if (settings[_kRepositorySources] != null) return;
    final legacy = normalizeRepositoryUrl(secondaryRepositoryUrl);
    if (legacy.isEmpty) return;
    await setSetting(
      _kRepositorySources,
      encodeRepositorySources(<RepositorySource>[
        RepositorySource(url: legacy, enabled: true, name: 'Secondary'),
      ]),
    );
  }

  Future<void> _migrateLegacyPlayerSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final map = <String, String>{};
      if (settings[_kPlayerAutoRotate] == null) {
        final v = prefs.getBool('player_auto_rotate');
        if (v != null) map[_kPlayerAutoRotate] = v ? '1' : '0';
      }
      if (settings[_kPlayerAutoplayNext] == null) {
        final v = prefs.getBool('player_autoplay_next');
        if (v != null) map[_kPlayerAutoplayNext] = v ? '1' : '0';
      }
      if (settings[_kPlayerSkipIntro] == null) {
        final v = prefs.getInt('player_skip_intro_seconds');
        if (v != null) map[_kPlayerSkipIntro] = '$v';
      }
      // The active plugin is not migrated here. PluginManager reads its own
      // key (`active_plugin_id`) from the same preferences, so a copy in the
      // settings table would be a second, unused source of truth. The old
      // block read the literal string '_kActivePlugin', which is a constant
      // name, not a key, and wrote a setting nothing reads.
      for (final e in map.entries) {
        await db.setSetting(e.key, e.value);
      }
    } catch (e, s) {
      AppLog.caught('restore saved settings', e, s);
    }
  }

  Future<void> refreshCatalogue() async {
    loadingCatalogue = true;
    catalogueError = null;
    _repositoryErrors.clear();
    notifyListeners();
    try {
      final sources = repositorySources
          .where((source) => source.enabled)
          .toList(growable: false);
      if (sources.isEmpty) {
        throw StateError('No enabled repository sources.');
      }

      final loaded = <CatalogueSnapshot>[];
      final statuses = <RepositorySourceStatus>[];
      for (final source in sources) {
        final normalized = normalizeRepositoryUrl(source.url);
        final isPrimary = normalized == normalizeRepositoryUrl(repositoryUrl);
        try {
          final snap = await catalogue.load(
            normalized,
            sourceUrl: normalized,
            sourceName: source.name ?? (isPrimary ? 'Primary' : 'Repository'),
            sourceIsPrimary: isPrimary,
          );
          final status = RepositorySourceStatus(
            url: normalized,
            name: snap.repository.name,
            repositoryId: snap.repository.repositoryId,
            publishedAt: snap.repository.publishedAt,
            moduleCount: snap.modules.length,
            enabled: true,
            loadedAt: DateTime.now(),
          );
          statuses.add(status);
          _catalogueCache[normalized] = snap;
          loaded.add(snap);
        } on Object catch (error) {
          final cached = _catalogueCache[normalized];
          if (cached != null) {
            statuses.add(RepositorySourceStatus(
              url: normalized,
              name: cached.repository.name,
              repositoryId: cached.repository.repositoryId,
              publishedAt: cached.repository.publishedAt,
              moduleCount: cached.modules.length,
              enabled: true,
              error: '$error (using cached catalogue)',
              loadedAt: DateTime.now(),
              usedCache: true,
            ));
            loaded.add(cached);
          } else {
            statuses.add(RepositorySourceStatus(
              url: normalized,
              name: source.name ?? 'Repository',
              enabled: true,
              error: error.toString(),
              loadedAt: DateTime.now(),
            ));
            _repositoryErrors[normalized] = error.toString();
          }
        }
      }

      if (loaded.isEmpty) {
        if (_lastSuccessfulSnapshot != null) {
          snapshot = _lastSuccessfulSnapshot;
          _repositorySourceStatuses = statuses;
          unawaited(_autoUpdateInstalledModules());
          catalogueError =
              'All repositories failed; showing last successful catalogue.';
          loadingCatalogue = false;
          notifyListeners();
          return;
        }
        _repositorySourceStatuses = statuses;
        throw StateError(
          'All repositories failed: ${_repositoryErrors.values.join('; ')}',
        );
      }

      final merged = CatalogueClient.mergeCatalogueSources(loaded, statuses);
      snapshot = merged;
      _lastSuccessfulSnapshot = merged;
      _repositorySourceStatuses = statuses;
      unawaited(_autoUpdateInstalledModules());
      catalogueError = _repositoryErrors.isEmpty
          ? null
          : 'Some repositories failed; using available sources.';
    } on Object catch (error) {
      if (_lastSuccessfulSnapshot != null) {
        snapshot = _lastSuccessfulSnapshot;
      }
      catalogueError = 'Catalogue refresh failed; showing last successful '
          'catalogue. $error';
    } finally {
      loadingCatalogue = false;
      notifyListeners();
    }
  }

  Future<InstalledModule> installModule(CatalogueModule module) async {
    final installId = module.installationModuleId;
    if (_installingModules.contains(installId)) {
      throw StateError('Installation already in progress for ${module.title}.');
    }
    final previous =
        installed.where((m) => m.moduleId == installId).firstOrNull;
    if (previous != null &&
        previous.pinnedVersion != null &&
        previous.pinnedVersion != module.version) {
      throw StateError(
        '${module.title} is pinned to v${previous.pinnedVersion}. '
        'Unpin it before updating.',
      );
    }
    _installingModules.add(installId);
    try {
      final result = await installer.install(
        module,
        appVersion: appVersion,
        allowIncompatible: allowIncompatible,
        moduleIdOverride: installId,
      );
      // Preserve the previous version on disk as a rollback target when this
      // is an update rather than a fresh install.
      if (previous != null &&
          previous.version.isNotEmpty &&
          previous.version != result.version &&
          previous.installPath.isNotEmpty) {
        final rolledBack = result.copyWith(
          rollbackVersion: previous.version,
          rollbackPath: previous.installPath,
        );
        await db.upsertModule(rolledBack);
      }
      await _disposeRuntimeFor(result.moduleId);
      await _loadInstalledModules();
      notifyListeners();
      return installed.firstWhere(
        (m) => m.moduleId == result.moduleId,
        orElse: () => result,
      );
    } finally {
      _installingModules.remove(installId);
    }
  }

  Future<void> uninstallModule(InstalledModule module) async {
    await _disposeRuntimeFor(module.moduleId);
    await installer.uninstall(module);
    await _loadInstalledModules();
    notifyListeners();
  }

  Future<void> setModuleEnabled(InstalledModule module, bool enabled) async {
    await db.setModuleEnabled(module.moduleId, enabled);
    await _loadInstalledModules();
    notifyListeners();
  }

  Future<void> setModulePinned(InstalledModule module, bool pinned) async {
    await (db.db).then((d) => d.update(
          'modules',
          {'pinned': pinned ? 1 : 0},
          where: 'module_id = ?',
          whereArgs: [module.moduleId],
        ));
    await _loadInstalledModules();
    notifyListeners();
  }

  /// Reverts [module] to the version kept from the last update, if any.
  /// Uses the installed-module health data only indirectly: callers typically
  /// offer this when a freshly updated module fails its health probe.
  Future<void> rollbackModule(InstalledModule module) async {
    if (module.rollbackVersion == null || module.rollbackPath == null) {
      throw StateError('No previous version to roll back to.');
    }
    final rollbackPath = module.rollbackPath!;
    final rollbackDir = Directory(rollbackPath);
    if (!await rollbackDir.exists()) {
      throw StateError('The previous version is no longer on disk.');
    }
    final root = await installer.modulesRoot();
    if (!p.isWithin(root.path, rollbackDir.path)) {
      throw StateError('Rollback path is outside the modules directory.');
    }
    final restored = module.copyWith(
      version: module.rollbackVersion!,
      installPath: rollbackPath,
      clearRollback: true,
    );
    await db.upsertModule(restored);
    final currentDir = Directory(module.installPath);
    if (currentDir.path != rollbackPath &&
        await currentDir.exists() &&
        p.isWithin(root.path, currentDir.path)) {
      await currentDir.delete(recursive: true);
    }
    await _disposeRuntimeFor(module.moduleId);
    // The cached health result belonged to the version we just rolled back
    // from; drop it so the UI does not keep showing a stale failure.
    moduleHealth.remove(module.moduleId);
    await _loadInstalledModules();
    notifyListeners();
  }

  /// Locks [module] to a version (defaults to the currently installed one) so
  /// catalogue updates are refused until it is unpinned.
  Future<void> pinModuleVersion(
    InstalledModule module, {
    String? version,
  }) async {
    final updated = module.copyWith(pinnedVersion: version ?? module.version);
    await db.upsertModule(updated);
    await _loadInstalledModules();
    notifyListeners();
  }

  Future<void> unpinModuleVersion(InstalledModule module) async {
    final updated = module.copyWith(clearPinnedVersion: true);
    await db.upsertModule(updated);
    await _loadInstalledModules();
    notifyListeners();
  }

  /// Records a per-module health result and notifies listeners so any surface
  /// showing that module's status can refresh.
  void recordModuleHealth(PluginSourceDiagnostics result) {
    moduleHealth[result.pluginId] = result;
    notifyListeners();
  }

  /// Probes a single installed module through the shared source diagnostics
  /// runner and caches the result. Returns the probe result.
  Future<PluginSourceDiagnostics> checkModuleHealth(
      InstalledModule module) async {
    final runner = SourceDiagnosticsRunner(this);
    final result = await runner.probeModule(module);
    recordModuleHealth(result);
    return result;
  }

  /// Loads (or reuses) the runtime for a module: the WebView host that runs the
  /// module's `index.js`. Throws [ModuleRuntimeException] with a readable reason
  /// when the package is broken or has no script.
  Future<ModuleRuntime> runtimeFor(InstalledModule module) =>
      _runtimeFor(module);

  /// Resolves an episode's sources once and reuses the answer for every caller
  /// within [StreamResolveCache.ttl]. [refresh] bypasses the cache for a Retry
  /// or a dead link.
  Future<List<StreamSource>> resolveStreams(
    InstalledModule module,
    MediaItem item,
    Episode? episode, {
    bool refresh = false,
  }) {
    Future<List<StreamSource>> load() async {
      final runtime = await runtimeFor(module);
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          final sources = await runtime.sources(item, episode: episode);
          if (sources.isNotEmpty) {
            return List<StreamSource>.from(sources);
          }
          // Some film modules model the title as one episode but resolve the
          // stream from the title page. If the episode href gives nothing,
          // retry with the item href before declaring the plugin empty.
          if (episode != null &&
              normalizeMediaType(TitleIdentity.fromMediaItem(item).type) ==
                  'movie') {
            final titleSources = await runtime.sources(item);
            if (titleSources.isNotEmpty) {
              return List<StreamSource>.from(titleSources);
            }
          }
        } catch (e, s) {
          AppLog.caught('resolve title streams', e, s);
        }
        if (attempt < 2) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      }
      return const <StreamSource>[];
    }

    if (!kResolveOnceV2) return load();
    return resolves.resolve(
      pluginId: module.moduleId,
      itemId: item.id,
      episodeId: episode?.id,
      title: item.title,
      quality: defaultQuality,
      refresh: refresh,
      load: load,
    );
  }

  /// Whether [item] has a playable stream from [module]. Result is cached for
  /// the session. Uses a short timeout so a slow module cannot hold the caller.
  ///
  /// Returns true when a stream is confirmed or the answer is unknown
  /// (timeout, network error, cancel). Returns false only when the module
  /// clearly answers that it has no stream. Only a firm false hides a title
  /// from search.
  Future<bool> itemHasStream(InstalledModule module, MediaItem item) async {
    if (isAccountGatedName(module.name, id: module.moduleId)) return false;
    final key = '${module.moduleId}|${item.id}|${item.title}';
    if (streamAvailability.containsKey(key)) {
      return streamAvailability[key]!;
    }
    bool ok;
    try {
      final sources = await resolveStreams(module, item, null)
          .timeout(const Duration(seconds: 20));
      if (sources.any(streamSourceNeedsAccount)) {
        ok = false;
      } else {
        ok = sources.isNotEmpty;
      }
    } catch (_) {
      // Timeout, network error or cancel: the answer is unknown, keep title.
      ok = true;
    }
    streamAvailability[key] = ok;
    return ok;
  }

  /// Starts a module's WebView ahead of time so the first switch to it does not
  /// pay the load cost. Failures are ignored on purpose: warming is optional and
  /// the real call will surface its own reason.
  Future<void> prewarmPlugin(String moduleId) async {
    // Defer so the first frame is not blocked by WebView creation.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    InstalledModule? module;
    for (final m in installed) {
      if (m.moduleId == moduleId) {
        module = m;
        break;
      }
    }
    if (module == null) return;
    try {
      await runtimeFor(module);
    } catch (e, s) {
      AppLog.caught('prepare a module runtime', e, s);
    }
  }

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
    if (StremioRef.isModuleId(id)) {
      final existing = _runtimes[id];
      if (existing != null) {
        _touchRuntime(id);
        _runtime = existing;
        return existing;
      }
      final runtime = _stremioRuntimeForModule(module);
      if (runtime == null) {
        throw ModuleRuntimeException(
          'Stremio add-on is not configured. Set its manifest URL in Settings.',
        );
      }
      _runtimes[id] = runtime;
      _touchRuntime(id);
      _runtime = runtime;
      return runtime;
    }
    final existing = _runtimes[id];
    if (existing != null) {
      _touchRuntime(id);
      _runtime = existing;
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
    while (_runtimes.keys
            .where((id) => !StremioRef.isModuleId(id))
            .length >=
        _maxLiveRuntimes) {
      String? victim;
      for (final id in _runtimeOrder) {
        if (StremioRef.isModuleId(id)) continue;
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
    String? libraryItemId,
    String? episodeId,
    int? season,
    int? episodeNumber,
    String? audio,
    String? quality,
    ProbeResult? probe,
    List<StreamSource> altSources = const [],
    String? chosenPluginId,
    String? variantUri,
    int? variantHeight,
    int? variantBandwidth,
    String? variantReason,
    String? audioUri,
  }) async {
    final key = '$moduleId:$itemId';
    final existing = downloadList.where((e) => e.key == key).toList();
    final blocking = existing
        .where((e) =>
            e.status == 'queued' ||
            e.status == 'preparing' ||
            e.status == 'running' ||
            e.status == 'paused' ||
            e.status == 'done')
        .toList();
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
        itemId: libraryItemId ?? '',
        episodeId: episodeId ?? '',
        season: season,
        episodeNumber: episodeNumber,
        audio: audio ?? '',
        probe: probe,
        altSources: altSources,
        chosenPluginId: chosenPluginId,
        variantUri: variantUri,
        variantHeight: variantHeight,
        variantBandwidth: variantBandwidth,
        variantReason: variantReason,
        audioUri: audioUri,
      ),
    );
    await _reloadDownloads();
  }

  /// Retries only the sidecar subtitles of a finished download.
  Future<int> retrySubtitles(DownloadEntry entry) async {
    final count = await downloads.retrySubtitles(entry);
    await _reloadDownloads();
    return count;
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
      final partFile = File(
          p.join(dirPath, '${DownloadService.stableJobHash(entry.key)}.part'));
      if (await partFile.exists()) await partFile.delete();
      // Range downloads keep their pieces beside the partial file.
      for (var i = 0; i < 8; i++) {
        final piece = File('${partFile.path}.part.$i');
        if (await piece.exists()) await piece.delete();
      }
      final ranges = File('${partFile.path}.ranges.json');
      if (await ranges.exists()) await ranges.delete();
    } catch (e, s) {
      AppLog.caught('delete the old part file', e, s);
    }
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
    } catch (e, s) {
      AppLog.caught('read the failed playback host', e, s);
    }
    notifyListeners();
  }

  Future<void> cancelDownload(DownloadEntry entry) async {
    final id = entry.id;
    if (id == null) return;
    downloads.cancel(id);
    await db
        .updateDownload(entry.copyWith(status: 'canceled', error: 'canceled'));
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
    module ??= stremioModuleById(entry.moduleId);
    if (module == null) return null;
    if (entry.payload.trim().isEmpty || entry.payload.trim() == '{}') {
      return null;
    }
    try {
      final decoded = jsonDecode(entry.payload);
      if (decoded is! Map) return null;
      final item = MediaItem.fromJson(Map<String, dynamic>.from(decoded));
      final runtime = await runtimeFor(module);
      Episode? episode;
      final storedEpisodeId = entry.episodeId.trim();
      if (storedEpisodeId.isNotEmpty) {
        episode = Episode(
          id: storedEpisodeId,
          title: '',
          season: entry.season ?? 1,
          number: entry.episodeNumber ?? 0,
        );
      } else {
        // Old rows: best-effort parse.
        final parts = entry.key.split(':');
        if (parts.length >= 3) {
          final epId = parts.last == 'dub' || parts.last == 'original'
              ? parts[parts.length - 2]
              : parts.last;
          if (epId.isNotEmpty) episode = Episode(id: epId, title: '');
        }
      }
      final sources = await runtime.sources(item, episode: episode);
      if (sources.isEmpty) return null;
      final wantedAudio = entry.audio.trim().toLowerCase();
      var pool = sources;
      if (wantedAudio.isNotEmpty) {
        final sameAudio = sources
            .where((s) => (s.audio.trim().isEmpty ? 'original' : s.audio) == wantedAudio)
            .toList(growable: false);
        if (sameAudio.isNotEmpty) pool = sameAudio;
      }
      var chosen = pool.first;
      for (final s in pool) {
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

  Future<void> deleteSearchHistory(String query) =>
      db.deleteSearchHistory(query);

  Future<void> clearSearchHistory() => db.clearSearchHistory();

  Future<void> saveSearchSelection(
      Set<String> plugins, Set<String> types) async {
    await setSetting('search.selectedPlugins', plugins.join(','));
    await setSetting('search.selectedTypes', types.join(','));
  }

  /// The compact downloads layout, unless this device turned it off.
  bool get downloadsV2 => kDownloadsV2 && settings['downloads.v2'] != '0';

  /// Multi-select on the Downloads screen.
  bool get downloadsMultiSelect =>
      kDownloadsMultiSelect && settings['downloads.multiSelect'] != '0';

  /// Playback resilience (retries, fallback, tolerant buffering).
  bool get playerResilience =>
      kPlayerResilience && settings['player.resilience'] != '0';

  /// Ask which source before playing (default OFF): auto-play otherwise.
  bool get askSourceBeforePlay => settings['player.askSource'] == '1';

  /// Data saver: prefer lower-quality sources when enabled.
  bool get dataSaver => settings['player.dataSaver'] == '1';
  String get preferredAudioLang => settings[_kPlayerAudioLang] ?? '';
  String get preferredSubtitleLang => settings[_kPlayerSubtitleLang] ?? '';

  /// The track chosen for this series last time (looked up by title, so it
  /// carries to the next episode), falling back to the global preference.
  String audioLangFor(String moduleId, String itemId) {
    for (final entry in continueWatchingList) {
      if (entry.moduleId != moduleId || entry.itemId != itemId) continue;
      final saved = (entry.audioLang ?? '').trim();
      if (saved.isNotEmpty) return saved;
      break;
    }
    return preferredAudioLang;
  }

  String subtitleLangFor(String moduleId, String itemId) {
    for (final entry in continueWatchingList) {
      if (entry.moduleId != moduleId || entry.itemId != itemId) continue;
      final saved = (entry.subtitleLang ?? '').trim();
      if (saved.isNotEmpty) return saved;
      break;
    }
    return preferredSubtitleLang;
  }

  Future<List<DownloadedSubtitle>> downloadedSubtitles(String key) async {
    final raw = settings['subtitles.$key'];
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(DownloadedSubtitle.fromJson)
          .where((s) => File(s.path).existsSync())
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<void> registerDownloadedSubtitle(
    String key,
    DownloadedSubtitle subtitle,
  ) async {
    final current = await downloadedSubtitles(key);
    final next = <DownloadedSubtitle>[...current, subtitle];
    await setSetting(
      'subtitles.$key',
      jsonEncode(next.map((s) => s.toJson()).toList(growable: false)),
    );
  }

  /// Landscape-on-open is the default; only an explicit '1' follows the
  /// phone. Users who already stored a value keep it.
  bool get playerAutoRotate => settings[_kPlayerAutoRotate] == '1';
  bool get playerAutoplayNext => settings[_kPlayerAutoplayNext] != '0';
  int get playerSkipIntroSeconds =>
      int.tryParse(settings[_kPlayerSkipIntro] ?? '') ?? 0;
  double get playerHoldSpeed =>
      double.tryParse(settings[_kPlayerHoldSpeed] ?? '') ?? 2.0;

  /// 'auto' (auto-safe), 'hardware' (mediacodec-copy) or 'software' (no).
  /// Switching to software after a black picture is remembered here.
  String get playerHwdec => settings[_kPlayerHwdec] ?? 'auto';
  String get playerSubtitleSize => settings[_kPlayerSubtitleSize] ?? 'medium';
  bool get playerSubtitleBg => settings[_kPlayerSubtitleBg] != '0';

  /// Safe resume: never discard a partial download unless the user asks.
  bool get safeResume => kSafeResume && settings['downloads.safeResume'] != '0';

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
    var normalized = value;
    if (key == _kRepositoryUrl || key == _kSecondaryRepositoryUrl) {
      normalized = normalizeRepositoryUrl(value);
    }
    await db.setSetting(key, normalized);
    settings = await db.allSettings();
    if (key.startsWith('stremio.')) _dropStremioRuntimes();
    notifyListeners();
  }

  void _dropStremioRuntimes() {
    final ids = _runtimes.keys.where(StremioRef.isModuleId).toList();
    for (final id in ids) {
      final runtime = _runtimes.remove(id);
      _runtimeOrder.remove(id);
      if (identical(_runtime, runtime)) _runtime = null;
    }
  }

  /// Resolves the folder every local export (backup, crash log, diagnostics)
  /// writes to: `<chosen download folder>/Vesper Backups/`. Never silently
  /// falls back to private storage.
  Future<Directory> exportDir() async {
    final base = downloadDir.trim().isEmpty
        ? (await getApplicationDocumentsDirectory()).path
        : downloadDir.trim();
    final dir = Directory(p.join(base, 'Vesper Backups'));
    if (!await dir.exists()) await dir.create(recursive: true);
    // Verify writability.
    final probe = File(p.join(dir.path, '.write-test'));
    await probe.writeAsString('ok');
    await probe.delete();
    return dir;
  }

  /// Writes a JSON backup (schema v2) to the chosen download folder and
  /// returns its path. Atomic write + re-read validation.
  Future<String> exportBackup() async {
    final dir = await exportDir();
    final now = DateTime.now();
    final stamp = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}_'
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}';
    final data = <String, dynamic>{
      'version': 2,
      'exportedAt': now.toIso8601String(),
      'appVersion': appVersion,
      'includeApiKeys': false,
      'settings': settings,
      'plugins': installed
          .map((m) => {
                'moduleId': m.moduleId,
                'name': m.name,
                'version': m.version,
                'enabled': m.enabled,
                'pinned': m.pinned,
                'installPath': m.installPath,
              })
          .toList(),
      'library': library
          .map((e) => {
                'key': e.key,
                'moduleId': e.moduleId,
                'title': e.title,
                'poster': e.poster,
                'payload': e.payload,
                'createdAt': e.addedAt.toIso8601String(),
              })
          .toList(),
      'progress': (await db.allProgress())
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
                'hidden': e.hidden,
                'completed': e.completed,
                'updatedAt': e.updatedAt.toIso8601String(),
              })
          .toList(),
      'downloads': downloadList
          .map((e) => {
                'key': e.key,
                'moduleId': e.moduleId,
                'title': e.title,
                'quality': e.quality,
                'status': e.status,
                'bytesDone': e.bytesDone,
                'bytesTotal': e.bytesTotal,
                'localPath': e.localPath,
                'poster': e.poster,
                'payload': e.payload,
              })
          .toList(),
      'searchHistory': (await db.searchHistoryEntries())
          .map((e) => {
                'query': e.query,
                'normalized': e.normalized,
                'searchedAt': e.searchedAt.toIso8601String(),
                'useCount': e.useCount,
              })
          .toList(),
    };
    final json = const JsonEncoder.withIndent('  ').convert(data);
    final tmp = File(p.join(dir.path, 'vesper_backup_$stamp.json.tmp'));
    await tmp.writeAsString(json);
    final finalFile = File(p.join(dir.path, 'vesper_backup_$stamp.json'));
    if (await finalFile.exists()) await finalFile.delete();
    await tmp.rename(finalFile.path);
    // validate
    final check = jsonDecode(await finalFile.readAsString());
    if (check is! Map || check['version'] != 2) {
      throw const FormatException('Backup validation failed.');
    }
    // latest copy
    final latest = File(p.join(dir.path, 'vesper_backup_latest.json'));
    if (await latest.exists()) await latest.delete();
    await finalFile.copy(latest.path);
    // keep newest 10
    final backups = dir
        .listSync()
        .whereType<File>()
        .where((f) =>
            p.basename(f.path).startsWith('vesper_backup_') &&
            f.path.endsWith('.json') &&
            !f.path.endsWith('latest.json'))
        .toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    for (var i = 10; i < backups.length; i++) {
      try {
        await backups[i].delete();
      } catch (e, s) {
        AppLog.caught('delete old backups', e, s);
      }
    }
    await db.setSetting('lastBackupAt', now.toIso8601String());
    settings = await db.allSettings();
    notifyListeners();
    return finalFile.path;
  }

  /// Restores settings, library and progress from a backup file produced by
  /// [exportBackup]. Downloads themselves are not re-fetched.
  ///
  /// Throws [FormatException] when the file is not a valid Vesper backup so the
  /// caller can show a useful error instead of silently doing nothing.
  Future<String> importBackup(File file) async {
    final raw = await file.readAsString();
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Backup file is not a JSON object.');
    }
    final version = decoded['version'];
    if (version is! int) {
      throw FormatException('Unsupported backup version: $version');
    }
    if (version > backupFormatVersion) {
      throw const FormatException('This backup is from a newer app version.');
    }
    if (version < 1) {
      throw FormatException('Unsupported backup version: $version');
    }
    // machine-specific: don't overwrite downloadDir with unusable path.
    var settingsCount = 0;
    var titlesCount = 0;
    final s = decoded['settings'];
    if (s is Map) {
      for (final entry in s.entries) {
        final key = entry.key.toString();
        if (key == 'downloadDir') {
          final v = entry.value.toString();
          if (v.isNotEmpty) {
            final d = Directory(v);
            if (!await d.exists()) continue;
          }
        }
        if (key == 'lastBackupAt') continue;
        await db.setSetting(key, entry.value.toString());
        settingsCount++;
      }
    }
    // apply download concurrency to live service
    downloads.maxConcurrentDownloads = downloadConcurrency;
    final lib = version == 1 ? decoded['library'] : decoded['library'];
    if (lib is List) {
      for (final row in lib.whereType<Map>()) {
        await db.saveItem(
          key: (row['key'] ?? '').toString(),
          moduleId: (row['moduleId'] ?? '').toString(),
          title: (row['title'] ?? '').toString(),
          poster: row['poster']?.toString(),
          payload: (row['payload'] ?? '{}').toString(),
        );
        titlesCount++;
      }
    }
    final progressRows =
        version == 2 ? decoded['progress'] : decoded['continueWatching'];
    if (progressRows is List) {
      for (final row in progressRows.whereType<Map>()) {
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
          completed: row['completed'] == true,
        );
        if (row['hidden'] == true) {
          await db.hideFromContinueWatching((row['key'] ?? '').toString());
        }
      }
    }
    final dl = decoded['downloads'];
    if (dl is List) {
      for (final row in dl.whereType<Map>()) {
        // metadata only; re-link if file exists
        final lp = row['localPath']?.toString();
        final status = (lp != null && lp.isNotEmpty && File(lp).existsSync())
            ? 'done'
            : (row['status']?.toString() ?? 'queued');
        await db.enqueueDownload(DownloadEntry(
          key: (row['key'] ?? '').toString(),
          moduleId: (row['moduleId'] ?? '').toString(),
          title: (row['title'] ?? '').toString(),
          url: '',
          kind: 'file',
          createdAt: DateTime.now(),
          quality: row['quality']?.toString() ?? 'auto',
          bytesDone: (row['bytesDone'] as num?)?.toInt() ?? 0,
          bytesTotal: (row['bytesTotal'] as num?)?.toInt() ?? 0,
          localPath: lp,
          poster: row['poster']?.toString(),
          payload: (row['payload'] ?? '{}').toString(),
          status: status,
        ));
      }
    }
    final sh = decoded['searchHistory'];
    if (sh is List) {
      for (final row in sh.whereType<Map>()) {
        await db.addSearchHistory(
          (row['query'] ?? '').toString(),
          cacheKey: null,
        );
      }
    }
    settings = await db.allSettings();
    library = await db.savedItems();
    continueWatchingList = await db.continueWatching();
    downloadList = await db.downloads();
    notifyListeners();
    return 'Restored $titlesCount titles, $settingsCount settings';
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

  Future<void> addRepositorySource(String url) async {
    final normalized = normalizeRepositoryUrl(url);
    if (!isValidRepositoryUrl(normalized)) {
      throw ArgumentError('Invalid repository URL: $url');
    }
    final existing = decodeRepositorySources(settings[_kRepositorySources]);
    if (existing.any((s) => s.normalizedUrl == normalized)) return;
    final updated = <RepositorySource>[
      ...existing,
      RepositorySource(url: normalized, enabled: true),
    ];
    await setSetting(_kRepositorySources, encodeRepositorySources(updated));
    await refreshCatalogue();
  }

  Future<void> removeRepositorySource(String url) async {
    final normalized = normalizeRepositoryUrl(url);
    final existing = decodeRepositorySources(settings[_kRepositorySources]);
    final updated = existing
        .where((s) => s.normalizedUrl != normalized)
        .toList(growable: false);
    await setSetting(_kRepositorySources, encodeRepositorySources(updated));
    await refreshCatalogue();
  }

  Future<void> setRepositorySourceEnabled(String url, bool enabled) async {
    final normalized = normalizeRepositoryUrl(url);
    final existing = decodeRepositorySources(settings[_kRepositorySources]);
    final updated = existing
        .map((s) =>
            s.normalizedUrl == normalized ? s.copyWith(enabled: enabled) : s)
        .toList(growable: false);
    await setSetting(_kRepositorySources, encodeRepositorySources(updated));
    await refreshCatalogue();
  }

  Future<CatalogueSnapshot> testRepository(String url) async {
    final normalized = normalizeRepositoryUrl(url);
    if (!isValidRepositoryUrl(normalized)) {
      throw ArgumentError('Invalid repository URL: $url');
    }
    final snap = await catalogue.load(
      normalized,
      sourceUrl: normalized,
      sourceName: 'Tested repository',
      sourceIsPrimary: false,
    );
    _catalogueCache[normalized] = snap;
    return snap;
  }

  String repositoryDiagnostics() {
    final buffer = StringBuffer()..writeln('Repository sources');
    for (final status in repositorySourceStatuses) {
      buffer.writeln(
        '${status.url} · ${status.name.isEmpty ? 'unknown' : status.name} · '
        '${status.moduleCount} modules · '
        '${status.error ?? 'OK'}',
      );
    }
    if (snapshot != null) {
      buffer.writeln('merged modules: ${snapshot!.modules.length}');
      buffer.writeln('warnings: ${snapshot!.warnings.length}');
    }
    return buffer.toString();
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
