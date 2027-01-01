import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'module_runtime.dart';
import '../db/app_database.dart';
import '../cloudflare_clearance.dart';
import 'network_health.dart';
import 'webview_support.dart';
import '../log.dart';

/// Runs a Contract V4 module script inside the Android WebView.
///
/// The module is plain JavaScript. It talks to the app through exactly two
/// channels:
///
/// * `fetchv2(url, headers, method, body)` — a promise the host settles from
///   Dart, so the request carries real mobile headers (User-Agent, Referer)
///   that a browser `fetch` is not allowed to set.
/// * the globals it assigns on `globalThis`: `searchResults`, `extractDetails`,
///   `extractEpisodes`, `extractStreamUrl`, `discoveryHome`, `discoveryFeed`.
///
/// Nothing here executes remote code on the Dart side: the script only ever
/// returns JSON.
class WebviewJsEngine {
  WebviewJsEngine({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(seconds: 45),
                followRedirects: true,
                headers: const {'User-Agent': 'VesperPlayer/0.2'},
              ),
            ) {
    // A device without a usable WebView (some emulators and Windows
    // Subsystem for Android builds) used to fail with a bare "module error".
    // Catch it here and keep the reason, so the screen can say what to fix.
    try {
      _controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted);
    } on Object catch (error, stack) {
      AppLog.caught('create the Android WebView', error, stack);
      _controllerError = ModuleRuntimeException(WebViewSupport.problemMessage);
    }
  }

  /// Set when the platform refused to create a WebView at all.
  ModuleRuntimeException? _controllerError;

  static const String channelName = 'SynthetiqHost';
  static const Duration _pageTimeout = Duration(seconds: 20);
  static const Duration _callTimeout = Duration(seconds: 120);
  static const int _maxBodyLength = 4 * 1024 * 1024;

  final Dio _dio;
  final Map<String, Completer<String>> _calls = {};
  final StreamController<String> _logs = StreamController<String>.broadcast();

  /// Completes when the current page load has finished. Replaced for every
  /// load attempt: a page that failed once used to leave a completed-with-error
  /// future here, so every later call on the engine failed instantly.
  Completer<void>? _pageCompleter;
  Completer<void>? _pageReady;

  WebViewController? _controller;
  var _seq = 0;
  var _started = false;

  /// Set by the runtime so network failures can be attributed to a module.
  String? moduleName;

  /// Alternate base URLs from the module manifest (mirrors/domains).
  List<String> mirrors = const <String>[];

  /// Exposed so a [WebViewWidget] can be attached to the widget tree: an
  /// unattached WebView never runs its JavaScript, which is what left the home
  /// feed empty on device.
  WebViewController? get controller => _controller;

  /// Anything the module logged. Kept for the Modules screen so a failing
  /// module says why instead of just returning nothing.
  Stream<String> get logs => _logs.stream;

  /// Called when a Cloudflare check needs to be shown interactively.
  /// The UI layer (e.g. [HomeSearchScreen]) sets this to [showCloudflareCheck]
  /// so the user can solve the challenge.
  VoidCallback? onShowCloudflareCheck;

  /// True when a saved valid clearance exists for the module's host.
  bool get hasSavedClearance => _needsCloudflare(url);

  /// Check whether a host needs Cloudflare clearance.
  bool _needsCloudflare(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return false;
    final saved = CloudflareClearanceManager.shared.load(uri.host.toLowerCase());
    return saved != null && !saved.isExpired();
  }
  Future<void> start() async {
    if (_started) {
      final ready = _pageReady;
      if (ready != null) await ready.future;
      return;
    }
    _started = true;
    // Ask the platform first, so a device without a WebView gets one clear
    // sentence instead of a plugin exception from deep inside a widget.
    if (!await WebViewSupport.probe()) {
      throw ModuleRuntimeException(WebViewSupport.problemMessage);
    }
    final failure = _controllerError;
    if (failure != null) throw failure;
    final controller = _controller;
    if (controller == null) {
      throw ModuleRuntimeException('The WebView is not running.');
    }
    controller
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(channelName, onMessageReceived: _onMessage)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            final ready = _pageCompleter;
            if (ready != null && !ready.isCompleted) ready.complete();
          },
          onWebResourceError: (error) {
            // Android reports a failed *subresource* through the same callback.
            // The shell page's https base URL makes the WebView ask for a
            // favicon on a host that never resolves, and failing the load for
            // that kept every module from ever starting.
            if (error.isForMainFrame == false) {
              _log('subresource failed: ${error.description}');
              return;
            }
            final ready = _pageCompleter;
            if (ready != null && !ready.isCompleted) {
              ready.completeError(
                ModuleRuntimeException(
                  'The WebView could not start: ${error.description}',
                ),
              );
            }
          },
        ),
      );
    // Both awaits are bounded: the old code only timed the page-finished wait,
    // so a loadHtmlString() that never completed left Home on its skeleton
    // forever with no error to show.
    //
    // The first call can also race the platform view: the controller exists
    // before the host widget has created the native WebView, and Android then
    // rejects the load. Retrying briefly covers that gap instead of failing
    // the whole module on the first frame.
    Object? lastError;
    var started = false;
    var loadAttempts = 0;
    var pageAttempts = 0;
    // A rejected load is usually the platform view not existing yet, which a
    // short retry covers. A page that itself reports a main-frame error is
    // retried only twice in case it raced the same gap.
    while (!started && loadAttempts < 12 && pageAttempts < 3) {
      final ready = _pageCompleter = Completer<void>();
      try {
        await controller
            .loadHtmlString(
              _shellHtml,
              baseUrl: 'https://module.synthetiq.invalid/',
            )
            .timeout(_pageTimeout);
        await ready.future.timeout(_pageTimeout);
        started = true;
      } on TimeoutException {
        throw ModuleRuntimeException('The WebView did not finish starting.');
      } on ModuleRuntimeException catch (error) {
        lastError = error;
        pageAttempts++;
        await Future<void>.delayed(Duration(milliseconds: 100 * pageAttempts));
      } on Object catch (error) {
        lastError = error;
        loadAttempts++;
        await Future<void>.delayed(Duration(milliseconds: 100 * loadAttempts));
      }
    }
    if (!started) {
      _started = false;
      _pageCompleter = null;
      throw ModuleRuntimeException(
        'The WebView could not start: ${lastError ?? 'unknown error'}',
      );
    }
    _pageReady = _pageCompleter;
    await _waitForBridge();
  }

  /// `onPageFinished` can land a moment before the inline bridge is callable.
  /// Poll briefly instead of injecting the module into a page that has no
  /// postMessage/`__callModule` yet. Never throws: the first call then reports
  /// its own, clearer error.
  Future<void> _waitForBridge() async {
    final controller = _controller;
    if (controller == null) return;
    for (var i = 0; i < 20; i++) {
      try {
        final result = await controller.runJavaScriptReturningResult(
          'typeof window.__callModule',
        );
        if (result.toString().contains('function')) return;
      } on Object {
        // The page is not ready to run script yet; keep polling.
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    _log('the page bridge never became callable');
  }

  void _log(String message) {
    if (_logs.isClosed) return;
    _logs.add(message);
  }

  /// Injects the module's index.js. A syntax error inside it would otherwise
  /// disappear, so the wrapper reports it through the log channel.
  Future<void> loadScript(String source) async {
    final failure = _controllerError;
    if (failure != null) throw failure;
    final controller = _controller;
    if (controller == null) {
      throw ModuleRuntimeException('The WebView is not running.');
    }
    final wrapped = StringBuffer()
      ..writeln('try {')
      ..writeln(source)
      ..writeln('} catch (e) { window.__hostPost("log", {message: "module load error: " + String((e && e.message) || e)}); }');
    await controller.runJavaScript(wrapped.toString());
  }

  Future<bool> hasFunction(String name) async {
    if (_controllerError != null) return false;
    final controller = _controller;
    if (controller == null) return false;
    final result = await controller.runJavaScriptReturningResult(
      'typeof globalThis[${jsonEncode(name)}]',
    );
    return result.toString().contains('function');
  }

  /// Calls one of the module's exported functions and returns its JSON text.
  Future<String> call(String function, [List<Object?> args = const []]) async {
    await start();
    final failure = _controllerError;
    if (failure != null) throw failure;
    final controller = _controller;
    if (controller == null) {
      throw ModuleRuntimeException('The WebView is not running.');
    }
    final id = 'c${++_seq}';
    final completer = Completer<String>();
    _calls[id] = completer;
    await controller.runJavaScript(
      'window.__callModule(${jsonEncode(id)}, ${jsonEncode(function)}, '
      '${jsonEncode(jsonEncode(args))})',
    );
    try {
      return await completer.future.timeout(_callTimeout);
    } on TimeoutException {
      throw ModuleRuntimeException(
        '$function() did not answer within two minutes; the module is probably '
        'waiting on a request that will never finish.',
      );
    } finally {
      _calls.remove(id);
    }
  }

  void _onMessage(JavaScriptMessage message) {
    final Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(message.message);
      if (decoded is! Map) return;
      payload = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }

    final kind = payload['kind']?.toString();
    if (kind == 'call') {
      final id = payload['id']?.toString();
      final completer = id == null ? null : _calls[id];
      if (completer == null || completer.isCompleted) return;
      if (payload['ok'] == true) {
        completer.complete(payload['data']?.toString() ?? 'null');
      } else {
        completer.completeError(
          ModuleRuntimeException(
            payload['error']?.toString() ?? 'The module threw an error.',
          ),
        );
      }
      return;
    }
    if (kind == 'fetch') {
      unawaited(_serveFetch(payload));
      return;
    }
    if (kind == 'solveSite') {
      unawaited(_serveSolveSite(payload));
      return;
    }
    if (kind == 'log') {
      final text = payload['message']?.toString();
      if (text != null && text.isNotEmpty) _logs.add(text);
    }
  }

  /// Performs one request for the module and hands the response back into the
  /// page. Headers the module sets are honoured; forbidden browser headers are
  /// not a problem because this side is not a browser.
  Future<void> _serveFetch(Map<String, dynamic> payload) async {
    final id = payload['id']?.toString();
    final controller = _controller;
    if (id == null || controller == null) return;

    Object result = const <String, dynamic>{};
    try {
      final url = payload['url']?.toString() ?? '';
      if (url.isEmpty) {
        throw ModuleRuntimeException('The module asked for an empty URL.');
      }
      // Module sandbox: the user can turn off network access for all modules.
      // The setting defaults to on; only an explicit '0'/'false' blocks it.
      try {
        final enabled = await AppDatabase.instance.setting('moduleNetworkEnabled');
        if (enabled == '0' || enabled == 'false') {
          throw ModuleRuntimeException(
            'Network access is disabled for modules in Settings.',
          );
        }
      } on Object {
        // A storage error must not block a module fetch.
      }
      if (!_isAllowedFetchUrl(url)) {
        throw ModuleRuntimeException('Blocked fetch to disallowed URL: $url');
      }
      final headers = <String, String>{};
      final rawHeaders = payload['headers'];
      if (rawHeaders is Map) {
        for (final entry in rawHeaders.entries) {
          final key = entry.key.toString();
          final value = entry.value?.toString() ?? '';
          if (key.isEmpty || value.isEmpty) continue;
          final lower = key.toLowerCase();
          if (lower == 'host' || lower == 'content-length' || lower == 'connection') {
            continue;
          }
          headers[key] = value;
        }
      }
      final method = (payload['method']?.toString() ?? 'GET').toUpperCase();
      final body = payload['body']?.toString();
      final uri = Uri.tryParse(url);
      final host = uri?.host.toLowerCase() ?? '';

      // Per-host memory: skip the network entirely for hosts that failed
      // recently. A "Retry" clears this entry.
      final cachedReason = host.isEmpty ? null : HostHealth.reasonFor(host);
      if (cachedReason != null) {
        result = <String, dynamic>{'__error': cachedReason};
        NetworkRequestLog.add(moduleName ?? 'module', host, cachedReason);
      } else {
        // Build the list of URLs to try: the original, then one automatic
        // retry of the original after 1 s for connection errors, then any
        // mirror base URLs from the module manifest.
        final mirrorUrls = <String>[];
        for (final base in mirrors) {
          try {
            final mirrorUri = Uri.parse(base);
            if (uri != null) {
              mirrorUrls.add(uri.replace(host: mirrorUri.host, scheme: mirrorUri.scheme).toString());
            }
          } catch (_) {
            // Ignore malformed mirror entries.
          }
        }

        String lastReason = 'Network error';
        bool succeeded = false;
        // Attempts: 0 = first try, 1 = retry after 1 s, then mirrors.
        final attemptUrls = <String>[url, ...mirrorUrls];
        for (var i = 0; i < attemptUrls.length; i++) {
          if (i == 1 && mirrorUrls.isEmpty && attemptUrls.length == 1) {
            // ensure at least one retry of the original for connection errors
          }
          final tryUrl = attemptUrls[i];
          // Automatic retry delay before the second attempt on the original URL.
          if (i == 1 && tryUrl == url) {
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          try {
            final response = await _requestWithCloudflare(
              tryUrl: tryUrl,
              method: method,
              body: body,
              headers: headers,
              host: host,
            );
            final text = response.data ?? '';
            final status = response.statusCode ?? 0;
            final bodyText =
                text.length > _maxBodyLength ? text.substring(0, _maxBodyLength) : text;
            final result_ = <String, dynamic>{
              'ok': status >= 200 && status < 400,
              'status': status,
              'body': bodyText,
              'contentType': response.headers.value(Headers.contentTypeHeader) ?? '',
              'headers': <String, String>{
                for (final entry in response.headers.map.entries)
                  entry.key.toLowerCase(): entry.value.join(', '),
              },
            };
            final trimmed = bodyText.trimLeft();
            if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
              try {
                result_['json'] = jsonDecode(bodyText);
              } catch (_) {
                // Not JSON after all: the module reads body instead.
              }
            }
            result = result_;
            succeeded = true;
            break;
          } catch (error) {
            lastReason = classifyNetworkError(error);
            if (host.isNotEmpty) HostHealth.record(host, lastReason);
            NetworkRequestLog.add(moduleName ?? 'module', host, lastReason);
            // Only fall through to mirrors/retry for connection-style errors.
            if (!isConnectionErrorText(lastReason)) {
              break;
            }
            // If this was the original URL, ensure a retry attempt exists.
            if (i == 0 && !attemptUrls.contains('$url#retry')) {
              // insert a retry of the original url right after
              attemptUrls.insert(i + 1, url);
            }
          }
        }

        if (!succeeded) {
          // If mirrors were tried, note it.
          final suffix = mirrorUrls.isNotEmpty ? ' (tried mirrors)' : '';
          result = <String, dynamic>{'__error': '$lastReason$suffix'};
        }
      }
    } catch (error) {
      final reason = classifyNetworkError(error);
      result = <String, dynamic>{'__error': reason};
      NetworkRequestLog.add(moduleName ?? 'module', '', reason);
    }

    await controller.runJavaScript(
      'window.__resolveFetch(${jsonEncode(id)}, ${jsonEncode(jsonEncode(result))})',
    );
  }

  Future<Response<String>> _requestWithCloudflare({
    required String tryUrl,
    required String method,
    required String? body,
    required Map<String, String> headers,
    required String host,
  }) async {
    var clearance =
        host.isEmpty ? null : await CloudflareClearanceManager.shared
            .ensureClearance(tryUrl, background: true);
    if (clearance != null) {
      headers['User-Agent'] = clearance.userAgent;
      if (clearance.cookieHeader.isNotEmpty) {
        headers['Cookie'] = clearance.cookieHeader;
      }
    }

    Response<String> response = await _dio.request<String>(
      tryUrl,
      data: (method == 'GET' || method == 'HEAD') ? null : body,
      options: Options(
        method: method,
        headers: headers,
        responseType: ResponseType.plain,
        followRedirects: true,
        maxRedirects: 5,
        receiveDataWhenStatusError: true,
        validateStatus: (_) => true,
      ),
    );

    final text = response.data ?? '';
    final responseHeaders = <String, String>{};
    for (final entry in response.headers.map.entries) {
      responseHeaders[entry.key.toLowerCase()] = entry.value.join(', ');
    }
    if (host.isNotEmpty &&
        CloudflareClearanceManager.isChallengeResponse(
          statusCode: response.statusCode,
          headers: responseHeaders,
          body: text,
        )) {
      final renewed = await CloudflareClearanceManager.shared.solveQuietly(
        tryUrl,
        force: true,
      );
      if (renewed != null) {
        headers['User-Agent'] = renewed.userAgent;
        if (renewed.cookieHeader.isNotEmpty) {
          headers['Cookie'] = renewed.cookieHeader;
        }
        response = await _dio.request<String>(
          tryUrl,
          data: (method == 'GET' || method == 'HEAD') ? null : body,
          options: Options(
            method: method,
            headers: headers,
            responseType: ResponseType.plain,
            followRedirects: true,
            maxRedirects: 5,
            receiveDataWhenStatusError: true,
            validateStatus: (_) => true,
          ),
        );
      }
    }
    return response;
  }

  bool _isAllowedFetchUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    if (host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '0.0.0.0' ||
        host == '::') {
      return false;
    }
    if (host.startsWith('fe80:') ||
        host.startsWith('fc') ||
        host.startsWith('fd') ||
        host.startsWith('::ffff:')) {
      return false;
    }
    // Block private ranges.
    final parts = host.split('.');
    if (parts.length == 4 && parts.every((p) => int.tryParse(p) != null)) {
      final a = int.parse(parts[0]);
      final b = int.parse(parts[1]);
      if (a == 10) return false;
      if (a == 192 && b == 168) return false;
      if (a == 172 && b >= 16 && b <= 31) return false;
      if (a == 127) return false;
    }
    if (host.endsWith('.localhost')) return false;
    return true;
  }

  Future<void> _serveSolveSite(Map<String, dynamic> payload) async {
    final id = payload['id']?.toString();
    final controller = _controller;
    if (id == null || controller == null) return;
    final url = payload['url']?.toString() ?? '';
    Map<String, dynamic> result = const <String, dynamic>{};
    try {
      final uri = Uri.tryParse(url);
      final host = uri?.host.toLowerCase() ?? '';
      // First try to reuse a saved valid clearance for this host
      CloudflareClearance? saved;
      if (host.isNotEmpty) {
        saved = await CloudflareClearanceManager.shared.load(host);
      }
      if (saved != null && !saved.isExpired()) {
        // Use the saved clearance to try the request
        try {
          final session = await CloudflareClearanceManager.shared.opener.open(
            uri,
            userAgent: saved.userAgent,
            hidden: true,
            timeout: const Duration(seconds: 25),
          );
          final html = await session.pageHtml();
          final cookies = await session.cookies(uri);
          await session.close();
          final mergedCookies = <String, String>{...?saved.cookies, ...cookies};
          if (mergedCookies.isNotEmpty) {
            final savedNew = CloudflareClearance(
              host: host,
              cookies: mergedCookies,
              userAgent: saved.userAgent,
              savedAt: DateTime.now(),
              expiresAt: DateTime.now().add(const Duration(minutes: 30)),
            );
            await CloudflareClearanceManager.shared.store.save(savedNew);
          }
          final challenge = await _isChallengeHtml(html);
          result = <String, dynamic>{
            'ok': mergedCookies.containsKey('cf_clearance') || !challenge,
            'status': 200,
            'html': html,
            'cookies': mergedCookies,
            'userAgent': saved.userAgent,
            'challenge': challenge,
            'solved': mergedCookies.containsKey('cf_clearance') || !challenge,
          };
        } catch (e) {
          result = _challengeResult(false, 'error: $e');
        }
      } else {
        // No saved clearance or expired: try quiet solve first
        final quiet = await CloudflareClearanceManager.shared.solveQuietly(url, force: true);
        if (quiet != null && !quiet.challenge) {
          // Quiet solve succeeded, try the request
          try {
            final session = await CloudflareClearanceManager.shared.opener.open(
              uri,
              userAgent: quiet.userAgent,
              hidden: true,
              timeout: const Duration(seconds: 25),
            );
            final html = await session.pageHtml();
            final cookies = await session.cookies(uri);
            await session.close();
            final mergedCookies = <String, String>{...?quiet.cookies, ...cookies};
            if (mergedCookies.isNotEmpty) {
              final savedNew = CloudflareClearance(
                host: host,
                cookies: mergedCookies,
                userAgent: quiet.userAgent,
                savedAt: DateTime.now(),
                expiresAt: DateTime.now().add(const Duration(minutes: 30)),
              );
              await CloudflareClearanceManager.shared.store.save(savedNew);
            }
            final challenge = await _isChallengeHtml(html);
            result = <String, dynamic>{
              'ok': mergedCookies.containsKey('cf_clearance') || !challenge,
              'status': 200,
              'html': html,
              'cookies': mergedCookies,
              'userAgent': quiet.userAgent,
              'challenge': challenge,
              'solved': mergedCookies.containsKey('cf_clearance') || !challenge,
            };
          } catch (e) {
            result = _challengeResult(false, 'error: $e');
          }
        } else {
          // Quiet solve failed or came back as challenge: show visible check page
          if (onShowCloudflareCheck != null) {
            onShowCloudflareCheck!();
          }
          // After the user solves, the result will be posted again,
          // but we need to handle the case where they close without solving
          result = _challengeResult(true, 'user_action_needed');
        }
      }
    } catch (error) {
      result = _challengeResult(true, 'error: $error');
    }
    await controller.runJavaScript(
      'window.__resolveSolveSite(${jsonEncode(id)}, ${jsonEncode(jsonEncode(result))})',
    );
  }

  Map<String, dynamic> _challengeResult(bool userActionNeeded, [String reason = '']) {
    final base = <String, dynamic>{
      'ok': false,
      'status': 0,
      'html': '',
      'cookies': const <String, String>{},
      'userAgent': '',
      'challenge': true,
      'solved': false,
    };
    if (userActionNeeded) {
      base['error'] = reason.isEmpty ? 'Cloudflare check needed, tap to solve' : reason;
    } else {
      base['error'] = reason.isEmpty ? 'Failed to load details' : reason;
    }
    return base;
  }

  Future<bool> _isChallengeHtml(String html) async {
    final lower = html.toLowerCase();
    return lower.contains('just a moment')
        || lower.contains('cf-browser-verification')
        || lower.contains('challenge-platform')
        || lower.contains('cf_chl_opt');
  }

  Future<void> dispose() async {
    for (final completer in _calls.values) {
      if (!completer.isCompleted) {
        completer.completeError(ModuleRuntimeException('The module was unloaded.'));
      }
    }
    _calls.clear();
    final controller = _controller;
    if (controller != null) {
      try {
        controller.removeJavaScriptChannel(channelName);
      } on Object {
        // Ignore: older WebView implementations may not support removal.
      }
    }
    _controller = null;
    if (!_logs.isClosed) await _logs.close();
  }

  /// A blank page plus the bridge. `module.exports` is left alone so modules
  /// that guard on it keep working, and every global goes through `window` so
  /// the module's own IIFE scope cannot shadow them.
  static const String _shellHtml = r'''
<!doctype html>
<html>
<head><meta charset="utf-8"><style>html,body{margin:0;padding:0;background:#0B0C10;}</style></head>
<body>
<script>
(function () {
  var pending = {};
  var seq = 0;

  function post(kind, extra) {
    try {
      var body = { kind: kind };
      if (extra) for (var k in extra) body[k] = extra[k];
      window.SynthetiqHost.postMessage(JSON.stringify(body));
    } catch (_) {}
  }

  window.__hostPost = post;

  window.__resolveFetch = function (id, text) {
    var done = pending[id];
    if (!done) return;
    delete pending[id];
    var parsed = null;
    try { parsed = JSON.parse(text); } catch (_) { parsed = null; }
    if (parsed && parsed.__error) {
      done({ ok: false, status: 0, body: '', json: null, contentType: '', headers: {}, error: String(parsed.__error) });
      return;
    }
    var response = {
      ok: !!parsed.ok,
      status: Number(parsed.status) || 0,
      statusText: '',
      url: '',
      body: parsed.body == null ? '' : String(parsed.body),
      json: parsed.json === undefined ? null : parsed.json,
      contentType: parsed.contentType || '',
      headers: parsed.headers || {}
    };
    // Some modules use the browser Response shape. Keep the existing body
    // fields and add the methods they call, so res.text() does not fail with
    // "is not a function".
    response.text = function () { return Promise.resolve(response.body); };
    response.jsonText = function () { return Promise.resolve(response.json); };
    response.clone = function () { return response; };
    done(response);
  };

  window.fetchv2 = function (url, headers, method, body) {
    return new Promise(function (resolve) {
      var id = 'f' + (++seq);
      pending[id] = resolve;
      post('fetch', {
        id: id,
        url: String(url),
        headers: headers || {},
        method: method || 'GET',
        body: body == null ? null : String(body)
      });
    });
  };

  window.fetchv3 = window.fetchv2;

  var solvePending = {};
  window.__resolveSolveSite = function (id, text) {
    var done = solvePending[id];
    if (!done) return;
    delete solvePending[id];
    var parsed = null;
    try { parsed = JSON.parse(text); } catch (_) { parsed = null; }
    done(parsed || {});
  };
  window.solveSite = function (url) {
    return new Promise(function (resolve) {
      var id = 's' + (++seq);
      solvePending[id] = resolve;
      post('solveSite', { id: id, url: String(url) });
    });
  };

  window.fetch = function (url, options) {
    var cfg = options || {};
    return window.fetchv2(
      typeof url === 'string' ? url : String(url),
      cfg.headers || {},
      cfg.method || 'GET',
      cfg.body == null ? null : String(cfg.body)
    ).then(function (res) {
      return {
        ok: res.ok,
        status: res.status,
        headers: res.headers || {},
        text: function () { return Promise.resolve(res.body); },
        json: function () {
          try { return Promise.resolve(JSON.parse(res.body)); }
          catch (e) { return Promise.reject(e); }
        }
      };
    });
  };

  window.__callModule = async function (callId, fn, argsJson) {
    try {
      var target = globalThis[fn];
      if (typeof target !== 'function') {
        throw new Error('The module does not export ' + fn + '()');
      }
      var args = argsJson ? JSON.parse(argsJson) : [];
      var value = await target.apply(null, args);
      post('call', { id: callId, ok: true, data: JSON.stringify(value === undefined ? null : value) });
    } catch (e) {
      post('call', { id: callId, ok: false, error: String((e && e.message) || e) });
    }
  };

  var originalLog = console.log ? console.log.bind(console) : function () {};
  console.log = function () {
    var parts = [];
    for (var i = 0; i < arguments.length; i++) {
      var value = arguments[i];
      if (typeof value === 'string') { parts.push(value); continue; }
      try { parts.push(JSON.stringify(value)); } catch (_) { parts.push(String(value)); }
    }
    post('log', { message: parts.join(' ') });
    try { originalLog.apply(console, arguments); } catch (_) {}
  };

  window.onerror = function (message) {
    post('log', { message: 'uncaught: ' + String(message) });
  };
})();
</script>
</body>
</html>
''';
}
