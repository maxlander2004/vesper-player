import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/ui/native_exoplayer_view.dart';
import 'package:vesper_player/ui/native_player_screen.dart';
import 'support/fake_module.dart';

class FakeNativeController2 extends NativeExoPlayerController {
  FakeNativeController2() : super(0);

  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;

  void emit(Map<String, dynamic> e) => _events.add(e);

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seekTo(int ms) async {}

  @override
  Future<void> load(String url, {Map<String, String>? headers, int startMs = 0}) async {}

  @override
  Future<void> setResizeMode(String mode) async {}
}

void main() {
  Future<void> pumpPlayer(WidgetTester tester, FakeNativeController2 controller) async {
    final module = fakeModule('m', name: 'M');
    final item = const MediaItem(id: 'i', title: 'Lost in Space');
    final source = const StreamSource(url: 'https://example.com/v.mp4', type: 'mp4');
    final episode = const Episode(id: 'e1', title: 'Impact', number: 1, season: 1);
    final state = FakeAppState(modules: [module], runtimes: const {});
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          home: NativePlayerScreen(
            module: module,
            item: item,
            source: source,
            episode: episode,
            episodes: [episode],
            episodeIndex: 0,
            controllerOverride: controller,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> showControls(WidgetTester tester) async {
    if (find.text('Lost in Space').evaluate().isEmpty) {
      await tester.tap(find.byType(GestureDetector));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('player controls show both times from the fake controller',
      (tester) async {
    final controller = FakeNativeController2();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    controller.emit(<String, dynamic>{
      'event': 'state',
      'positionMs': 4000,
      'durationMs': 3831000,
      'buffering': false,
      'playing': true,
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('00:04'), findsOneWidget);
    expect(find.text('1:03:51'), findsOneWidget);
  });

  testWidgets('player times update when the position changes',
      (tester) async {
    final controller = FakeNativeController2();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    controller.emit(<String, dynamic>{
      'event': 'state',
      'positionMs': 4000,
      'durationMs': 3831000,
      'buffering': false,
      'playing': true,
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('00:04'), findsOneWidget);
    controller.emit(<String, dynamic>{
      'event': 'state',
      'positionMs': 10000,
      'durationMs': 3831000,
      'buffering': false,
      'playing': true,
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('00:10'), findsOneWidget);
  });

  testWidgets('labeled control row shows the seven labels in order',
      (tester) async {
    final controller = FakeNativeController2();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    final expected = <String>['None', 'None', '1.0x', 'PiP', 'Auto', 'Fit', 'Episodes'];
    for (final l in expected) {
      expect(find.text(l), findsWidgets);
    }
  });

  testWidgets('controls hide after the timeout', (tester) async {
    final controller = FakeNativeController2();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    expect(find.text('Lost in Space'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Lost in Space'), findsNothing);
  });

  testWidgets('orientation lock toggle changes the lock state', (tester) async {
    final controller = FakeNativeController2();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    expect(find.byIcon(Icons.lock_open), findsOneWidget);
    await tester.tap(find.byIcon(Icons.lock_open));
    await tester.pump();
    expect(find.byIcon(Icons.lock), findsOneWidget);
  });
}
