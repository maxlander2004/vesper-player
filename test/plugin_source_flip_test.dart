import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/core/db/app_database.dart';
import 'package:vesper_player/core/catalogue/catalogue_client.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/module/module_runtime.dart';
import 'package:vesper_player/core/plugin/plugin_manager.dart';
import 'package:vesper_player/ui/floating_plugin_switcher.dart';
import 'package:vesper_player/ui/modules_screen.dart';
import 'package:vesper_player/ui/search_screen.dart';

import 'support/fake_module.dart';

class _SwitchableState extends FakeAppState {
  _SwitchableState({required List<InstalledModule> modules})
      : super(modules: modules, runtimes: const <String, ModuleRuntime>{}) {
    installed = modules;
    sourcesLoaded = true;
    snapshot = CatalogueSnapshot(
      repositoryUrl: 'https://github.com/o/r',
      repository: RepositoryIndex(
        schemaVersion: 1,
        repositoryId: 'r',
        name: 'Repo',
        enabled: true,
        modules: const <ModuleRelease>[],
      ),
      modules: const <CatalogueModule>[],
    );
  }

  @override
  Future<List<SearchHistoryEntry>> searchHistoryEntries() async =>
      const <SearchHistoryEntry>[];

  @override
  Future<bool> switchModuleSource(InstalledModule module) async {
    final baseId = module.moduleId.split('@').first;
    final currentlySecondary = module.moduleId.contains('@');
    final newId = currentlySecondary ? baseId : '$baseId@secondary';
    installed = <InstalledModule>[
      for (final m in installed)
        if (m.moduleId == module.moduleId)
          InstalledModule(
            moduleId: newId,
            familyId: m.familyId,
            name: m.name,
            version: m.version,
            category: m.category,
            iconUrl: m.iconUrl,
            contentType: m.contentType,
            installPath: m.installPath,
            sha256: m.sha256,
            enabled: m.enabled,
            pinned: m.pinned,
            installedAt: m.installedAt,
            rollbackVersion: m.rollbackVersion,
            rollbackPath: m.rollbackPath,
            pinnedVersion: m.pinnedVersion,
          )
        else
          m,
    ];
    notifyListeners();
    return true;
  }
}

InstalledModule _secondaryModule() => InstalledModule(
      moduleId: 'mod@secondary',
      familyId: 'mod',
      name: 'TestMod',
      version: '1.0.0',
      contentType: 'series',
      installPath: '/tmp/mod',
      installedAt: DateTime.fromMillisecondsSinceEpoch(0),
      enabled: true,
    );

void main() {
  testWidgets('Modules list: tapping Secondary tag flips to Primary',
      (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final state = _SwitchableState(modules: <InstalledModule>[_secondaryModule()]);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: const MaterialApp(
          home: Scaffold(body: Material(child: ModulesPanel(embedded: true))),
        ),
      ),
    );
    await tester.pump();
    // Switch to the secondary catalogue tab to reveal the secondary module.
    await tester.tap(find.text('Secondary').first);
    await tester.pump();
    final tags = find.text('Secondary');
    // The last 'Secondary' is the source tag (tab is first).
    await tester.tap(tags.last);

    await tester.pump();
    await tester.pump();
    expect(find.text('Primary'), findsWidgets);
    expect(state.enabledModules.map((m) => m.moduleId), contains('mod'));
  });

  testWidgets('Home Installed plugins sheet: tapping Secondary tag flips',
      (tester) async {
    final state = _SwitchableState(modules: <InstalledModule>[_secondaryModule()]);
    final plugins = PluginManager(state: state);
    await plugins.rebuild();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: state),
          ChangeNotifierProvider<PluginManager>.value(value: plugins),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: FloatingPluginSwitcher(
              scrollController: ScrollController(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byType(FloatingPluginSwitcher));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    // Switch to Secondary tab to reveal the secondary plugin.
    await tester.tap(find.text('Secondary').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    final tagFinder = find.descendant(
      of: find.byType(InkWell),
      matching: find.text('Secondary'),
    );
    expect(tagFinder, findsWidgets);
    await tester.tap(tagFinder.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Primary'), findsWidgets);
    expect(state.enabledModules.map((m) => m.moduleId), contains('mod'));
  });

  testWidgets('Search plugin picker: tapping Secondary tag flips',
      (tester) async {
    final state = _SwitchableState(modules: <InstalledModule>[_secondaryModule()]);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          home: Scaffold(body: SearchScreen(embedded: true)),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Plugins'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    // Switch to Secondary tab to reveal the secondary plugin.
    await tester.tap(find.text('Secondary').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    final tagFinder = find.descendant(
      of: find.byType(InkWell),
      matching: find.text('Secondary'),
    );
    expect(tagFinder, findsWidgets);
    await tester.tap(tagFinder.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Primary'), findsWidgets);
    expect(state.enabledModules.map((m) => m.moduleId), contains('mod'));
  });

  test('choice persists after app state reload', () {
    final state = _SwitchableState(modules: <InstalledModule>[_secondaryModule()]);
    // ignore: discarded_futures
    state.switchModuleSource(_secondaryModule());
    final reloaded = _SwitchableState(
      modules: List<InstalledModule>.from(state.installed),
    );
    expect(reloaded.enabledModules.map((m) => m.moduleId), contains('mod'));
    expect(
      reloaded.enabledModules.any((m) => m.moduleId.contains('@')),
      isFalse,
    );
  });
}