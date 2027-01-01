import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/ui/native_exoplayer_view.dart';
import 'package:vesper_player/ui/native_player_screen.dart';
import 'support/fake_module.dart';

class _Ctrl extends NativeExoPlayerController {
  _Ctrl() : super(0);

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

Future<void> pumpPlayer(WidgetTester tester, _Ctrl controller) async {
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

void main() {
  testWidgets('controls show on tap after they were hidden', (tester) async {
    final controller = _Ctrl();
    await pumpPlayer(tester, controller);
    // Hide by waiting for the auto-hide timer.
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Lost in Space'), findsNothing);
    await tester.tap(find.byType(GestureDetector));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Lost in Space'), findsOneWidget);
  });

  testWidgets('controls stay visible while buffering', (tester) async {
    final controller = _Ctrl();
    await pumpPlayer(tester, controller);
    controller.emit(<String, dynamic>{
      'event': 'state',
      'positionMs': 1000,
      'durationMs': 10000,
      'buffering': true,
      'playing': true,
    });
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Lost in Space'), findsOneWidget);
  });

  testWidgets('controls stay visible on error', (tester) async {
    final controller = _Ctrl();
    await pumpPlayer(tester, controller);
    controller.emit(<String, dynamic>{
      'event': 'error',
      'message': 'boom',
    });
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(seconds: 5));
    expect(find.textContaining('Could not play this stream'), findsOneWidget);
  });
}