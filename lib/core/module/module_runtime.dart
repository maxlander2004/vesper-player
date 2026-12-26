import '../db/app_database.dart';
import '../models.dart';
import '../plugin/plugin.dart';

/// What the UI needs from a module, independent of how that module runs.
///
/// Everything above this interface only knows about [MediaItem],
/// [MediaDetail] and [StreamSource]. If Contract V4 turns out to be DEX, a
/// second implementation can replace [QuickJsModuleRuntime] without touching a
/// screen.
abstract class ModuleRuntime {
  Future<void> load(InstalledModule module);
  Future<void> dispose();

  Future<List<MediaItem>> home({int page = 1});

  /// Section-aware variant of [home]. Default implementation wraps the flat
  /// list into a single section so older runtimes keep working.
  Future<List<HomeSection>> homeSections({int page = 1}) async {
    final items = await home(page: page);
    return <HomeSection>[
      HomeSection(
        title: 'Home',
        items: items.map(contentFromMedia).toList(growable: false),
      ),
    ];
  }

  /// Live TV channels from the module, if it has any. Defaults to empty so
  /// runtimes without live support keep working.
  Future<List<MediaItem>> liveChannels() async => const <MediaItem>[];

  /// Section-aware live feed for a module, shown in the Live tab the way Home
  /// shows a module feed. Defaults to wrapping [liveChannels] in one section.
  Future<List<HomeSection>> liveSections({int page = 1}) async {
    final items = await liveChannels();
    if (items.isEmpty) return const <HomeSection>[];
    return <HomeSection>[
      HomeSection(
        title: 'Live',
        items: items.map(contentFromMedia).toList(growable: false),
      ),
    ];
  }

  Future<List<MediaItem>> search(String query, {int page = 1});
  Future<MediaDetail> detail(MediaItem item);
  Future<List<StreamSource>> sources(MediaItem item, {Episode? episode});

  /// Optional list of image URLs for image/manga content. Defaults to empty
  /// so runtimes that do not support images keep working.
  Future<List<String>> images(MediaItem item) async => const <String>[];

  /// One line describing how this runtime is executing the module, shown in
  /// the Modules screen so the state is never a mystery.
  String get describe;
}

class ModuleRuntimeException implements Exception {
  ModuleRuntimeException(this.message, {this.code = 'module_error'});

  /// Used for the honest answer: this client cannot run the module yet.
  ModuleRuntimeException.unimplemented(this.message) : code = 'unimplemented';

  final String message;
  final String code;

  @override
  String toString() => message;
}
