import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../models.dart';
import 'plugin.dart';
import 'stremio_addon.dart';

/// [Plugin] wrapper so enabled Stremio Home add-ons participate in
/// [PluginManager] and the plugin router like any other source.
class StremioPlugin implements Plugin {
  StremioPlugin({required this.addon, required this.state});

  final StremioAddonSource addon;
  final AppState state;

  @override
  String get id => StremioRef.moduleIdFor(addon.id);

  @override
  String get name => addon.name.trim().isNotEmpty ? addon.name.trim() : state.stremioLabel(addon);

  @override
  IconData get icon => Icons.ondemand_video;

  @override
  String get lang => 'en';

  @override
  Set<String> get supportedTypes => const <String>{'movie', 'series'};

  @override
  bool get hasQuickSearch => true;

  @override
  Future<List<HomeSection>> getHomeSections() =>
      state.loadStremioHomeForAddon(addon);

  @override
  Future<List<MediaItem>> search(String query, {int page = 1}) =>
      state.stremio.search(source: addon, query: query);
}
