import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/plugin/module_plugin.dart';
import 'package:vesper_player/core/module/module_runtime.dart';
import 'package:vesper_player/core/search/search_engine.dart';
import 'package:vesper_player/core/search/search_results.dart';
import 'package:vesper_player/core/db/app_database.dart';

import 'support/fake_module.dart';

class _DelayedRuntime extends ModuleRuntime {
  _DelayedRuntime(this.delay, this.items, {this.error, this.never = false});
  final Duration delay;
  final List<MediaItem> items;
  final Object? error;
  final bool never;

  @override
  Future<void> load(InstalledModule module) async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<List<MediaItem>> home({int page = 1}) async => const [];

  @override
  Future<List<MediaItem>> search(String query, {int page = 1}) async {
    await Future<void>.delayed(delay);
    if (never) {
      final c = Completer<void>();
      await c.future;
    }
    final e = error;
    if (e != null) throw e;
    return items;
  }

  @override
  Future<MediaDetail> detail(MediaItem item) async => MediaDetail(item: item);

  @override
  Future<List<StreamSource>> sources(MediaItem item, {Episode? episode}) async =>
      const [];

  @override
  String get describe => 'delayed';
}

void main() {
  test('relevance puts Continuum (2012) first', () {
    final items = <MediaItem>[
      MediaItem(id: '1', title: 'Continuum FM'),
      MediaItem(id: '2', title: 'Continuum 1'),
      MediaItem(id: '3', title: 'Continuum: 1. Initiation'),
      MediaItem(id: '4', title: 'Continuum (2012)'),
      MediaItem(id: '5', title: 'Continuum: Parts 1 & 2'),
    ];
    items.sort((a, b) => compareSearchItems(a, b, 'continuum'));
    expect(items.first.title, 'Continuum (2012)');
  });

  test('addon filter drops unrelated titles and keeps Continuum', () {
    final items = <MediaItem>[
      MediaItem(id: 'a', title: 'Stargate: Continuum'),
      MediaItem(id: 'b', title: 'Notes From The'),
      MediaItem(id: 'c', title: 'Continuum'),
      MediaItem(id: 'd', title: 'Cobra Kai Season'),
    ];
    final filtered = filterAddonItems(items, 'continuum');
    expect(filtered.map((i) => i.title).toList(),
        containsAll(['Stargate: Continuum', 'Continuum']));
    expect(filtered.map((i) => i.title), isNot(contains('Notes From The')));
    expect(filtered.map((i) => i.title), isNot(contains('Cobra Kai Season')));
  });

  test('short search reasons map to the required messages', () {
    expect(shortSearchReason(TimeoutException('x')), 'Timed out');
    expect(shortSearchReason(Exception('HTTP 0')), 'Cannot reach the server');
    expect(shortSearchReason(Exception('HTTP 403')), 'Provider is busy, try again.');
  });

  test('debug line lists every selected module', () {
    final line = formatSearchDebugLine(<SearchDebugModule>[
      const SearchDebugModule(name: 'MovieDB', count: 20),
      const SearchDebugModule(name: 'Movy', count: 0, error: 'Timed out'),
      const SearchDebugModule(name: 'XStream', count: 20),
    ], firstResultMs: 52);
    expect(line, contains('MovieDB 20'));
    expect(line, contains('Movy 0 (Timed out)'));
    expect(line, contains('XStream 20'));
    expect(line, contains('first result 52 ms'));
  });

  test('search engine reports a row for every module, no stream probe', () async {
    final manyItems = List.generate(
      5,
      (i) => MediaItem(id: 'm$i', title: 'Continuum (2012)'),
    );
    final modules = <InstalledModule>[
      fakeModule('many', name: 'Many'),
      fakeModule('none', name: 'None'),
      fakeModule('err', name: 'Err'),
      fakeModule('timeout', name: 'Timeout'),
      fakeModule('slow', name: 'Slow'),
    ];
    final runtimes = <String, ModuleRuntime>{
      'many': FakeModuleRuntime(searchResults: manyItems),
      'none': FakeModuleRuntime(searchResults: const <MediaItem>[]),
      'err': FakeModuleRuntime(searchError: Exception('Cannot reach the server')),
      'timeout': _DelayedRuntime(const Duration(seconds: 21), const <MediaItem>[],
          never: true),
      'slow': _DelayedRuntime(
        const Duration(milliseconds: 100),
        <MediaItem>[MediaItem(id: 's', title: 'Continuum (2012)')],
      ),
    };
    final state = FakeAppState(modules: modules, runtimes: runtimes);
    final engine = SearchEngine(state: state, totalCap: const Duration(seconds: 22));
    final pages = <String, int>{};
    final errors = <String, String>{};
    await engine.search(
      query: 'continuum',
      selectedPlugins: modules.map((m) => m.moduleId).toSet(),
      selectedTypes: <String>{},
      onPage: (id, page) => pages[id] = page.items.length,
      onError: (id, e) => errors[id] = shortSearchReason(e),
    );
    expect(pages['many'], 5);
    expect(pages['none'], 0);
    expect(pages.containsKey('slow'), isTrue);
    expect(errors['err'], 'Cannot reach the server');
    expect(errors['timeout'], 'Timed out');
    // No stream probe hid any result: the many module still has all 5.
    expect(pages['many'], manyItems.length);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
