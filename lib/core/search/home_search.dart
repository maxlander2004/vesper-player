import '../plugin/plugin.dart';
import '../models.dart';
import 'search_engine.dart';

Future<List<MediaItem>> searchHomeSource(
  Plugin plugin,
  String query, {
  int page = 1,
}) =>
    plugin.search(query, page: page).timeout(kSearchTimeout);