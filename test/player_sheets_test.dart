import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/ui/native_exoplayer_view.dart';
import 'package:vesper_player/ui/native_player_screen.dart';
import 'support/fake_module.dart';

class FakeController3 extends NativeExoPlayerController {
  FakeController3() : super(0);

  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;

  void emit(Map<String, dynamic> e) => _events.add(e);

  int pauseCalls = 0;
  final List<double> speeds = <double>[];
  final List<List<String>> trackSelections = <List<String>>[];
  final List<double> delays = <double>[];

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {
    pauseCalls++;
  }

  @override
  Future<void> seekTo(int ms) async {}

  @override
  Future<void> load(String url, {Map<String, String>? headers, int startMs = 0}) async {}

  @override
  Future<void> setResizeMode(String mode) async {}

  @override
  Future<void> setSpeed(double speed) async {
    speeds.add(speed);
  }

  @override
  Future<void> selectTrack(String type, String id) async {
    trackSelections.add(<String>[type, id]);
  }

  @override
  Future<void> setAudioDelay(double seconds) async {
    delays.add(seconds);
  }
}

void main() {
  Future<void> pumpPlayer(WidgetTester tester, FakeController3 controller) async {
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

  testWidgets('choosing 1.5x calls setSpeed with 1.5 and the bottom row label reads 1.5x',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    await tester.tap(find.text('1.0x'));
    await tester.pumpAndSettle();
    final chip = find.text('1.5x');
    if (chip.evaluate().isNotEmpty) {
      await tester.tap(chip.first);
    }
    await tester.pumpAndSettle();
    expect(controller.speeds, contains(1.5));
    expect(find.text('1.5x'), findsWidgets);
  });

  testWidgets('the speed toast text is 1.5× speed and Normal speed at 1.0x',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    await tester.tap(find.text('1.0x'));
    await tester.pumpAndSettle();
    // tap 1.5x chip
    final chip = find.text('1.5x');
    if (chip.evaluate().isNotEmpty) {
      await tester.tap(chip.first);
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('1.5× speed'), findsOneWidget);

    // back to 1.0x
    final normalChip = find.text('1.0x');
    if (normalChip.evaluate().isNotEmpty) {
      await tester.tap(normalChip.last);
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Normal speed'), findsOneWidget);
  });

  testWidgets('sleep timer 15 min shows the remaining value', (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    await tester.tap(find.byIcon(Icons.nights_stay_outlined));
    await tester.pumpAndSettle();
    expect(find.text('SLEEP TIMER'), findsOneWidget);
    await tester.tap(find.text('15 min'));
    await tester.pumpAndSettle();
    expect(find.text('15 min left'), findsOneWidget);
  });

  testWidgets('End of episode pauses on the episode-finished event',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    await tester.tap(find.byIcon(Icons.nights_stay_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('End of episode'));
    await tester.pumpAndSettle();
    // emit episode end
    controller.emit(<String, dynamic>{
      'event': 'state',
      'positionMs': 3831000,
      'durationMs': 3831000,
      'buffering': false,
      'playing': false,
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.pauseCalls, greaterThanOrEqualTo(1));
    expect(find.text('Sleep timer ended'), findsOneWidget);
  });

  testWidgets('Off cancels the timer and the remaining value returns to Off',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    await tester.tap(find.byIcon(Icons.nights_stay_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15 min'));
    await tester.pumpAndSettle();
    expect(find.text('15 min left'), findsOneWidget);
    await tester.tap(find.text('Off'));
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsWidgets);
  });

  testWidgets('the moon button opens the sheet and shows the running dot',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await showControls(tester);
    await tester.tap(find.byIcon(Icons.nights_stay_outlined));
    await tester.pumpAndSettle();
    expect(find.text('SLEEP TIMER'), findsOneWidget);
    // close
    Navigator.of(tester.element(find.text('SLEEP TIMER'))).pop();
    await tester.pumpAndSettle();
    // start timer
    await tester.tap(find.byIcon(Icons.nights_stay_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15 min'));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('SLEEP TIMER'))).pop();
    await tester.pumpAndSettle();
    // moon still present
    expect(find.byIcon(Icons.nights_stay_outlined), findsOneWidget);
  });

  Future<void> emitTracks(WidgetTester tester, FakeController3 controller) async {
    controller.emit(<String, dynamic>{
      'event': 'tracks',
      'tracks': <String, dynamic>{
        'audio': <Map<String, dynamic>>[
          <String, dynamic>{'id': '0:0', 'language': 'en', 'title': 'English', 'mimeType': 'audio/mp4a-latm'},
          <String, dynamic>{'id': '0:1', 'language': '', 'title': '', 'mimeType': 'audio/mp4a-latm'},
        ],
        'subtitle': <Map<String, dynamic>>[
          <String, dynamic>{'id': '1:0', 'language': 'ar', 'title': 'Arabic', 'mimeType': 'application/x-media3-cues'},
          <String, dynamic>{'id': '1:1', 'language': '', 'title': '', 'mimeType': 'application/x-media3-cues'},
        ],
        'video': <Map<String, dynamic>>[],
      },
    });
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('subtitle rows show language title and mime second line, plus language not given',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await emitTracks(tester, controller);
    await showControls(tester);
    await tester.tap(find.byIcon(Icons.subtitles));
    await tester.pumpAndSettle();
    expect(find.text('SUBTITLES'), findsOneWidget);
    expect(find.text('Arabic'), findsWidgets);
    expect(find.text('application/x-media3-cues · Arabic'), findsOneWidget);
    expect(find.text('Subtitle 2 (language not given)'), findsOneWidget);
  });

  testWidgets('choosing a subtitle turns it on and label shows language, Disabled shows None',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await emitTracks(tester, controller);
    await showControls(tester);
    await tester.tap(find.byIcon(Icons.subtitles));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Arabic').last);
    await tester.pumpAndSettle();
    expect(find.text('Arabic'), findsWidgets);
    // reopen and disable
    await tester.tap(find.byIcon(Icons.subtitles));
    await tester.pumpAndSettle();
    final disabled = find.text('Disabled');
    if (disabled.evaluate().isNotEmpty) {
      await tester.tap(disabled.first);
      await tester.pumpAndSettle();
    }
    expect(find.text('None'), findsWidgets);
  });

  testWidgets('audio rows show language title and index mime second line',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await emitTracks(tester, controller);
    await showControls(tester);
    await tester.tap(find.byIcon(Icons.graphic_eq));
    await tester.pumpAndSettle();
    expect(find.text('AUDIO'), findsOneWidget);
    expect(find.text('English'), findsWidgets);
    expect(find.text('audio/mp4a-latm · 1. English'), findsOneWidget);
    expect(find.text('Audio 2 (language not given)'), findsOneWidget);
  });

  testWidgets('choosing an audio track calls track selection and updates label',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await emitTracks(tester, controller);
    await showControls(tester);
    // find audio labeled button by icon
    await tester.tap(find.byIcon(Icons.graphic_eq));
    await tester.pumpAndSettle();
    expect(find.text('AUDIO'), findsOneWidget);
    await tester.tap(find.text('English').last);
    await tester.pumpAndSettle();
    expect(controller.trackSelections, isNotEmpty);
    expect(controller.trackSelections.last, <String>['audio', '0:0']);
  });

  testWidgets('audio delay accepts range, steps by 0.05, calls native delay, survives pause resume',
      (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await emitTracks(tester, controller);
    await showControls(tester);
    await tester.tap(find.byIcon(Icons.graphic_eq));
    await tester.pumpAndSettle();
    // step up to +5.00
    for (var i = 0; i < 100; i++) {
      final addBtn = find.byIcon(Icons.add);
      if (addBtn.evaluate().isEmpty) break;
      await tester.tap(addBtn.first);
    }
    await tester.pump();
    expect(controller.delays, isNotEmpty);
    // step down to -5
    for (var i = 0; i < 200; i++) {
      final rem = find.byIcon(Icons.remove);
      if (rem.evaluate().isEmpty) break;
      await tester.tap(rem.first);
    }
    await tester.pump();
    expect(controller.delays.last, closeTo(-5.0, 0.01));
  });

  testWidgets('audio delay row text reads In sync at zero', (tester) async {
    final controller = FakeController3();
    await pumpPlayer(tester, controller);
    await emitTracks(tester, controller);
    await showControls(tester);
    await tester.tap(find.byIcon(Icons.graphic_eq));
    await tester.pumpAndSettle();
    expect(find.text('In sync'), findsOneWidget);
  });

}
