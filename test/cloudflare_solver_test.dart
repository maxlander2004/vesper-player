import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/cloudflare/cloudflare_solver.dart';

void main() {
  group('CloudflareChallenge', () {
    test('detects 403 with Just a moment', () {
      expect(
        CloudflareChallenge.isChallenge(
          status: 403,
          body: '<html>Just a moment...</html>',
        ),
        isTrue,
      );
    });

    test('detects cf-mitigated header', () {
      expect(
        CloudflareChallenge.isChallenge(
          status: 200,
          headers: const <String, String>{'cf-mitigated': 'challenge'},
        ),
        isTrue,
      );
    });

    test('does not flag a normal 403', () {
      expect(
        CloudflareChallenge.isChallenge(
          status: 403,
          body: 'forbidden',
        ),
        isFalse,
      );
    });
  });

  group('cookie store and reuse', () {
    test('stores and returns valid cookies', () async {
      final store = CloudflareCookieStore();
      // Seed in-memory via a solver.
      final solver = CloudflareSolver(
        store: store,
        cookieLifetime: const Duration(minutes: 30),
      );
      solver.seedCookie('example.com');
      expect(solver.hasValidCookies('example.com'), isTrue);
      expect(solver.cookieHeader('example.com'), contains('cf_clearance'));
    });

    test('expired cookies are not reused', () async {
      final store = CloudflareCookieStore();
      store.seed('example.com', <CloudflareCookie>[
        CloudflareCookie(
          name: 'cf_clearance',
          value: 'old',
          domain: 'example.com',
          expires: DateTime.now().subtract(const Duration(minutes: 1)),
        ),
      ]);
      final solver = CloudflareSolver(store: store);
      expect(solver.hasValidCookies('example.com'), isFalse);
      expect(solver.cookieHeader('example.com'), isEmpty);
    });
  });

  group('manual sheet once-then-quiet', () {
    test('declined domain skips interactive solver', () async {
      var interactiveCalls = 0;
      final solver = CloudflareSolver(
        passiveLoader: (_) async => const <CloudflareCookie>[],
        interactiveSolver: (_) async {
          interactiveCalls++;
          return false;
        },
      );
      await solver.decline('example.com');
      final ok = await solver.solve('example.com', interactive: true);
      expect(ok, isFalse);
      expect(interactiveCalls, 0);
    });

    test('interactive success clears declined state', () async {
      final solver = CloudflareSolver(
        passiveLoader: (_) async => const <CloudflareCookie>[],
        interactiveSolver: (_) async => true,
        cookieReader: (_) async => <CloudflareCookie>[
          CloudflareCookie(
            name: 'cf_clearance',
            value: 'v',
            domain: 'example.com',
            expires: DateTime.now().add(const Duration(minutes: 30)),
          ),
        ],
      );
      final ok = await solver.solve('example.com', interactive: true);
      expect(ok, isTrue);
      expect(solver.isDeclined('example.com'), isFalse);
    });
  });

  group('warm-up queue', () {
    test('skips valid cookies and solves others in order', () async {
      final solved = <String>[];
      final solver = CloudflareSolver(
        passiveLoader: (domain) async {
          solved.add(domain);
          return <CloudflareCookie>[
            CloudflareCookie(
              name: 'cf_clearance',
              value: 'v',
              domain: domain,
              expires: DateTime.now().add(const Duration(minutes: 30)),
            ),
          ];
        },
      );
      solver.seedCookie('already.com');
      await solver.warmUp(<String>['already.com', 'example.com', 'example.com']);
      expect(solved, equals(<String>['example.com']));
      expect(solver.hasValidCookies('example.com'), isTrue);
    });
  });
}
