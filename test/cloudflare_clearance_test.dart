import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/cloudflare_clearance.dart';

class _FakeSession implements CloudflareWebViewSession {
  _FakeSession(this._cookies, this._html, this._ua, {this.challenge = false});

  final Map<String, String> _cookies;
  final String _html;
  final String _ua;
  final bool challenge;

  @override
  String get userAgent => _ua;

  @override
  Future<String> currentUrl() async => 'https://example.com';

  @override
  Future<String> pageHtml() async => _html;

  @override
  Future<Map<String, String>> cookies(Uri url) async =>
      Map<String, String>.from(_cookies);

  @override
  Future<bool> isChallenge() async => challenge;

  @override
  Future<void> close() async {}
}

class _FakeOpener implements CloudflareWebViewOpener {
  _FakeOpener(this.session);

  final CloudflareWebViewSession session;
  int openCount = 0;

  @override
  Future<CloudflareWebViewSession> open(
    Uri url, {
    required String userAgent,
    bool hidden = true,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    openCount++;
    return session;
  }
}

void main() {
  test('saves and reuses a clearance across manager instances', () async {
    final store = MemoryCloudflareClearanceStore();
    final clock = _MutableClock(DateTime(2026, 1, 1));
    final opener = _FakeOpener(_FakeSession(
      <String, String>{'cf_clearance': 'abc', 'session': 'xyz'},
      '<html>ok</html>',
      'Mozilla/5.0 Test',
    ));
    final manager = CloudflareClearanceManager(
      store: store,
      opener: opener,
      now: clock.now,
    );

    final saved = await manager.solveQuietly('https://example.com/page');
    expect(saved, isNotNull);
    expect(saved!.cookies['cf_clearance'], 'abc');

    final reloaded = CloudflareClearanceManager(
      store: store,
      opener: opener,
      now: clock.now,
    );
    final loaded = await reloaded.load('example.com');
    expect(loaded, isNotNull);
    expect(loaded!.cookieHeader, contains('cf_clearance=abc'));
    expect(loaded.userAgent, 'Mozilla/5.0 Test');
  });

  test('renews an expired clearance quietly', () async {
    final store = MemoryCloudflareClearanceStore();
    final clock = _MutableClock(DateTime(2026, 1, 1));
    final first = _FakeOpener(_FakeSession(
      <String, String>{'cf_clearance': 'old'},
      'ok',
      'UA1',
    ));
    final manager = CloudflareClearanceManager(
      store: store,
      opener: first,
      now: clock.now,
    );
    await manager.solveQuietly('https://example.com');

    // Expire it.
    final expired = (await manager.load('example.com'))!
        .copyWith(expiresAt: clock.now().subtract(const Duration(minutes: 1)));
    await store.save(expired);

    final secondSession = _FakeSession(
      <String, String>{'cf_clearance': 'new'},
      'ok',
      'UA2',
    );
    final secondOpener = _FakeOpener(secondSession);
    final renewedManager = CloudflareClearanceManager(
      store: store,
      opener: secondOpener,
      now: clock.now,
    );

    int prompts = 0;
    final clearance = await renewedManager.ensureClearance(
      'https://example.com',
      userAction: false,
      background: true,
    );
    expect(prompts, 0);
    expect(clearance, isNotNull);
    expect(clearance!.cookies['cf_clearance'], 'new');
    expect(secondOpener.openCount, 1);
  });

  test('prompts at most once per source visit and only on user action', () async {
    final store = MemoryCloudflareClearanceStore();
    final clock = _MutableClock(DateTime(2026, 1, 1));
    final opener = _FakeOpener(_FakeSession(
      <String, String>{},
      'Just a moment',
      'UA',
      challenge: true,
    ));
    int promptCount = 0;
    final manager = CloudflareClearanceManager(
      store: store,
      opener: opener,
      now: clock.now,
      onPrompt: (url) async {
        promptCount++;
        return null;
      },
    );

    // Background refresh never prompts.
    await manager.ensureClearance(
      'https://example.com',
      background: true,
    );
    expect(promptCount, 0);

    // First user action prompts once.
    await manager.ensureClearance(
      'https://example.com',
      userAction: true,
    );
    expect(promptCount, 1);
    expect(manager.promptedThisVisit('example.com'), isTrue);

    // Second action in the same visit does not prompt.
    await manager.ensureClearance(
      'https://example.com',
      userAction: true,
    );
    expect(promptCount, 1);

    // A new visit allows another prompt.
    manager.beginVisit('example.com');
    await manager.ensureClearance(
      'https://example.com',
      userAction: true,
    );
    expect(promptCount, 2);
  });

  test('solveSite returns rendered page cookies and user agent', () async {
    final store = MemoryCloudflareClearanceStore();
    final clock = _MutableClock(DateTime(2026, 1, 1));
    final opener = _FakeOpener(_FakeSession(
      <String, String>{'cf_clearance': 'token', 'other': 'value'},
      '<html>rendered</html>',
      'Mozilla/5.0 WebView',
    ));
    final manager = CloudflareClearanceManager(
      store: store,
      opener: opener,
      now: clock.now,
    );

    final result = await manager.solveSite('https://example.com/challenge');
    expect(result.solved, isTrue);
    expect(result.html, contains('rendered'));
    expect(result.cookies['cf_clearance'], 'token');
    expect(result.userAgent, 'Mozilla/5.0 WebView');
    final saved = await store.load('example.com');
    expect(saved, isNotNull);
    expect(saved!.cookies['cf_clearance'], 'token');
  });
}

class _MutableClock {
  _MutableClock(this._value);

  final DateTime _value;

  DateTime now() => _value;
}
