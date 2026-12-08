import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/ui/detail_screen.dart';

StreamSource _source(String quality) => StreamSource(
      url: 'http://127.0.0.1:1/$quality',
      type: 'mp4',
      quality: quality,
    );

void main() {
  setUp(() => SourceInfoService.instance.clearCache());

  testWidgets('a source with several qualities shows those qualities directly',
      (tester) async {
    final sources = [
      _source('320p'),
      _source('480p'),
      _source('720p'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourcePickerSheet(
            sources: sources,
            pluginId: 'test',
            defaultQuality: 'auto',
            autoPopSingleQuality: false,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('Download 320p'), findsOneWidget);
    expect(find.text('Download 480p'), findsOneWidget);
    expect(find.text('Download 720p'), findsOneWidget);
    expect(find.textContaining('Tap a quality to start.'), findsOneWidget);
  });

  testWidgets('a single-quality source shows one Download action',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourcePickerSheet(
            sources: [_source('720p')],
            pluginId: 'test',
            defaultQuality: 'auto',
            autoPopSingleQuality: false,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('Download 720p'), findsOneWidget);
    expect(find.textContaining('Tap to start.'), findsOneWidget);
  });

  testWidgets('with the picker off the old Choose a source sheet appears',
      (tester) async {
    final sources = [_source('320p'), _source('480p')];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourcePickerSheet(
            sources: sources,
            pluginId: 'test',
            defaultQuality: 'auto',
            directQualityPicker: false,
            autoPopSingleQuality: false,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('Choose a source'), findsOneWidget);
    expect(find.text('Download 320p'), findsNothing);
  });

  testWidgets('subtitle wording follows the quality count', (tester) async {
    final many = [_source('320p'), _source('480p')];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourcePickerSheet(
            sources: many,
            pluginId: 'test',
            defaultQuality: 'auto',
            autoPopSingleQuality: false,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 9));
    expect(find.textContaining('Tap a quality to start.'), findsOneWidget);
  });

  testWidgets('subtitle wording follows the quality count (single)', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourcePickerSheet(
            key: const ValueKey('single'),
            sources: [_source('720p')],
            pluginId: 'test',
            defaultQuality: 'auto',
            autoPopSingleQuality: false,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 9));
    expect(find.textContaining('Tap to start.'), findsOneWidget);
  });
}
