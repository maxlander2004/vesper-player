import 'package:shared_preferences/shared_preferences.dart';

class LiveFavorites {
  static const _key = 'live_favorite_channel_ids';

  static Future<Set<String>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_key) ?? const <String>[]).toSet();
  }

  static Future<void> save(Set<String> ids) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, ids.toList(growable: false));
  }

  static Future<bool> toggle(String id) async {
    final ids = await load();
    final added = !ids.contains(id);
    if (added) {
      ids.add(id);
    } else {
      ids.remove(id);
    }
    await save(ids);
    return added;
  }
}
