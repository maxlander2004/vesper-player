import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../db/app_database.dart';
import '../models.dart';
import 'plugin.dart';

class ModulePlugin implements Plugin {
  ModulePlugin({
    required this.module,
    required this.state,
  });

  final InstalledModule module;
  final AppState state;

  @override
  String get id => module.moduleId;

  @override
  String get name => module.name;

  @override
  IconData get icon => Icons.extension;

  @override
  String get lang => 'en';

  @override
  bool get hasQuickSearch => true;

  @override
  Set<String> get supportedTypes {
    final ct = module.contentType.toLowerCase();
    if (ct == 'anime') return const {'anime', 'series'};
    if (ct == 'image') return const {'movie'};
    return const {'movie', 'series'};
  }

  @override
  Future<List<HomeSection>> getHomeSections() =>
      state.withRuntime(module, (runtime) => runtime.homeSections());

  @override
  Future<List<MediaItem>> search(String query, {int page = 1}) =>
      state.withRuntime(module, (runtime) => runtime.search(query, page: page));
}
