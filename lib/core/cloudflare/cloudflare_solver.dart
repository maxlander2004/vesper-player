import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../db/app_database.dart';
import '../log.dart';

/// One cookie kept for a Cloudflare-protected domain.
class CloudflareCookie {
  const CloudflareCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.expires,
  });

  final String name;
  final String value;
  final String domain;
  final DateTime expires;

  bool get isExpired => DateTime.now().isAfter(expires);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'value': value,
        'domain': domain,
        'expires': expires.toIso8601String(),
      };

  factory CloudflareCookie.fromJson(Map<String, dynamic> json) {
    final expiresRaw = json['expires']?.toString();
    DateTime expires;
    try {
      expires = expiresRaw == null
          ? DateTime.now().add(const Duration(minutes: 30))
          : DateTime.parse(expiresRaw);
    } catch (_) {
      expires = DateTime.now().add(const Duration(minutes: 30));
    }
    return CloudflareCookie(
      name: (json['name'] ?? '').toString(),
      value: (json['value'] ?? '').toString(),
      domain: (json['domain'] ?? '').toString(),
      expires: expires,
    );
  }
}

/// Persistent cookie store: memory first, SharedPreferences on disk.
class CloudflareCookieStore {
  CloudflareCookieStore({SharedPreferences? prefs}) : _prefs = prefs;

  static const String _key = 'cloudflare.cookies.v1';

  SharedPreferences? _prefs;
  final Map<String, List<CloudflareCookie>> _memory =
      <String, List<CloudflareCookie>>{};

  Future<SharedPreferences> _prefsInstance() async {
    _prefs ??= await SharedPreferences.getInstance();
    return _prefs!;
  }

  String _norm(String domain) => domain.trim().toLowerCase();

  Future<List<CloudflareCookie>> load(String domain) async {
    final key = _norm(domain);
    final cached = _memory[key];
    if (cached != null) {
      return cached.where((c) => !c.isExpired).toList(growable: false);
    }
    try {
      final prefs = await _prefsInstance();
      final raw = prefs.getString(_key);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final list = decoded[key];
          if (list is List) {
            final cookies = list
                .whereType<Map>()
                .map((e) => CloudflareCookie.fromJson(
                      Map<String, dynamic>.from(e),
                    ))
                .where((c) => !c.isExpired)
                .toList(growable: false);
            _memory[key] = cookies;
            return cookies;
          }
        }
      }
    } catch (error, stack) {
      AppLog.caught('load Cloudflare cookies', error, stack);
    }
    _memory[key] = const <CloudflareCookie>[];
    return const <CloudflareCookie>[];
  }

  Future<void> save(String domain, List<CloudflareCookie> cookies) async {
    final key = _norm(domain);
    final valid = cookies.where((c) => !c.isExpired).toList(growable: false);
    _memory[key] = valid;
    try {
      final prefs = await _prefsInstance();
      Map<String, dynamic> all = <String, dynamic>{};
      final raw = prefs.getString(_key);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) all = Map<String, dynamic>.from(decoded);
      }
      all[key] = valid.map((c) => c.toJson()).toList(growable: false);
      await prefs.setString(_key, jsonEncode(all));
    } catch (error, stack) {
      AppLog.caught('save Cloudflare cookies', error, stack);
    }
  }

  Future<void> clear(String domain) async {
    final key = _norm(domain);
    _memory.remove(key);
    try {
      final prefs = await _prefsInstance();
      final raw = prefs.getString(_key);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final all = Map<String, dynamic>.from(decoded);
          all.remove(key);
          await prefs.setString(_key, jsonEncode(all));
        }
      }
    } catch (error, stack) {
      AppLog.caught('clear Cloudflare cookies', error, stack);
    }
  }

  /// Test hook: seed memory without disk.
  void seed(String domain, List<CloudflareCookie> cookies) {
    _memory[_norm(domain)] = cookies;
  }

  Map<String, List<CloudflareCookie>> get memory => _memory;
}

/// Detects a Cloudflare challenge in an HTTP response.
class CloudflareChallenge {
  CloudflareChallenge._();

  static const List<String> _markers = <String>[
    'just a moment',
    'cf-chl',
    'cf_chl',
    'challenge-platform',
    'cf-browser-verification',
  ];

  static bool isChallenge({
    required int status,
    Map<String, String>? headers,
    String body = '',
  }) {
    if (status != 403 && status != 503) {
      // A cf-mitigated header can appear on other statuses too.
      final mitigated = headers?['cf-mitigated'] ?? headers?['CF-Mitigated'];
      if (mitigated == null || mitigated.trim().isEmpty) return false;
    }
    final mitigated = headers?['cf-mitigated'] ?? headers?['CF-Mitigated'];
    if (mitigated != null && mitigated.trim().isNotEmpty) return true;
    if (status != 403 && status != 503) return false;
    final lower = body.toLowerCase();
    for (final marker in _markers) {
      if (lower.contains(marker)) return true;
    }
    return false;
  }
}

typedef CloudflareInteractiveSolver = Future<bool> Function(String domain);
typedef CloudflarePassiveLoader = Future<List<CloudflareCookie>> Function(
    String domain);
typedef CloudflareCookieReader = Future<List<CloudflareCookie>> Function(
    String domain);

/// Solves Cloudflare challenges for a domain, keeps cookies per domain, and
/// warms them up in the background.
class CloudflareSolver {
  CloudflareSolver({
    CloudflareCookieStore? store,
    CloudflarePassiveLoader? passiveLoader,
    this.interactiveSolver,
    CloudflareCookieReader? cookieReader,
    this.cookieLifetime = const Duration(minutes: 30),
    this.userAgent =
        'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36',
  })  : store = store ?? CloudflareCookieStore(),
        _passiveLoader = passiveLoader,
        _cookieReader = cookieReader;

  static CloudflareSolver? _instance;
  static CloudflareSolver get instance =>
      _instance ??= CloudflareSolver();

  static void setInstance(CloudflareSolver solver) {
    _instance = solver;
  }

  /// Paused while an app update is downloading, so warm-up does not fight
  /// the download for the main thread.
  static bool warmUpPaused = false;

  final CloudflareCookieStore store;
  final CloudflarePassiveLoader? _passiveLoader;
  CloudflareInteractiveSolver? interactiveSolver;
  final CloudflareCookieReader? _cookieReader;
  final Duration cookieLifetime;
  final String userAgent;

  /// Domains currently being solved, to avoid duplicate work.
  final Set<String> _inFlight = <String>{};

  static const String _declinedKey = 'cloudflare.declined.v1';
  final Set<String> _declined = <String>{};
  bool _declinedLoaded = false;

  Future<void> _ensureDeclinedLoaded() async {
    if (_declinedLoaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_declinedKey);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _declined
            ..clear()
            ..addAll(decoded.map((e) => _norm(e.toString())));
        }
      }
    } catch (error, stack) {
      AppLog.caught('load declined Cloudflare domains', error, stack);
    }
    _declinedLoaded = true;
  }

  bool isDeclined(String domain) {
    return _declined.contains(_norm(domain));
  }

  Future<void> decline(String domain) async {
    final key = _norm(domain);
    if (key.isEmpty) return;
    await _ensureDeclinedLoaded();
    _declined.add(key);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_declinedKey, jsonEncode(_declined.toList()));
    } catch (error, stack) {
      AppLog.caught('save declined Cloudflare domains', error, stack);
    }
  }

  Future<void> clearDeclined(String domain) async {
    final key = _norm(domain);
    await _ensureDeclinedLoaded();
    _declined.remove(key);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_declinedKey, jsonEncode(_declined.toList()));
    } catch (error, stack) {
      AppLog.caught('save declined Cloudflare domains', error, stack);
    }
  }

  String _norm(String domain) => domain.trim().toLowerCase();

  Future<List<CloudflareCookie>> cookiesFor(String domain) async {
    final key = _norm(domain);
    if (key.isEmpty) return const <CloudflareCookie>[];
    final loaded = await store.load(key);
    if (loaded.isNotEmpty) return loaded;
    // Sync from the shared WebView cookie store if possible.
    await syncFromWebView(key);
    return store.load(key);
  }

  String cookieHeader(String domain) {
    final key = _norm(domain);
    final cookies = _memoryCookies(key);
    if (cookies.isEmpty) return '';
    return cookies
        .where((c) => !c.isExpired)
        .map((c) => '${c.name}=${c.value}')
        .join('; ');
  }

  List<CloudflareCookie> _memoryCookies(String domain) {
    return store.memory[_norm(domain)] ?? const <CloudflareCookie>[];
  }

  Future<void> syncFromWebView(String domain) async {
    final key = _norm(domain);
    if (key.isEmpty) return;
    try {
      List<CloudflareCookie> found = const <CloudflareCookie>[];
      final reader = _cookieReader;
      if (reader != null) {
        found = await reader(key);
      } else {
        final manager = WebViewCookieManager();
        final uri = Uri.parse('https://$key/');
        final raw = await manager.getCookies(domain: uri);
        found = raw
            .where((c) =>
                c.name == 'cf_clearance' || c.name == '__cf_bm')
            .map((c) => CloudflareCookie(
                  name: c.name,
                  value: c.value,
                  domain: key,
                  expires: DateTime.now().add(cookieLifetime),
                ))
            .toList(growable: false);
      }
      if (found.isNotEmpty) {
        final existing = await store.load(key);
        final merged = <String, CloudflareCookie>{};
                 for (final c in existing) { merged[c.name] = c; }
         for (final c in found) { merged[c.name] = c; }
        await store.save(key, merged.values.toList(growable: false));
      }
    } catch (error, stack) {
      AppLog.caught('sync Cloudflare cookies from WebView', error, stack);
    }
  }

  bool hasValidCookies(String domain) {
    final key = _norm(domain);
    final cookies = store.memory[key];
    if (cookies == null || cookies.isEmpty) return false;
    return cookies.any((c) =>
        (c.name == 'cf_clearance' || c.name == '__cf_bm') && !c.isExpired);
  }

  Future<bool> solve(String domain, {bool interactive = true}) async {
    final key = _norm(domain);
    if (key.isEmpty) return false;
    if (hasValidCookies(key)) return true;
    if (_inFlight.contains(key)) {
      // Wait for the other solve to finish.
      while (_inFlight.contains(key)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return hasValidCookies(key);
    }
    _inFlight.add(key);
    try {
      // Passive attempt first.
      await _passiveSolve(key);
      if (hasValidCookies(key)) return true;
      if (!interactive) return false;
      await _ensureDeclinedLoaded();
      if (_declined.contains(key)) return false;
      final solver = interactiveSolver;
      if (solver != null) {
        bool ok = false;
        try {
          ok = await solver(key);
        } catch (error, stack) {
          AppLog.caught('interactive Cloudflare solve', error, stack);
          ok = false;
        }
        if (ok) {
          await syncFromWebView(key);
          await clearDeclined(key);
        } else {
          await decline(key);
        }
      }
      return hasValidCookies(key);
    } catch (error, stack) {
      AppLog.caught('solve Cloudflare challenge', error, stack);
      return false;
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<void> _passiveSolve(String domain) async {
    final loader = _passiveLoader;
    if (loader != null) {
      try {
        final cookies = await loader(domain);
        if (cookies.isNotEmpty) {
          await store.save(domain, cookies);
        }
      } catch (error, stack) {
        AppLog.caught('passive Cloudflare solve', error, stack);
      }
      return;
    }
    // Default passive solve: load the domain in a WebView and read cookies.
    try {
      final controller = WebViewController();
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setUserAgent(userAgent);
      final completer = Completer<void>();
      controller.setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            if (!completer.isCompleted) completer.complete();
          },
        ),
      );
      await controller.loadRequest(Uri.parse('https://$domain/'));
      try {
        await completer.future.timeout(const Duration(seconds: 15));
      } on TimeoutException {
        // Keep going; cookies may still arrive.
      }
      for (var i = 0; i < 15; i++) {
        await syncFromWebView(domain);
        if (hasValidCookies(domain)) break;
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    } catch (error, stack) {
      AppLog.caught('passive Cloudflare solve', error, stack);
    }
  }

  /// Warm up cookies for the given domains, one after another, skipping ones
  /// that still have a valid cookie. Never blocks the caller's UI.
  Future<void> warmUp(Iterable<String> domains) async {
    if (warmUpPaused) return;
    final seen = <String>{};
    for (final raw in domains) {
      final domain = _extractHost(raw);
      if (domain.isEmpty || seen.contains(domain)) continue;
      seen.add(domain);
      if (hasValidCookies(domain)) continue;
      try {
        await solve(domain, interactive: false);
      } catch (error, stack) {
        AppLog.caught('warm up Cloudflare cookie', error, stack);
      }
    }
  }

  /// Collect domains used by installed modules from their manifests.
  static Iterable<String> domainsForModules(Iterable<InstalledModule> modules) {
    final out = <String>{};
    for (final module in modules) {
      out.addAll(domainsForModule(module));
    }
    return out;
  }

  static Iterable<String> domainsForModule(InstalledModule module) {
    final out = <String>{};
    try {
      final manifestFile = File(p.join(module.installPath, 'module.json'));
      if (!manifestFile.existsSync()) return out;
      final decoded = jsonDecode(manifestFile.readAsStringSync());
      if (decoded is! Map) return out;
      final manifest = Map<String, dynamic>.from(decoded);
      void collect(Object? value) {
        if (value is List) {
                     for (final e in value) { collect(e); }
        } else if (value is String) {
          final host = _extractHost(value);
          if (host.isNotEmpty) out.add(host);
        } else if (value is Map) {
                     for (final v in value.values) { collect(v); }
        }
      }
      for (final key in const <String>[
        'mirrors',
        'domains',
        'mirror',
        'domain',
      ]) {
        collect(manifest[key]);
      }
      final config = manifest['config'];
      if (config is Map) {
        final runtime = config['runtime'];
        if (runtime is Map) {
          for (final key in const <String>[
            'mirrors',
            'domains',
            'mirror',
            'domain',
          ]) {
            collect(runtime[key]);
          }
        }
      }
    } catch (error, stack) {
      AppLog.caught('read module domains for Cloudflare warm-up', error, stack);
    }
    return out;
  }

  static String _extractHost(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    Uri? uri;
    try {
      uri = Uri.tryParse(trimmed.contains('://') ? trimmed : 'https://$trimmed');
    } catch (_) {
      uri = null;
    }
    final host = uri?.host.trim().toLowerCase() ?? '';
    if (host.isNotEmpty) return host;
    // Maybe a bare domain was passed.
    if (!trimmed.contains('/') && trimmed.contains('.')) {
      return trimmed.toLowerCase();
    }
    return '';
  }

  /// Test helper: force a domain to be treated as having a valid cookie.
  @visibleForTesting
  void seedCookie(String domain, {String name = 'cf_clearance'}) {
    store.seed(_norm(domain), <CloudflareCookie>[
      CloudflareCookie(
        name: name,
        value: 'test',
        domain: _norm(domain),
        expires: DateTime.now().add(cookieLifetime),
      ),
    ]);
  }
}
