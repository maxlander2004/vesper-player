import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/search/search_engine.dart';

void main() {
  test('25 modules: first real result paints fast, silent modules drop at 8 s',
      () async {
    final sw = Stopwatch()..start();
    final never = Completer<List<String>>().future;
    final fast = Future<List<String>>.delayed(
      const Duration(milliseconds: 20),
      () => const ['Continuum'],
    );
    final painted = <String>[];
    final dropped = <String>[];
    var firstMs = -1;
    await runParallelSearchTasks<List<String>>(
      [
        for (var i = 0; i < 24; i++) () => never,
        () => fast,
      ],
      onResult: (items) {
        if (firstMs < 0) firstMs = sw.elapsedMilliseconds;
        painted.addAll(items);
      },
      onError: (_) => dropped.add('slow'),
      timeout: kSearchTimeout,
    );
    final doneMs = sw.elapsedMilliseconds;
    // ignore: avoid_print
    print('continuum timing: first=${firstMs}ms done=${doneMs}ms');

    expect(painted, ['Continuum']);
    expect(firstMs, lessThan(1000));
    expect(dropped.length, 24);
    expect(doneMs, greaterThanOrEqualTo(7900));
    expect(doneMs, lessThan(10000));

    // A dropped or loading module leaves no visible section or skeleton.
    final sections = <SearchSectionState>[
      const SearchSectionState(id: 'slow', itemCount: 0, dropped: true),
      const SearchSectionState(id: 'loading', itemCount: 0, loading: true),
      const SearchSectionState(id: 'fast', itemCount: 1),
    ];
    expect(visibleSearchSections(sections).map((s) => s.id), ['fast']);
  });

  test('first real result paints before the slow modules finish', () async {
    final fast = Completer<String>();
    final slow = Completer<String>();
    final painted = <String>[];
    final run = runParallelSearchTasks<String>(
      [() => slow.future, () => fast.future],
      onResult: painted.add,
      onError: (_) {},
      timeout: const Duration(seconds: 2),
    );
    final sections = <SearchSectionState>[];
    fast.complete('Continuum');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    sections.add(SearchSectionState(
      id: 'fast',
      itemCount: painted.length,
      loading: false,
    ));
    expect(visibleSearchSections(sections).map((s) => s.id), ['fast']);
    expect(painted, ['Continuum']);
    slow.complete('late');
    await run;
  });
}
