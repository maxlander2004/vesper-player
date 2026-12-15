import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/ui/detail_screen.dart';

StreamSource _source(String quality, {String host = 'a', String audio = ''}) =>
    StreamSource(
      url: 'http://$host.test/$quality',
      type: 'mp4',
      quality: quality,
      audio: audio,
    );

void _size(StreamSource source, int bytes) {
  SourceInfoService.instance.debugSetResult(
    source.url,
    source.quality,
    ProbeResult(
      total: bytes,
      isEstimate: false,
      source: 'HEAD',
      debugLog: '',
    ),
  );
}

Future<void> _pumpSheet(WidgetTester tester, ThemeData theme) async {
  final sources = [
    _source('480p', audio: 'sub'),
    _source('720p', audio: 'sub'),
    _source('1080p', host: 'b', audio: 'dub'),
  ];
  _size(sources[0], 700 * 1024 * 1024);
  _size(sources[1], 1400 * 1024 * 1024);
  _size(sources[2], 2800 * 1024 * 1024);

  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Scaffold(
        // Align gives the sheet loose constraints, like a bottom sheet does,
        // so the golden shows only the sheet content and no empty space.
        body: Align(
          alignment: Alignment.topCenter,
          child: RepaintBoundary(
            key: const ValueKey('sheet-golden'),
            child: SourcePickerSheet(
            sources: sources,
            pluginId: 'test',
            defaultQuality: '720p',
              episodeLabel: 'Episode 1',
              autoPopSingleQuality: false,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _TolerantGoldenFileComparator extends LocalFileComparator {
  _TolerantGoldenFileComparator(super.testFile, {required this.tolerance})
      : assert(tolerance >= 0 && tolerance <= 1);

  final double tolerance;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final ComparisonResult result = await GoldenFileComparator.compareLists(
      imageBytes,
      await getGoldenBytes(golden),
    );
    final bool passed = result.passed || result.diffPercent <= tolerance;
    if (passed) {
      result.dispose();
      return true;
    }
    final String error = await generateFailureOutput(result, golden, basedir);
    result.dispose();
    throw FlutterError(error);
  }
}

void main() {
  if (!autoUpdateGoldenFiles) {
    goldenFileComparator = _TolerantGoldenFileComparator(
      Uri.parse('test/download_sheet_golden_test.dart'),
      // Widget tests draw text with the bundled test font, so the picture is
      // the same on every machine. A small tolerance still absorbs a rounding
      // difference in a single pixel row.
      tolerance: 0.005,
    );
  }

  setUp(() => SourceInfoService.instance.clearCache());

  testWidgets('download sheet golden (light)', (tester) async {
    tester.view.physicalSize = const Size(420, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpSheet(tester, ThemeData.light(useMaterial3: true));
    // No empty space below the last tile.
    expect(tester.getSize(find.byType(SourcePickerSheet)).height, lessThan(500));
    await expectLater(
      find.byKey(const ValueKey('sheet-golden')),
      matchesGoldenFile('goldens/download_sheet_light.png'),
    );
  });

  testWidgets('download sheet golden (dark)', (tester) async {
    tester.view.physicalSize = const Size(420, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpSheet(tester, ThemeData.dark(useMaterial3: true));
    await expectLater(
      find.byKey(const ValueKey('sheet-golden')),
      matchesGoldenFile('goldens/download_sheet_dark.png'),
    );
  });
}