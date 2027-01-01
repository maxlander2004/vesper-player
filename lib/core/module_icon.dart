import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Resolves a module icon URL: uses the published icon URL when present, else
/// fetches the module's own site and reads apple-touch-icon, og:image or
/// favicon.ico. The result is cached on the phone for instant later loads.
class ModuleIconResolver {
  ModuleIconResolver._();

  static final Map<String, Future<String?>> _inflight = <String, Future<String?>>{};

  static Future<String?> resolve({
    required String iconUrl,
    String siteUrl = '',
  }) {
    if (iconUrl.trim().isNotEmpty) {
      return Future<String?>.value(iconUrl.trim());
    }
    final site = siteUrl.trim();
    if (site.isEmpty) return Future<String?>.value(null);
    return _inflight.putIfAbsent(site, () => _resolve(site));
  }

  static Future<String?> _resolve(String site) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'module_icon_$site';
    final cached = prefs.getString(key);
    if (cached != null && cached.trim().isNotEmpty) return cached.trim();

    final uri = Uri.tryParse(site);
    if (uri == null || uri.host.isEmpty) return null;
    final origin = '${uri.scheme}://${uri.host}';

    String? candidate;
    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 8),
        responseType: ResponseType.plain,
      ));
      final resp = await dio.get<String>(site);
      final html = resp.data ?? '';
      candidate = _extract(html, site, const <String>[
        'apple-touch-icon',
      ]);
      if (candidate == null) {
        candidate = _metaContent(html, 'og:image', site);
      }
    } on Object {
      // Fall through to favicon.ico.
    }
    candidate ??= '$origin/favicon.ico';

    // Verify the candidate actually serves an image.
    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 8),
      ));
      final head = await dio.head<void>(candidate);
      final ct = head.headers.value('content-type') ?? '';
      if (head.statusCode != null &&
          head.statusCode! >= 400 &&
          candidate != '$origin/favicon.ico') {
        candidate = '$origin/favicon.ico';
      } else if (!ct.toLowerCase().startsWith('image/') &&
          !candidate.toLowerCase().endsWith('.ico') &&
          candidate != '$origin/favicon.ico') {
        candidate = '$origin/favicon.ico';
      }
    } on Object {
      candidate = '$origin/favicon.ico';
    }

    if (candidate != null && candidate.trim().isNotEmpty) {
      await prefs.setString(key, candidate.trim());
    }
    return candidate?.trim();
  }

  static String? _extract(String html, String base, List<String> rels) {
    for (final rel in rels) {
      // <link rel="apple-touch-icon" href="...">
      var m = RegExp(
        '<link[^>]+rel=["\\x27][^"\\x27]*' + rel + r'[^"\\x27]*["\\x27][^>]*href=["\\x27]([^"\\x27]+)["\\x27]',
        caseSensitive: false,
      ).firstMatch(html);
      m ??= RegExp(
        '<link[^>]+href=["\\x27]([^"\\x27]+)["\\x27][^>]*rel=["\\x27][^"\\x27]*' + rel + r'[^"\\x27]*["\\x27]',
        caseSensitive: false,
      ).firstMatch(html);
      if (m != null) {
        final href = m.group(1)!;
        return _abs(base, href);
      }
    }
    return null;
  }

  static String? _metaContent(String html, String property, String base) {
    RegExpMatch? m = RegExp(
      '<meta[^>]+property=["\\x27]' + property + r'["\\x27][^>]*content=["\\x27]([^"\\x27]+)["\\x27]',
      caseSensitive: false,
    ).firstMatch(html);
    m ??= RegExp(
      '<meta[^>]+content=["\\x27]([^"\\x27]+)["\\x27][^>]*property=["\\x27]' + property + r'["\\x27]',
      caseSensitive: false,
    ).firstMatch(html);
    if (m == null) return null;
    return _abs(base, m.group(1)!);
  }

  static String _abs(String base, String href) {
    final h = href.trim();
    final u = Uri.tryParse(h);
    if (u != null && u.hasScheme) return h;
    final b = Uri.tryParse(base);
    if (b == null) return h;
    return b.resolve(h).toString();
  }
}

/// A small widget that shows a module's icon, resolving and caching it.
class ModuleIcon extends StatefulWidget {
  const ModuleIcon({super.key, this.iconUrl = '', this.siteUrl = '', this.size = 18});

  final String iconUrl;
  final String siteUrl;
  final double size;

  @override
  State<ModuleIcon> createState() => _ModuleIconStatePublic();
}

class _ModuleIconStatePublic extends State<ModuleIcon> {
  late Future<String?> _future;

  @override
  void initState() {
    super.initState();
    _future = ModuleIconResolver.resolve(
      iconUrl: widget.iconUrl,
      siteUrl: widget.siteUrl,
    );
  }

  @override
  void didUpdateWidget(covariant ModuleIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.iconUrl != widget.iconUrl ||
        oldWidget.siteUrl != widget.siteUrl) {
      _future = ModuleIconResolver.resolve(
        iconUrl: widget.iconUrl,
        siteUrl: widget.siteUrl,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _future,
      builder: (context, snap) {
        final url = snap.data;
        if (url == null || url.isEmpty) {
          return CircleAvatar(
            radius: 14,
            backgroundColor: const Color(0xFF1C1E27),
            child: Icon(Icons.extension, size: widget.size),
          );
        }
        return CircleAvatar(
          radius: 14,
          backgroundColor: const Color(0xFF1C1E27),
          backgroundImage: NetworkImage(url),
          onBackgroundImageError: (_, __) {},
        );
      },
    );
  }
}
