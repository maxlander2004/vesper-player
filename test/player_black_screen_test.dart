import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/ui/native_exoplayer_view.dart';
import 'package:vesper_player/ui/native_player_screen.dart';
import 'package:vesper_player/ui/player_screen.dart' show shortPlaybackError;
import 'support/fake_module.dart';

class FakeNativeController extends NativeExoPlayerController {
  FakeNativeController() : super(0);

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
  Future<void> selectTrack(String type, String id) async {}

  @override
  Future<void> addSubtitle(String url) async {}
}

void main() {
  testWidgets('player screen shows an error message on a failed stream',
      (tester) async {
    final module = fakeModule('m', name: 'M');
    final item = MediaItem(id: 'i', title: 'Title');
    final source = StreamSource(url: 'https://example.com/v.mp4', type: 'mp4');
    final state = FakeAppState(modules: [module], runtimes: const {});
    final controller = FakeNativeController();

    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          home: NativePlayerScreen(
            module: module,
            item: item,
            source: source,
            controllerOverride: controller,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.emit(<String, dynamic>{
      'event': 'error',
      'message': 'boom',
    });
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('Could not play this stream'), findsOneWidget);
  });
}
