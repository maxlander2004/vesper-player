import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/core/db/app_database.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/module/module_runtime.dart';

/// A scripted module runtime for flow tests: no WebView, no network.
class FakeModuleRuntime extends ModuleRuntime {
  FakeModuleRuntime({
    this.searchResults = const <MediaItem>[],
    this.detailResult,
    this.detailError,
    this.sourcesFor,
    this.searchError,
  });

  List<MediaItem> searchResults;
  MediaDetail? detailResult;
  Object? detailError;
  Object? searchError;
  Future<List<StreamSource>> Function(MediaItem item, Episode? episode)?
      sourcesFor;

  int searchCalls = 0;
  int detailCalls = 0;
  final List<Episode?> sourceEpisodes = <Episode?>[];

  @override
  Future<void> load(InstalledModule module) async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<List<MediaItem>> home({int page = 1}) async => const <MediaItem>[];

  @override
  Future<List<MediaItem>> search(String query, {int page = 1}) async {
    searchCalls++;
    final error = searchError;
    if (error != null) throw error;
    return searchResults;
  }

  @override
  Future<MediaDetail> detail(MediaItem item) async {
    detailCalls++;
    final error = detailError;
    if (error != null) throw error;
    final result = detailResult;
    if (result != null) return result;
    return MediaDetail(item: item);
  }

  @override
  Future<List<StreamSource>> sources(MediaItem item, {Episode? episode}) async {
    sourceEpisodes.add(episode);
    final callback = sourcesFor;
    if (callback == null) return const <StreamSource>[];
    return callback(item, episode);
  }

  @override
  String get describe => 'fake module';
}

/// An [AppState] whose modules are scripted runtimes. Only the paths needed by
/// flow tests are active; nothing touches the database or the network.
class FakeAppState extends AppState {
  FakeAppState({
    required List<InstalledModule> modules,
    required Map<String, ModuleRuntime> runtimes,
    Map<String, String> settings = const <String, String>{},
    this.saveProgressCalls = 0,
  })  : _runtimes = runtimes,
        _saveProgressLog = <Map<String, Object?>>[] {
    installed = modules;
    sourcesLoaded = true;
    this.settings = Map<String, String>.from(settings);
  }

  final Map<String, ModuleRuntime> _runtimes;
  final List<Map<String, Object?>> _saveProgressLog;
  int saveProgressCalls;

  List<Map<String, Object?>> get saveProgressLog => _saveProgressLog;

  @override
  Future<ModuleRuntime> runtimeFor(InstalledModule module) async {
    final runtime = _runtimes[module.moduleId];
    if (runtime == null) {
      throw ModuleRuntimeException('No fake runtime for ${module.moduleId}');
    }
    return runtime;
  }

  @override
  Future<T> withRuntime<T>(
    InstalledModule module,
    Future<T> Function(ModuleRuntime runtime) body,
  ) async {
    return body(await runtimeFor(module));
  }

  @override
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
    saveProgressCalls++;
    _saveProgressLog.add(<String, Object?>{
      'moduleId': moduleId,
      'itemId': itemId,
      'positionMs': positionMs,
      'episodeId': episodeId,
      'season': season,
      'episodeNumber': episodeNumber,
    });
  }
}

InstalledModule fakeModule(
  String id, {
  String name = 'Module',
  String contentType = 'series',
}) =>
    InstalledModule(
      moduleId: id,
      familyId: id,
      name: name,
      version: '1.0.0',
      contentType: contentType,
      installPath: '/nonexistent/$id',
      installedAt: DateTime.fromMillisecondsSinceEpoch(0),
    );
