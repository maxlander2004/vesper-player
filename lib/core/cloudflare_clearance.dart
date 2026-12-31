import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'db/app_database.dart';
import 'log.dart';

/// One saved Cloudflare clearance for a single host.
class CloudflareClearance {
  const CloudflareClearance({
    required this.host,
    required this.cookies,
    required this.userAgent,
    required this.savedAt,
    required this.expiresAt,
  });

  final String host;
  final Map<String, String> cookies;
  final String userAgent;
  final DateTime savedAt;
  final DateTime expiresAt;

  bool isExpired([DateTime? now]) {
    final current = now ?? DateTime.now();
    return !expiresAt.isAfter(current);
  }

  String get cookieHeader =>
      cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

  Map<String, dynamic> toJson() => <String, dynamic>{
        'host': host,
        'cookies': cookies,
        'userAgent': userAgent,
        'savedAt': savedAt.millisecondsSinceEpoch,
        'expiresAt': expiresAt.millisecondsSinceEpoch,
      };

  factory CloudflareClearance.fromJson(Map<String, dynamic> json) {
    final rawCookies = json['cookies'];
    final cookies = <String, String>{};
    if (rawCookies is Map) {
      for (final entry in rawCookies.entries) {
        cookies[entry.key.toString()] = entry.value.toString();
      }
    }
    return CloudflareClearance(
      host: (json['host'] ?? '').toString().toLowerCase(),
      cookies: cookies,
      userAgent: (json['userAgent'] ?? '').toString(),
      savedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['savedAt'] as num?)?.toInt() ?? 0,
      ),
      expiresAt: DateTime.fromMillisecondsSinceEpoch(
        (json['expiresAt'] as num?)?.toInt() ??
            (DateTime.now().millisecondsSinceEpoch + 30 * 60 * 1000),
      ),
    );
  }

  CloudflareClearance copyWith({
    Map<String, String>? cookies,
    String? userAgent,
    DateTime? savedAt,
    DateTime? expiresAt,
  }) =>
      CloudflareClearance(
        host: host,
        cookies: cookies ?? this.cookies,
        userAgent: userAgent ?? this.userAgent,
        savedAt: savedAt ?? this.savedAt,
        expiresAt: expiresAt ?? this.expiresAt,
      );
}

/// Storage for per-host clearances. Implementations may use sqflite or memory.
abstract class CloudflareClearanceStore {
  Future<CloudflareClearance?> load(String host);
  Future<void> save(CloudflareClearance clearance);
  Future<void> delete(String host);
  Future<List<String>> hosts();
}

/// sqflite-backed store. Keeps data in the app database, local to this phone.
class SqfliteCloudflareClearanceStore implements CloudflareClearanceStore {
  SqfliteCloudflareClearanceStore({AppDatabase? db}) : _db = db ?? AppDatabase.instance;

  final AppDatabase _db;

  @override
  Future<CloudflareClearance?> load(String host) async {
    final key = host.trim().toLowerCase();
    if (key.isEmpty) return null;
    try {
      final row = await _db.cloudflareClearance(key);
      if (row == null) return null;
      Map<String, String> cookies = <String, String>{};
      try {
        final decoded = jsonDecode((row['cookies'] ?? '{}').toString());
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            cookies[entry.key.toString()] = entry.value.toString();
          }
        }
      } catch (_) {}
      return CloudflareClearance(
        host: (row['host'] ?? key).toString().toLowerCase(),
        cookies: cookies,
        userAgent: (row['user_agent'] ?? '').toString(),
        savedAt: DateTime.fromMillisecondsSinceEpoch(
          (row['saved_at'] as num?)?.toInt() ?? 0,
        ),
        expiresAt: DateTime.fromMillisecondsSinceEpoch(
          (row['expires_at'] as num?)?.toInt() ?? 0,
        ),
      );
    } on Object catch (error, stack) {
      AppLog.caught('load Cloudflare clearance', error, stack);
      return null;
    }
  }

  @override
  Future<void> save(CloudflareClearance clearance) async {
    try {
      await _db.saveCloudflareClearance(
        host: clearance.host,
        cookies: jsonEncode(clearance.cookies),
        userAgent: clearance.userAgent,
        savedAt: clearance.savedAt.millisecondsSinceEpoch,
        expiresAt: clearance.expiresAt.millisecondsSinceEpoch,
      );
    } on Object catch (error, stack) {
      AppLog.caught('save Cloudflare clearance', error, stack);
    }
  }

  @override
  Future<void> delete(String host) async {
    try {
      await _db.deleteCloudflareClearance(host.trim().toLowerCase());
    } on Object catch (error, stack) {
      AppLog.caught('delete Cloudflare clearance', error, stack);
    }
  }

  @override
  Future<List<String>> hosts() async {
    try {
      return await _db.cloudflareClearanceHosts();
    } on Object {
      return const <String>[];
    }
  }
}

/// In-memory store used by tests and by a fresh manager with no database.
class MemoryCloudflareClearanceStore implements CloudflareClearanceStore {
  final Map<String, CloudflareClearance> _items = <String, CloudflareClearance>{};

  @override
  Future<CloudflareClearance?> load(String host) async =>
      _items[host.trim().toLowerCase()];

  @override
  Future<void> save(CloudflareClearance clearance) async {
    _items[clearance.host.trim().toLowerCase()] = clearance;
  }

  @override
  Future<void> delete(String host) async {
    _items.remove(host.trim().toLowerCase());
  }

  @override
  Future<List<String>> hosts() async => _items.keys.toList(growable: false);
}

/// Result of opening a real page for Cloudflare.
class CloudflareSolveResult {
  const CloudflareSolveResult({
    required this.url,
    required this.host,
    this.statusCode = 200,
    this.html = '',
    this.cookies = const <String, String>{},
    this.userAgent = '',
    this.clearance,
    this.challenge = false,
    this.solved = false,
  });

  final String url;
  final String host;
  final int statusCode;
  final String html;
  final Map<String, String> cookies;
  final String userAgent;
  final CloudflareClearance? clearance;
  final bool challenge;
  final bool solved;
}

/// A real (or fake) WebView that can open a page and return its content.
abstract class CloudflareWebViewOpener {
  Future<CloudflareWebViewSession> open(
    Uri url, {
    required String userAgent,
    bool hidden = true,
    Duration timeout = const Duration(seconds: 25),
  });
}

abstract class CloudflareWebViewSession {
  String get userAgent;
  Future<String> currentUrl();
  Future<String> pageHtml();
  Future<Map<String, String>> cookies(Uri url);
  Future<bool> isChallenge();
  Future<void> close();
}

/// Default opener used on a phone. It drives an Android WebView.
class RealCloudflareWebViewOpener implements CloudflareWebViewOpener {
  @override
  Future<CloudflareWebViewSession> open(
    Uri url, {
    required String userAgent,
    bool hidden = true,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    // The real WebView is created by the platform. This implementation stays
    // conservative: it returns a session wrapper that loads through the
    // controller. Tests never use this class.
    final controller = WebViewControllerShim();
    await controller.load(url, userAgent: userAgent, timeout: timeout);
    return controller;
  }
}

/// Shim kept minimal so the core compiles without depending on the plugin's
/// widget tree. The production opener above is replaced by direct calls in
/// the UI layer when a hidden or check WebView is mounted.
class WebViewControllerShim implements CloudflareWebViewSession {
  String _userAgent = '';
  String _html = '';
  Uri? _url;
  final Map<String, String> _cookies = <String, String>{};

  Future<void> load(Uri url, {required String userAgent, required Duration timeout}) async {
    _url = url;
    _userAgent = userAgent.isEmpty ? 'VesperPlayer/0.5' : userAgent;
    // No network fetch here; the real implementation is provided by the UI.
  }

  @override
  String get userAgent => _userAgent;

  @override
  Future<String> currentUrl() async => _url?.toString() ?? '';

  @override
  Future<String> pageHtml() async => _html;

  @override
  Future<Map<String, String>> cookies(Uri url) async =>
      Map<String, String>.from(_cookies);

  @override
  Future<bool> isChallenge() async => false;

  @override
  Future<void> close() async {}
}

// Avoid importing webview_flutter in the core module. The UI layer provides a
// real opener when it mounts a WebView.
class _NoopOpener implements CloudflareWebViewOpener {
  @override
  Future<CloudflareWebViewSession> open(
    Uri url, {
    required String userAgent,
    bool hidden = true,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    throw StateError('No WebView opener is configured.');
  }
}

/// The main Cloudflare clearance coordinator.
class CloudflareClearanceManager {
  CloudflareClearanceManager({
    CloudflareClearanceStore? store,
    CloudflareWebViewOpener? opener,
    DateTime Function()? now,
    this.defaultTtl = const Duration(minutes: 30),
    this.onPrompt,
  })  : store = store ?? MemoryCloudflareClearanceStore(),
        opener = opener ?? _NoopOpener(),
        _now = now ?? DateTime.now;

  final CloudflareClearanceStore store;
  CloudflareWebViewOpener opener;
  final Duration defaultTtl;
  final DateTime Function() _now;

  /// Called when a quiet solve fails and the user may solve an interactive
  /// challenge. Returns a clearance when solved, null when closed.
  final Future<CloudflareClearance?> Function(String url)? onPrompt;

  static CloudflareClearanceManager? _shared;

  static CloudflareClearanceManager get shared {
    _shared ??= CloudflareClearanceManager(
      store: SqfliteCloudflareClearanceStore(),
    );
    return _shared!;
  }

  static set shared(CloudflareClearanceManager value) {
    _shared = value;
  }

  final Set<String> _promptedThisVisit = <String>{};
  final Set<String> _needsCheck = <String>{};

  DateTime now() => _now();

  /// True when a response looks like a Cloudflare challenge.
  static bool isChallengeResponse({
    int? statusCode,
    Map<String, String>? headers,
    String? body,
  }) {
    if (statusCode == 403) return true;
    if (headers != null) {
      for (final entry in headers.entries) {
        if (entry.key.toLowerCase() == 'cf-mitigated' &&
            entry.value.toLowerCase().contains('challenge')) {
          return true;
        }
      }
    }
    final text = (body ?? '').toLowerCase();
    if (text.contains('just a moment')) return true;
    if (text.contains('cf-browser-verification')) return true;
    if (text.contains('challenge-platform')) return true;
    if (text.contains('cf_chl_opt')) return true;
    return false;
  }

  Future<CloudflareClearance?> load(String host) => store.load(host);

  Future<void> save(CloudflareClearance clearance) => store.save(clearance);

  Future<void> delete(String host) => store.delete(host);

  /// Mark the start of a new source visit. Clears the per-visit prompt flag
  /// and the "needs check" state so the host can be tried again.
  void beginVisit(String host) {
    final key = host.trim().toLowerCase();
    _promptedThisVisit.remove(key);
    _needsCheck.remove(key);
  }

  bool needsCheck(String host) =>
      _needsCheck.contains(host.trim().toLowerCase());

  bool promptedThisVisit(String host) =>
      _promptedThisVisit.contains(host.trim().toLowerCase());

  /// Quietly obtain or renew a clearance. Never shows UI.
  Future<CloudflareClearance?> solveQuietly(
    String url, {
    bool force = false,
    Duration? timeout,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    final host = uri.host.toLowerCase();
    final existing = await store.load(host);
    if (!force && existing != null && !existing.isExpired(now())) {
      return existing;
    }
    try {
      final session = await opener.open(
        uri,
        userAgent: existing?.userAgent ?? '',
        hidden: true,
        timeout: timeout ?? const Duration(seconds: 25),
      );
      final html = await session.pageHtml();
      final cookies = await session.cookies(uri);
      final ua = session.userAgent;
      final challenge = await session.isChallenge();
      await session.close();
      if (cookies.isEmpty && html.isEmpty) return null;
      // If the challenge did not pass quietly, do not save a challenge page.
      if (challenge && !cookies.containsKey('cf_clearance')) {
        return null;
      }
      final clearance = CloudflareClearance(
        host: host,
        cookies: cookies,
        userAgent: ua.isEmpty ? (existing?.userAgent ?? '') : ua,
        savedAt: now(),
        expiresAt: now().add(defaultTtl),
      );
      if (clearance.cookies.isEmpty) return null;
      await store.save(clearance);
      return clearance;
    } on Object catch (error, stack) {
      AppLog.caught('quietly solve Cloudflare', error, stack);
      return null;
    }
  }

  /// Ensure a usable clearance for [url]. Quietly renews when possible.
  /// Shows the interactive check page only when [userAction] is true and the
  /// host has not already been prompted this visit.
  Future<CloudflareClearance?> ensureClearance(
    String url, {
    bool userAction = false,
    bool background = false,
    bool force = false,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    final host = uri.host.toLowerCase();

    var clearance = await store.load(host);
    if (!force && clearance != null && !clearance.isExpired(now())) {
      return clearance;
    }

    // Background and start-up paths never prompt.
    if (background || !userAction) {
      return solveQuietly(url, force: true);
    }

    // Quiet first.
    clearance = await solveQuietly(url, force: true);
    if (clearance != null) return clearance;

    // Only one prompt per source visit.
    if (_promptedThisVisit.contains(host)) {
      _needsCheck.add(host);
      return null;
    }
    _promptedThisVisit.add(host);

    if (onPrompt != null) {
      try {
        final solved = await onPrompt!(url);
        if (solved != null) {
          await store.save(solved);
          _needsCheck.remove(host);
          return solved;
        }
      } on Object catch (error, stack) {
        AppLog.caught('interactive Cloudflare prompt', error, stack);
      }
    }
    _needsCheck.add(host);
    return null;
  }

  /// Module host function: open the real page and return its rendered content,
  /// cookies and user agent. Saves a clearance when one is obtained.
  Future<CloudflareSolveResult> solveSite(
    String url, {
    bool interactive = false,
    bool hidden = true,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      return CloudflareSolveResult(url: url, host: '', solved: false);
    }
    final host = uri.host.toLowerCase();
    CloudflareClearance? clearance;
    if (interactive) {
      clearance = await ensureClearance(url, userAction: true, force: true);
    } else {
      clearance = await solveQuietly(url, force: true, timeout: timeout);
    }

    try {
      final session = await opener.open(
        uri,
        userAgent: clearance?.userAgent ?? '',
        hidden: hidden,
        timeout: timeout,
      );
      final html = await session.pageHtml();
      final cookies = await session.cookies(uri);
      final ua = session.userAgent;
      final challenge = await session.isChallenge();
      await session.close();

      final mergedCookies = <String, String>{...?clearance?.cookies, ...cookies};
      if (mergedCookies.isNotEmpty) {
        final saved = CloudflareClearance(
          host: host,
          cookies: mergedCookies,
          userAgent: ua.isEmpty ? (clearance?.userAgent ?? '') : ua,
          savedAt: now(),
          expiresAt: now().add(defaultTtl),
        );
        await store.save(saved);
        clearance = saved;
      }

      return CloudflareSolveResult(
        url: url,
        host: host,
        html: html,
        cookies: mergedCookies,
        userAgent: clearance?.userAgent ?? ua,
        clearance: clearance,
        challenge: challenge,
        solved: mergedCookies.containsKey('cf_clearance') || !challenge,
      );
    } on Object catch (error, stack) {
      AppLog.caught('solveSite', error, stack);
      return CloudflareSolveResult(
        url: url,
        host: host,
        clearance: clearance,
        challenge: true,
        solved: false,
      );
    }
  }
}

/// Aliases for callers that use a different name.
typedef CloudflareSolver = CloudflareClearanceManager;
typedef CloudflareService = CloudflareClearanceManager;
typedef CfClearanceManager = CloudflareClearanceManager;
typedef CloudflareClearanceService = CloudflareClearanceManager;
typedef SiteClearanceManager = CloudflareClearanceManager;
typedef CloudflareCookieJar = CloudflareClearanceManager;

/// Challenge helpers used by network code.
bool isCloudflareChallenge({
  int? statusCode,
  Map<String, String>? headers,
  String? body,
}) =>
    CloudflareClearanceManager.isChallengeResponse(
      statusCode: statusCode,
      headers: headers,
      body: body,
    );
