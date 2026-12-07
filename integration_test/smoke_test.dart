import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'package:vesper_player/app.dart';
import 'package:vesper_player/core/app_state.dart';
import 'package:vesper_player/core/db/app_database.dart';
import 'package:vesper_player/core/downloads/download_service.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/plugin/plugin_manager.dart';
import 'package:vesper_player/core/update/update_controller.dart';
import 'package:vesper_player/ui/search_screen.dart';

import 'fixture_module.dart';

/// On-device smoke test for a release.
///
/// It runs against a real Android device or emulator and answers the three
/// questions a code review cannot: does Home render what a module returns,
/// does search return a result, and does an interrupted download resume
/// instead of starting over. Everything it needs is local: a fixture module
/// served from disk and a media file served from a loopback HTTP server.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await resetAppState();
    await installFixtureModule();
  });

  testWidgets('Home renders the module feed and search returns its result',
      (tester) async {
    final state = AppState(catalogueClient: FixtureCatalogueClient());
    await state.init(version: '0.0.0-smoke');
    final plugins = PluginManager(state: state);
    await plugins.init();
    // Point the update check at a closed port: a real check would open the
    // "update available" sheet on top of the screens under test.
    final updates = UpdateController(checkUrl: 'http://127.0.0.1:9/never.json');

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: state),
          ChangeNotifierProvider<PluginManager>.value(value: plugins),
          ChangeNotifierProvider<UpdateController>.value(value: updates),
        ],
        child: const VesperApp(),
      ),
    );

    await _pumpUntil(
      tester,
      'Home to show "$fixtureHomeItem"',
      () => find.text(fixtureHomeItem).evaluate().isNotEmpty,
    );
    expect(
      find.text(fixtureSectionTitle),
      findsWidgets,
      reason: 'the fixture section title should be on Home',
    );

    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.search),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    final searchField = find.descendant(
      of: find.byType(SearchScreen),
      matching: find.byType(TextField),
    );
    await tester.enterText(searchField, 'fixture');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.testTextInput.receiveAction(TextInputAction.search);

    await _pumpUntil(
      tester,
      'search to show "$fixtureSearchItem"',
      () => find.text(fixtureSearchItem).evaluate().isNotEmpty,
    );
  });

  testWidgets('an interrupted download resumes from its partial file',
      (tester) async {
    final payload = _fixturePayload(1024 * 1024);
    final server = _LocalMediaServer(payload);
    await server.start();
    addTearDown(server.stop);

    final state = AppState(catalogueClient: FixtureCatalogueClient());
    await state.init(version: '0.0.0-smoke');

    await state.queueDownload(
      moduleId: fixtureModuleId,
      itemId: 'fixture-download',
      title: 'Fixture Download',
      source: StreamSource(url: server.url, type: 'mp4'),
      payload: '{}',
    );

    final running = await _waitForDownload(
      (entry) => entry.status == 'running' && entry.bytesDone >= 131072,
      'the download to move 128 KB',
    );
    await state.pauseDownload(running);

    final paused = await _waitForDownload(
      (entry) =>
          entry.id == running.id &&
          (entry.status == 'paused' || entry.status == 'failed'),
      'the download to stop',
    );

    final root = await state.downloads.downloadRoot();
    final partFile = File(p.join(
      root.path,
      DownloadService.safeFolderName('Fixture Download'),
      '${DownloadService.stableJobHash(running.key)}.part',
    ));
    // Let the cancelled attempt finish flushing its sink before measuring, and
    // make sure the length has settled; a half-flushed file is not a partial
    // download, it is a moving target.
    var partialBytes = await partFile.exists() ? await partFile.length() : 0;
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final next = await partFile.exists() ? await partFile.length() : 0;
      if (next == partialBytes) break;
      partialBytes = next;
    }
    debugPrint('SMOKE paused: ${_describe(paused)} part=$partialBytes');
    expect(
      partialBytes,
      greaterThan(0),
      reason: 'pausing must leave the partial file on disk for a resume',
    );

    await state.resumeDownload(paused);

    final done = await _waitForDownload(
      (entry) =>
          entry.id == running.id &&
          (entry.status == 'done' || entry.status == 'failed'),
      'the download to finish',
      timeout: const Duration(minutes: 4),
    );
    debugPrint('SMOKE done: ${_describe(done)}');
    expect(
      done.status,
      'done',
      reason: 'resume failed: ${done.error}\n${done.debugLog ?? ''}',
    );

    final finished = File(done.localPath ?? '');
    expect(await finished.exists(), isTrue, reason: 'no file at ${finished.path}');
    final bytes = await finished.readAsBytes();
    final detail = 'path=${finished.path} size=${bytes.length} '
        'expected=${payload.length} partAtPause=$partialBytes '
        'ranges=${server.rangeOffsets} row=${_describe(done)}';
    debugPrint('SMOKE file: $detail');
    expect(
      bytes.length,
      payload.length,
      reason: 'the resumed file must contain the whole source · $detail',
    );
    expect(
      sha256.convert(bytes).toString(),
      sha256.convert(payload).toString(),
      reason: 'the resumed file must be byte-identical to the source · $detail',
    );
    expect(
      server.rangeOffsets.any((offset) => offset > 0),
      isTrue,
      reason: 'the resumed request must ask for a byte range, not the whole '
          'file · $detail',
    );
  });
}

String _describe(DownloadEntry entry) =>
    'id=${entry.id} status=${entry.status} '
    '${entry.bytesDone}/${entry.bytesTotal} err=${entry.error ?? ''} '
    'log=${entry.debugLog ?? ''}';

Future<void> _pumpUntil(
  WidgetTester tester,
  String what,
  bool Function() done, {
  Duration timeout = const Duration(seconds: 120),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (done()) return;
    await tester.pump(const Duration(milliseconds: 100));
  }
  if (done()) return;
  fail('Timed out after ${timeout.inSeconds}s waiting for $what');
}

Future<DownloadEntry> _waitForDownload(
  bool Function(DownloadEntry entry) ready,
  String what, {
  Duration timeout = const Duration(minutes: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  final seen = <String>[];
  while (DateTime.now().isBefore(deadline)) {
    final rows = await AppDatabase.instance.downloads();
    for (final entry in rows) {
      seen.add('${entry.status} ${entry.bytesDone}/${entry.bytesTotal}'
          '${entry.error == null || entry.error!.isEmpty ? '' : ' · ${entry.error}'}');
      if (ready(entry)) return entry;
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  fail(
    'Timed out after ${timeout.inSeconds}s waiting for $what. '
    'Last states: ${seen.take(12).join(' | ')}',
  );
}

Uint8List _fixturePayload(int bytes) {
  final data = Uint8List(bytes);
  for (var i = 0; i < bytes; i++) {
    data[i] = i % 251;
  }
  // A recognisable MP4 header so nothing downstream can treat it as HTML.
  data.setAll(0, <int>[0x00, 0x00, 0x00, 0x18, ...'ftypmp42'.codeUnits]);
  return data;
}

/// Serves one file to the app over loopback, honouring Range requests like a
/// normal CDN, and drips the body so the test can interrupt it mid-transfer.
class _LocalMediaServer {
  _LocalMediaServer(this.bytes);

  final Uint8List bytes;
  final List<int> rangeOffsets = <int>[];

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _subscription;

  static const String _etag = '"fixture-v1"';

  String get url => 'http://127.0.0.1:${_server!.port}/fixture.mp4';

  Future<void> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _subscription = server.listen(_handle);
  }

  Future<void> stop() async {
    await _subscription?.cancel();
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      response.headers
        ..set(HttpHeaders.etagHeader, _etag)
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.contentTypeHeader, 'video/mp4');

      if (request.method == 'HEAD') {
        response.contentLength = bytes.length;
        await response.close();
        return;
      }

      var start = 0;
      var end = bytes.length - 1;
      var ranged = false;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      final match =
          range == null ? null : RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
      if (match != null) {
        ranged = true;
        start = int.parse(match.group(1)!);
        final explicitEnd = match.group(2) ?? '';
        if (explicitEnd.isNotEmpty) end = int.parse(explicitEnd);
        rangeOffsets.add(start);
        if (start >= bytes.length) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers
              .set(HttpHeaders.contentRangeHeader, 'bytes */${bytes.length}');
          await response.close();
          return;
        }
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${end.clamp(start, bytes.length - 1)}/${bytes.length}',
        );
      }
      response.contentLength = end - start + 1;

      // Small range probes (size detection asks for one byte) answer at once;
      // a full or open-ended read drips so it can be paused part way.
      final drip = !ranged || end - start > 16384;
      const chunk = 32 * 1024;
      for (var offset = start; offset <= end; offset += chunk) {
        final stop = offset + chunk - 1 > end ? end : offset + chunk - 1;
        response.add(bytes.sublist(offset, stop + 1));
        await response.flush();
        if (drip) await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await response.close();
    } catch (_) {
      // The client paused or cancelled: closing is the correct answer.
      try {
        await response.close();
      } catch (_) {}
    }
  }
}
