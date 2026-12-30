import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/ui/detail_screen.dart';

StreamSource _source(
  String quality, {
  String host = 'a',
  String audio = '',
}) =>
    StreamSource(
      url: 'http://$host.test/$quality',
      type: 'mp4',
      quality: quality,
      audio: audio,
    );

void _size(StreamSource source, int bytes, {bool estimate = false}) {
  SourceInfoService.instance.debugSetResult(
    source.url,
    source.quality,
    ProbeResult(
      total: bytes,
      isEstimate: estimate,
      source: estimate ? 'HLS estimate' : 'HEAD',
      debugLog: '',
    ),
  );
}

Future<void> _pumpSheet(
  WidgetTester tester,
  List<StreamSource> sources, {
  String defaultQuality = 'auto',
  String? episodeLabel,
  bool directQualityPicker = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SourcePickerSheet(
          key: ValueKey(sources.map((s) => s.url).join(',')),
          sources: sources,
          pluginId: 'test',
          defaultQuality: defaultQuality,
          episodeLabel: episodeLabel,
          directQualityPicker: directQualityPicker,
          autoPopSingleQuality: false,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SourceInfoService.instance.clearCache());

  testWidgets('shows one tile per quality in ascending order', (tester) async {
    final sources = [_source('720p'), _source('480p'), _source('1080p')];
    for (final source in sources) {
      _size(source, 1024 * 1024 * 1024);
    }
    await _pumpSheet(tester, sources, episodeLabel: 'Episode 1');

    expect(find.text('Download Episode 1'), findsOneWidget);
    expect(find.text('480p'), findsOneWidget);
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('1080p'), findsOneWidget);

    final y480 = tester.getTopLeft(find.text('480p')).dy;
    final y720 = tester.getTopLeft(find.text('720p')).dy;
    final y1080 = tester.getTopLeft(find.text('1080p')).dy;
    expect(y480, lessThan(y720));
    expect(y720, lessThan(y1080));
  });

  testWidgets('the default shows one tag and no check icon', (tester) async {
    final sources = [_source('720p'), _source('480p'), _source('1080p')];
    for (final source in sources) {
      _size(source, 1024 * 1024 * 1024);
    }
    await _pumpSheet(tester, sources, defaultQuality: '720p');

    expect(find.text('Default'), findsOneWidget);
    expect(find.text('Smallest'), findsOneWidget);
    expect(find.text('Best quality'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsNothing);
  });

  testWidgets('sizes show ~ only for estimated sizes', (tester) async {
    final exact = _source('720p');
    final estimated = _source('1080p');
    _size(exact, 2 * 1024 * 1024 * 1024);
    _size(estimated, 3 * 1024 * 1024 * 1024, estimate: true);
    await _pumpSheet(tester, [exact, estimated]);

    expect(find.text('2.0 GB'), findsOneWidget);
    expect(find.text('~3.0 GB'), findsOneWidget);
    expect(find.textContaining('~'), findsOneWidget);
    expect(
      find.text('Sizes are estimates until the download starts.'),
      findsOneWidget,
    );
  });

  testWidgets('exact sizes say the sizes are final', (tester) async {
    final source = _source('720p');
    _size(source, 2 * 1024 * 1024 * 1024);
    await _pumpSheet(tester, [source]);

    expect(find.text('Sizes are final.'), findsOneWidget);
  });

  testWidgets('a failed probe shows Not verified and stays selectable', (tester) async {
    SourceInfoService.instance.debugSetResult(
      _source('720p').url,
      '720p',
      const ProbeResult(
        total: 0,
        isEstimate: false,
        source: 'none',
        debugLog: '',
        status: 'unreachable',
        reason: 'Probe failed',
      ),
    );
    await _pumpSheet(tester, [_source('720p')]);

    expect(find.text('720p'), findsOneWidget);
    expect(find.text('Not verified'), findsOneWidget);
    final tile = tester.widget<ListTile>(find.byType(ListTile).first);
    expect(tile.onTap, isNotNull);
  });

  testWidgets('a failed probe with a real file stays visible and selectable',
      (tester) async {
    final source = _source('720p');
    SourceInfoService.instance.debugSetResult(
      source.url,
      '720p',
      const ProbeResult(
        total: 0,
        isEstimate: false,
        source: 'none',
        debugLog: '',
        status: 'unreachable',
        reason: 'Probe failed',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  builder: (_) => SourcePickerSheet(
                    sources: [source],
                    pluginId: 'test',
                    defaultQuality: 'auto',
                    directQualityPicker: true,
                    autoPopSingleQuality: false,
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('Not verified'), findsOneWidget);

    final tile = tester.widget<ListTile>(find.byType(ListTile).first);
    expect(tile.onTap, isNotNull);
    await tester.tap(find.byType(ListTile).first);
    await tester.pumpAndSettle();
    // The choice was accepted and the sheet closed.
    expect(find.text('Not verified'), findsNothing);
    expect(find.text('Open'), findsOneWidget);
  });

  testWidgets('a real stream with an unreadable size stays tappable', (tester) async {
    SourceInfoService.instance.debugSetResult(
      _source('720p').url,
      '720p',
      const ProbeResult(
        total: 0,
        isEstimate: false,
        source: 'HEAD',
        debugLog: '',
        status: 'ok',
        reason: '',
      ),
    );
    await _pumpSheet(tester, [_source('720p')]);

    expect(find.text('720p'), findsOneWidget);
    expect(find.text('Quality unknown'), findsOneWidget);
    final tile = tester.widget<ListTile>(find.byType(ListTile).first);
    expect(tile.onTap, isNotNull);
  });

  testWidgets('the audio control appears only with both audio types',
      (tester) async {
    final sub = _source('720p', audio: 'sub');
    final dub = _source('720p', host: 'b', audio: 'dub');
    _size(sub, 1024 * 1024 * 1024);
    _size(dub, 512 * 1024 * 1024);
    await _pumpSheet(tester, [sub, dub]);

    expect(find.text('Original'), findsOneWidget);
    expect(find.text('Dub'), findsOneWidget);
    expect(find.text('Both'), findsOneWidget);

    await tester.tap(find.text('Both'));
    await tester.pumpAndSettle();
    expect(find.text('1.5 GB'), findsOneWidget);
  });

  testWidgets('the audio control is hidden without both audio types',
      (tester) async {
    final dub = _source('720p', audio: 'dub');
    _size(dub, 1024 * 1024 * 1024);
    await _pumpSheet(tester, [dub]);

    expect(find.text('Original'), findsNothing);
    expect(find.text('Both'), findsNothing);
  });

  testWidgets('the Other servers link appears only with more than one server',
      (tester) async {
    final a = _source('720p', host: 'a');
    final b = _source('720p', host: 'b');
    _size(a, 1024 * 1024 * 1024);
    _size(b, 1024 * 1024 * 1024);
    await _pumpSheet(tester, [a, b]);
    expect(find.text('Other servers'), findsOneWidget);

    SourceInfoService.instance.clearCache();
    final single = _source('720p', host: 'c');
    _size(single, 1024 * 1024 * 1024);
    await _pumpSheet(tester, [single]);
    expect(find.text('Other servers'), findsNothing);
  });

  testWidgets('with the picker off the old Choose a source sheet appears',
      (tester) async {
    final sources = [_source('320p'), _source('480p')];
    await _pumpSheet(tester, sources, directQualityPicker: false);

    expect(find.text('Choose a source'), findsOneWidget);
    expect(find.text('320p'), findsNothing);
  });
}
