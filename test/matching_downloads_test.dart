import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/core/continue_watching_playback.dart';
import 'package:vesper_player/core/db/app_database.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/module/module_runtime.dart';
import 'package:vesper_player/core/title_matcher.dart';
import 'package:vesper_player/ui/detail_screen.dart';
import 'package:vesper_player/ui/player_screen.dart';
import 'package:vesper_player/ui/native_player_screen.dart';

import 'support/fake_module.dart';

const _epS1E3 = Episode(id: 'p-s1e3', title: 'Ep 3', season: 1, number: 3);
const _epS2E3 = Episode(id: 'p-s2e3', title: 'Ep 3', season: 2, number: 3);
const _backupEpS1E3 = Episode(id: 'b-s1e3', title: 'Ep 3', season: 1, number: 3);
const _backupEpS2E3 = Episode(id: 'b-s2e3', title: 'Ep 3', season: 2, number: 3);

MediaItem _showItem(String id, {String title = 'Show', int year = 2024}) =>
    MediaItem(
      id: id,
      title: title,
      payload: <String, dynamic>{'year': year, 'type': 'series'},
    );

void main() {
  setUp(() => SourceInfoService.instance.clearCache());

  group('slow module', () {
    testWidgets(
        'a module answering after 25 s still plays with one resolve and shows Still trying',
        (tester) async {
      final item = _showItem('show-1');
      final source = const StreamSource(
        url: 'https://cdn.test/s2e3-720.mp4',
        type: 'mp4',
        quality: '720p',
      );
      SourceInfoService.instance.debugSetResult(
        source.url,
        source.quality,
        const ProbeResult(
          total: 0,
          isEstimate: false,
          source: 'HEAD',
          debugLog: '',
          status: 'ok',
          reason: '',
        ),
      );
      final runtime = FakeModuleRuntime(
        searchResults: [item],
        detailResult: MediaDetail(
          item: item,
          year: 2024,
          episodes: const [_epS2E3],
        ),
        sourcesFor: (media, episode) async {
          if (episode == null) {
            return const <StreamSource>[
              StreamSource(url: 'https://cdn.test/check.mp4', type: 'mp4'),
            ];
          }
          await Future<void>.delayed(const Duration(seconds: 25));
          return <StreamSource>[source];
        },
      );
      final module = fakeModule('slow', name: 'Slow');
      final state = FakeAppState(
        modules: [module],
        runtimes: {'slow': runtime},
      );
      NativePlayerScreen? opened;
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: MaterialApp(
            home: DetailScreen(
              module: module,
              item: item,
              onOpenPlayer: (screen) => opened = screen,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.scrollUntilVisible(
        find.byIcon(Icons.play_arrow),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byIcon(Icons.play_arrow), findsWidgets);

      await tester.tap(find.byIcon(Icons.play_arrow).first);
      await tester.pump();
      await tester.pump(const Duration(seconds: 13));
      expect(find.text('Still trying…'), findsOneWidget);
      expect(opened, isNull);

      await tester.pump(const Duration(seconds: 13));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(opened, isNotNull);
      expect(opened!.episode?.season, 2);
      expect(opened!.episode?.number, 3);
      expect(opened!.source.url, source.url);
      // The warm-up and Play shared one resolve of S2E3, with no second ask.
      final episodeCalls =
          runtime.sourceEpisodes.where((e) => e != null).toList();
      expect(episodeCalls, hasLength(1));
    });
  });

  group('Try another source', () {
    testWidgets('a wrong first result is never opened', (tester) async {
      final opened = _showItem('show-1');
      final wrong = _showItem('wrong-1', title: 'Another Movie', year: 2010);
      final good = _showItem('good-1');
      final primary = fakeModule('primary', name: 'Primary');
      final backup = fakeModule('backup', name: 'Backup');
      final primaryRuntime = FakeModuleRuntime(
        detailError: ModuleRuntimeException('boom'),
      );
      final backupRuntime = FakeModuleRuntime(
        searchResults: [wrong, good],
        detailResult: MediaDetail(
          item: good,
          year: 2024,
          episodes: const [_epS2E3],
        ),
        sourcesFor: (media, episode) async => const <StreamSource>[
          StreamSource(url: 'https://backup.test/ep.mp4', type: 'mp4'),
        ],
      );
      final state = FakeAppState(
        modules: [primary, backup],
        runtimes: {'primary': primaryRuntime, 'backup': backupRuntime},
      );
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: MaterialApp(
            home: DetailScreen(module: primary, item: opened),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Try another source'), findsOneWidget);

      await tester.tap(find.text('Try another source'));
      await tester.pumpAndSettle();

      // The wrong first result is skipped; only the matching title opens.
      expect(find.text('Another Movie'), findsNothing);
      final screen = tester.widget<DetailScreen>(find.byType(DetailScreen));
      expect(screen.item.id, 'good-1');
      expect(screen.module.moduleId, 'backup');
    });

    testWidgets('no match shows a clear message and stays', (tester) async {
      final opened = _showItem('show-1');
      final wrong = _showItem('wrong-1', title: 'Another Movie', year: 2010);
      final primary = fakeModule('primary', name: 'Primary');
      final backup = fakeModule('backup', name: 'Backup');
      final state = FakeAppState(
        modules: [primary, backup],
        runtimes: {
          'primary': FakeModuleRuntime(
            detailError: ModuleRuntimeException('boom'),
          ),
          'backup': FakeModuleRuntime(searchResults: [wrong]),
        },
      );
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: MaterialApp(
            home: DetailScreen(module: primary, item: opened),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Try another source'));
      await tester.pumpAndSettle();
      expect(find.text('No other source found for this title.'), findsOneWidget);
      expect(find.byType(DetailScreen), findsOneWidget);
      final screen = tester.widget<DetailScreen>(find.byType(DetailScreen));
      expect(screen.item.id, 'show-1');
    });
  });

  group('episode routing', () {
    test('S2E3 resolves S2E3 and never S1E3', () async {
      final item = _showItem('show-1');
      final runtime = FakeModuleRuntime(
        searchResults: [item],
        detailResult: MediaDetail(
          item: item,
          year: 2024,
          episodes: const [_epS1E3, _epS2E3],
        ),
        sourcesFor: (media, episode) async {
          if (episode != null && sameEpisode(episode, 2, 3)) {
            return const <StreamSource>[
              StreamSource(url: 'https://cdn.test/s2e3.mp4', type: 'mp4'),
            ];
          }
          return const <StreamSource>[];
        },
      );
      final module = fakeModule('m');
      final state = FakeAppState(
        modules: [module],
        runtimes: {'m': runtime},
      );
      final routed = await state.router.routeSources(
        'Show',
        episodeNumber: 3,
        seasonNumber: 2,
        year: 2024,
        type: 'series',
      );
      expect(routed, isNotNull);
      expect(routed!.sources.single.url, 'https://cdn.test/s2e3.mp4');
      expect(routed.episode?.season, 2);
      expect(routed.episode?.number, 3);
      expect(routed.episode?.id, 'p-s2e3');
      expect(runtime.sourceEpisodes.where((e) => e != null).single?.id,
          'p-s2e3');
    });

    test('missing S2E3 fails clearly', () async {
      final item = _showItem('show-1');
      final runtime = FakeModuleRuntime(
        searchResults: [item],
        detailResult: MediaDetail(
          item: item,
          year: 2024,
          episodes: const [_epS1E3],
        ),
        sourcesFor: (media, episode) async => const <StreamSource>[
          StreamSource(url: 'https://cdn.test/wrong.mp4', type: 'mp4'),
        ],
      );
      final module = fakeModule('m');
      final state = FakeAppState(
        modules: [module],
        runtimes: {'m': runtime},
      );
      final routed = await state.router.routeSources(
        'Show',
        episodeNumber: 3,
        seasonNumber: 2,
        year: 2024,
        type: 'series',
        );
      expect(routed, isNotNull);
      expect(routed!.sources, isEmpty);
      expect(routed.primaryReason, 'no episode S2E3');
    });
  });

  group('Continue Watching resume', () {
    test('resumes S2E3 after the first source fails, at the saved position',
        () async {
      final item = _showItem('show-1');
      final savedEpisode = const Episode(
        id: 'p-s2e3',
        title: 'Ep 3',
        season: 2,
        number: 3,
      );
      final entry = ContinueWatchingEntry(
        key: 'primary:show-1:p-s2e3',
        moduleId: 'primary',
        itemId: 'show-1',
        episodeId: savedEpisode.id,
        title: 'Show',
        subtitle: '2024',
        payload: jsonEncode(item.toJson()),
        episodeJson: jsonEncode(savedEpisode.toJson()),
        season: 2,
        episodeNumber: 3,
        lastQuality: '720p',
        positionMs: 754000,
        durationMs: 2400000,
        updatedAt: DateTime(2026),
      );
      final primaryRuntime = FakeModuleRuntime(
        searchResults: [item],
        detailResult: MediaDetail(
          item: item,
          year: 2024,
          episodes: const [_epS1E3, _epS2E3],
        ),
        sourcesFor: (media, episode) async => const <StreamSource>[],
      );
      final backupItem = _showItem('backup-show-1');
      final backupRuntime = FakeModuleRuntime(
        searchResults: [backupItem],
        detailResult: MediaDetail(
          item: backupItem,
          year: 2024,
          episodes: const [_backupEpS1E3, _backupEpS2E3],
        ),
        sourcesFor: (media, episode) async {
          if (episode != null && sameEpisode(episode, 2, 3)) {
            return const <StreamSource>[
              StreamSource(
                url: 'https://backup.test/s2e3-720.mp4',
                type: 'mp4',
                quality: '720p',
              ),
            ];
          }
          return const <StreamSource>[];
        },
      );
      final primary = fakeModule('primary', name: 'Primary');
      final backup = fakeModule('backup', name: 'Backup');
      final state = FakeAppState(
        modules: [primary, backup],
        runtimes: {'primary': primaryRuntime, 'backup': backupRuntime},
        settings: {'plugins.backup': '1'},
      );
      final result = await prepareContinueWatchingOpen(state, entry);
      expect(result.ok, isTrue);
      expect(result.module?.moduleId, 'backup');
      expect(result.episode?.season, 2);
      expect(result.episode?.number, 3);
      expect(result.episode?.id, 'b-s2e3');
      expect(result.source?.url, 'https://backup.test/s2e3-720.mp4');
      expect(result.resumeMs, 754000);
      // The backup only ever answered for its own S2E3.
      final asked = backupRuntime.sourceEpisodes
          .where((e) => e != null)
          .map((e) => e!.id)
          .toList();
      expect(asked, ['b-s2e3']);
    });

    test('a saved episode missing from the source fails clearly', () async {
      final item = _showItem('show-1');
      final entry = ContinueWatchingEntry(
        key: 'primary:show-1:p-s2e3',
        moduleId: 'primary',
        itemId: 'show-1',
        title: 'Show',
        payload: jsonEncode(item.toJson()),
        season: 2,
        episodeNumber: 3,
        positionMs: 50000,
        durationMs: 2400000,
        updatedAt: DateTime(2026),
      );
      final runtime = FakeModuleRuntime(
        searchResults: [item],
        detailResult: MediaDetail(
          item: item,
          year: 2024,
          episodes: const [_epS1E3],
        ),
        sourcesFor: (media, episode) async => const <StreamSource>[
          StreamSource(url: 'https://cdn.test/other.mp4', type: 'mp4'),
        ],
      );
      final primary = fakeModule('primary', name: 'Primary');
      final state = FakeAppState(
        modules: [primary],
        runtimes: {'primary': runtime},
      );
      final result = await prepareContinueWatchingOpen(state, entry);
      expect(result.ok, isFalse);
      expect(result.error, kContinueWatchingMissingEpisode);
      expect(runtime.sourceEpisodes, isEmpty);
    });
  });
}
