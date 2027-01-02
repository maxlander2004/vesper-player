// Renders screens to PNG files so the design can be looked at without a phone.
// Runs only with VESPER_PREVIEW=1; the normal test run skips it.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/core/db/app_database.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/plugin/plugin_manager.dart';
import 'package:vesper_player/core/update/update_controller.dart';
import 'package:vesper_player/ui/detail_screen.dart';
import 'package:vesper_player/ui/home_screen.dart';
import 'package:vesper_player/ui/library_screen.dart';
import 'package:vesper_player/ui/settings_screen.dart';
import 'package:vesper_player/ui/vesper_theme.dart';

import 'support/fake_module.dart';

final bool _skip = Platform.environment['VESPER_PREVIEW'] != '1';

class _PreviewState extends FakeAppState {
  _PreviewState({required super.modules, required super.runtimes});

  @override
  Future<void> reloadContinueWatching() async {}
}

Future<void> _font(String family, List<String> paths) async {
  final loader = FontLoader(family);
  for (final path in paths) {
    final file = File(path);
    if (!file.existsSync()) continue;
    loader.addFont(
        Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
}

Future<void> _shoot(WidgetTester tester, String name, Widget screen) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.75;
  addTearDown(tester.view.reset);

  final module = fakeModule('demo', name: 'Demo source');
  final runtime = FakeModuleRuntime(
    detailResult: MediaDetail(
      item: const MediaItem(id: '1', title: 'Night Harbour'),
      overview: 'A harbour pilot finds a message that should not exist, and '
          'has one night to work out who sent it.',
      episodes: <Episode>[
        for (var i = 1; i <= 5; i++)
          Episode(id: '$i', title: 'Episode $i: The long tide', number: i),
      ],
    ),
  );
  final state = _PreviewState(
    modules: [module],
    runtimes: {'demo': runtime},
  )..library = <SavedItem>[
      for (final title in ['Night Harbour', 'Glass Orchard', 'Paper Kites',
          'The Quiet Mile'])
        SavedItem(
          key: title,
          moduleId: 'demo',
          title: title,
          payload: '{}',
          addedAt: DateTime(2027),
        ),
    ];
  const boundary = ValueKey('preview');
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: state),
        ChangeNotifierProvider<PluginManager>(
            create: (_) => PluginManager(state: state)),
        ChangeNotifierProvider<UpdateController>(
            create: (_) => UpdateController(checkUrl: '')),
      ],
      child: RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: vesperTheme(),
          home: screen,
        ),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
  await tester.runAsync(() async {
    final render =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(boundary));
    final image = await render.toImage(pixelRatio: 1.5);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final out = File('build/previews/$name.png')..createSync(recursive: true);
    out.writeAsBytesSync(png!.buffer.asUint8List());
  });
  await tester.pumpWidget(const SizedBox.shrink());
}

void main() {
  setUpAll(() async {
    if (_skip) return;
    await _font('Outfit', [
      for (final w in ['400Regular', '500Medium', '600SemiBold', '700Bold'])
        'assets/fonts/Outfit_$w.ttf',
    ]);
    final sdk = Platform.environment['FLUTTER_ROOT'] ?? '';
    await _font('MaterialIcons',
        ['$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
  });

  testWidgets('home', (tester) async {
    await _shoot(tester, 'home', const Scaffold(body: HomeScreen()));
  }, skip: _skip);

  testWidgets('movie page', (tester) async {
    await _shoot(
      tester,
      'movie',
      DetailScreen(
        module: fakeModule('demo', name: 'Demo source'),
        item: const MediaItem(id: '1', title: 'Night Harbour'),
      ),
    );
  }, skip: _skip);

  testWidgets('library', (tester) async {
    await _shoot(tester, 'library', const Scaffold(body: LibraryScreen()));
  }, skip: _skip);

  testWidgets('settings', (tester) async {
    await _shoot(tester, 'settings', const SettingsScreen(embedded: true));
  }, skip: _skip);
}
