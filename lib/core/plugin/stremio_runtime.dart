import '../db/app_database.dart';
import '../models.dart';
import '../module/module_runtime.dart';
import 'plugin.dart';
import 'stremio_addon.dart';
import 'stremio_service.dart';

/// [ModuleRuntime] backed by the Stremio JSON add-on protocol instead of a
/// WebView. Used for Home items from Stremio catalog add-ons so detail, play
/// and download screens keep their existing code paths.
class StremioModuleRuntime implements ModuleRuntime {
  StremioModuleRuntime({
    required this.addon,
    required this.service,
    this.streamAddons = const <StremioAddonSource>[],
    this.allowOutOfRange = false,
  });

  final StremioAddonSource addon;
  final StremioService service;
  final List<StremioAddonSource> streamAddons;
  final bool allowOutOfRange;

  @override
  Future<void> load(InstalledModule module) async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<List<MediaItem>> home({int page = 1}) async {
    final sections = await service.homeSectionsForAddon(addon);
    final out = <MediaItem>[];
    for (final section in sections) {
      for (final item in section.items) {
        out.add(_mediaFromContent(item));
      }
    }
    return out;
  }

  @override
  Future<List<HomeSection>> homeSections({int page = 1}) =>
      service.homeSectionsForAddon(addon);

  @override
  Future<List<MediaItem>> liveChannels() async => const <MediaItem>[];

  @override
  Future<List<HomeSection>> liveSections({int page = 1}) async =>
      const <HomeSection>[];

  @override
  Future<List<MediaItem>> search(String query, {int page = 1}) =>
      service.search(source: addon, query: query);

  @override
  Future<MediaDetail> detail(MediaItem item) =>
      service.detail(source: addon, item: item);

  @override
  Future<List<StreamSource>> sources(MediaItem item, {Episode? episode}) async {
    final ref = StremioRef.decode(item.id);
    if (ref == null) return const <StreamSource>[];
    String streamId;
    if (ref.type == 'movie') {
      streamId = ref.itemId;
    } else if (episode != null &&
        episode.id.trim().isNotEmpty &&
        !StremioRef.isRef(episode.id)) {
      streamId = episode.id.trim();
    } else {
      streamId = ref.itemId;
    }
    return service.sourcesForItem(
      addon: addon,
      type: ref.type,
      id: streamId,
      allowOutOfRange: allowOutOfRange,
      extraAddons: streamAddons,
    );
  }

  @override
  Future<List<String>> images(MediaItem item) async => const <String>[];

  @override
  String get describe => 'Stremio add-on ${addon.name}';

  MediaItem _mediaFromContent(ContentItem item) {
    final ref = StremioRef.decode(item.id);
    return MediaItem(
      id: item.id,
      title: item.title,
      subtitle: item.subtitle,
      poster: item.poster,
      payload: <String, dynamic>{
        'id': item.id,
        'href': item.id,
        'title': item.title,
        'type': ref?.type ?? item.type,
      },
    );
  }
}
