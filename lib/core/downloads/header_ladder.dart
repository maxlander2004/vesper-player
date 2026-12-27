import 'package:shared_preferences/shared_preferences.dart';

import '../log.dart';

/// Winning header profile cache keyed by 'pluginId|host'.
class HeaderLadder {
  static final Map<String, int> _cache = <String, int>{};
  static bool _loaded = false;

  static Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        if (!key.startsWith('hl:')) continue;
        final idx = prefs.getInt(key);
        if (idx != null) _cache[key.substring(3)] = idx;
      }
    } catch (e, s) {
      AppLog.caught('read the saved header profile', e, s);
    }
  }

  static Future<void> _save(String key, int idx) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('hl:$key', idx);
    } catch (e, s) {
      AppLog.caught('save the winning header profile', e, s);
    }
  }

  static String cacheKey(String pluginId, String host) => '$pluginId|$host';

  /// Headers advertised by a Stremio add-on's
  /// `behaviorHints.proxyHeaders.request`, with canonical header names.
  static Map<String, String> fromProxyHints(Map<String, dynamic>? behaviorHints) {
    if (behaviorHints == null) return const <String, String>{};
    final proxy = behaviorHints['proxyHeaders'];
    Object? raw;
    if (proxy is Map) raw = proxy['request'];
    raw ??= behaviorHints['headers'];
    if (raw is! Map) return const <String, String>{};
    final out = <String, String>{};
    raw.forEach((key, value) {
      final k = key.toString().trim();
      final v = value?.toString().trim() ?? '';
      if (k.isEmpty || v.isEmpty) return;
      out[_canonicalHeader(k)] = v;
    });
    return out;
  }

  static String _canonicalHeader(String name) {
    switch (name.toLowerCase()) {
      case 'referer':
        return 'Referer';
      case 'origin':
        return 'Origin';
      case 'user-agent':
        return 'User-Agent';
      case 'cookie':
        return 'Cookie';
      case 'authorization':
        return 'Authorization';
      case 'accept':
        return 'Accept';
      case 'accept-language':
        return 'Accept-Language';
      default:
        return name;
    }
  }

  static int? cachedIndex(String pluginId, String host) => _cache[cacheKey(pluginId, host)];

  static Future<void> recordWin(String pluginId, String host, int index) async {
    await _load();
    _cache[cacheKey(pluginId, host)] = index;
    await _save(cacheKey(pluginId, host), index);
  }

  /// Build the ordered list of header profiles to try.
  static List<Map<String, String>> buildProfiles({
    required Map<String, String> pluginHeaders,
    String? pageUrl,
    required String requestUrl,
    String pluginBaseUrl = '',
  }) {
    final profiles = <Map<String, String>>[];
    final uri = Uri.tryParse(requestUrl);
    final origin = (uri != null && uri.host.isNotEmpty)
        ? '${uri.scheme}://${uri.host}'
        : '';

    // P1: exactly plugin headers (no defaults).
    profiles.add(Map<String, String>.from(pluginHeaders));

    // P2: plugin headers + Referer/Origin = plugin site / page url.
    final p2 = Map<String, String>.from(pluginHeaders);
    final siteUrl = (pageUrl != null && pageUrl.trim().isNotEmpty)
        ? pageUrl.trim()
        : (pluginBaseUrl.isNotEmpty ? pluginBaseUrl : null);
    if (siteUrl != null) {
      final su = Uri.tryParse(siteUrl);
      if (su != null && su.host.isNotEmpty) {
        p2.putIfAbsent('Referer', () => siteUrl);
        p2.putIfAbsent('Origin', () => '${su.scheme}://${su.host}');
      }
    }
    profiles.add(p2);

    // P3: Referer/Origin = playlist's own origin (scheme://host/).
    final p3 = Map<String, String>.from(pluginHeaders);
    if (origin.isNotEmpty) {
      p3['Referer'] = '$origin/';
      p3['Origin'] = origin;
    }
    profiles.add(p3);

    // P4: no Referer/Origin, mobile Chrome UA.
    final p4 = Map<String, String>.from(pluginHeaders);
    p4.removeWhere((k, _) => k.toLowerCase() == 'referer' || k.toLowerCase() == 'origin');
    p4['User-Agent'] =
        'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';
    profiles.add(p4);

    // P5: desktop Chrome UA with best referer from above.
    final p5 = Map<String, String>.from(pluginHeaders);
    // pick best referer: pageUrl > pluginBaseUrl > origin
    String? bestRef;
    if (siteUrl != null && siteUrl.isNotEmpty) {
      bestRef = siteUrl;
    } else if (origin.isNotEmpty) {
      bestRef = '$origin/';
    }
    if (bestRef != null) {
      p5['Referer'] = bestRef;
      final ru = Uri.tryParse(bestRef);
      if (ru != null && ru.host.isNotEmpty) p5['Origin'] = '${ru.scheme}://${ru.host}';
    }
    p5['User-Agent'] =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
    profiles.add(p5);

    // Ensure UA present on P1/P2/P3 if missing.
    for (final p in profiles) {
      p.putIfAbsent('User-Agent',
          () => 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36');
    }
    return profiles;
  }

}
