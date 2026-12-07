import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';
import 'package:vesper_player/core/downloads/source_diagnostics.dart';
import 'package:vesper_player/core/models.dart';

StreamSource source({
  String quality = '720p',
  String? serverName,
  String url = 'https://cdn.example.com/video.m3u8',
  String type = 'hls',
}) =>
    StreamSource(
      url: url,
      type: type,
      quality: quality,
      serverName: serverName,
    );

ProbeResult probe({
  required int total,
  required String status,
  String reason = '',
  int elapsedMs = 0,
  int? profileIndex,
  String host = 'cdn.example.com',
}) =>
    ProbeResult(
      total: total,
      isEstimate: false,
      source: 'Range',
      debugLog: '',
      status: status,
      reason: reason,
      elapsedMs: elapsedMs,
      profileIndex: profileIndex,
      host: host,
    );

void main() {
  test('report lists every plugin and source without leaking full URLs', () {
    final report = SourceDiagnosticsReport(
      generatedAt: DateTime.utc(2026, 12, 7, 9, 30),
      elapsedMs: 1234,
      plugins: [
        PluginSourceDiagnostics(
          pluginId: 'alpha',
          name: 'Alpha',
          version: '1.2.0',
          itemTitle: 'Movie One',
          sources: [
            SourceProbeReport(
              source: source(quality: '720p', serverName: 'Server A'),
              result: probe(
                total: 1500000,
                status: 'ok',
                elapsedMs: 412,
              ),
            ),
            SourceProbeReport(
              source: source(quality: '1080p'),
              result: probe(
                total: 0,
                status: 'blocked',
                reason: 'Blocked (403)',
                elapsedMs: 88,
                profileIndex: 1,
              ),
            ),
          ],
        ),
        const PluginSourceDiagnostics(
          pluginId: 'beta',
          name: 'Beta',
          version: '2.0.0',
          error: 'No home items returned',
          elapsedMs: 2000,
        ),
      ],
    );

    final text = report.toText();
    expect(text, contains('Vesper source diagnostics'));
    expect(text, contains('plugins: 2 (1 failed) · sources: 2 (1 OK, 1 not OK)'));
    expect(text, contains('== Alpha (alpha) v1.2.0'));
    expect(text, contains('item: Movie One'));
    expect(text, contains('sources: 2 (1 OK, 1 not OK)'));
    expect(text, contains('[OK]   720p · Server A · cdn.example.com'));
    expect(text, contains('1.4 MB'));
    expect(text, contains('HLS'));
    expect(text, contains('412 ms'));
    expect(text, contains('[FAIL] 1080p · cdn.example.com · HLS'));
    expect(text, contains('blocked · Blocked (403) · profile 1 · 88 ms'));
    expect(text, contains('== Beta (beta) v2.0.0'));
    expect(text, contains('error: No home items returned (2000 ms)'));
    expect(text, isNot(contains('https://')));
    expect(text, isNot(contains('video.m3u8')));
  });

  test('estimated sizes are marked and unknown sizes are honest', () {
    const estimated = SourceProbeReport(
      source: StreamSource(url: 'https://cdn.example.com/a.m3u8', type: 'hls'),
      result: ProbeResult(
        total: 1500000,
        isEstimate: true,
        source: 'HLS estimate',
        debugLog: '',
        status: 'ok',
        reason: '',
        host: 'cdn.example.com',
      ),
    );
    expect(estimated.summary, contains('~1.4 MB'));
    final unknown = SourceProbeReport(
      source: source(quality: 'auto'),
      result: probe(total: 0, status: 'ok', reason: 'Size unknown'),
    );
    expect(
      RegExp('size unknown', caseSensitive: false).allMatches(unknown.summary).length,
      1,
    );
    final unknownNoReason = SourceProbeReport(
      source: source(quality: 'auto'),
      result: probe(total: 0, status: 'ok'),
    );
    expect(
      RegExp('size unknown', caseSensitive: false)
          .allMatches(unknownNoReason.summary)
          .length,
      1,
    );
  });
}

