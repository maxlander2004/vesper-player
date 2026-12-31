import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';
import 'package:vesper_player/core/format.dart';

void main() {
  test('parseContentRangeTotal', () {
    expect(parseContentRangeTotal('bytes 0-0/1500000000'), 1500000000);
    expect(parseContentRangeTotal('bytes 0-0/*'), isNull);
    expect(parseContentRangeTotal(null), isNull);
  });

  test('parseSizeLabel', () {
    expect(parseSizeLabel('720p - 1.4 GB'), (1.4 * 1024 * 1024 * 1024).round());
    expect(parseSizeLabel('no size here'), isNull);
  });

  test('estimateHlsSizeFromText', () {
    const master = '''#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
720p.m3u8
''';
    const variant = '''#EXTM3U
#EXTINF:10.0,
seg1.ts
#EXTINF:10.0,
seg2.ts
''';
    final total = estimateHlsSizeFromText(
      masterText: master,
      variantText: variant,
      quality: '720',
    );
    // 2000000/8 * 20 = 5,000,000
    expect(total, 5000000);
  });

  test('extractMediaUrlFromHtml finds the real stream in a player page', () {
    expect(
      extractMediaUrlFromHtml(
        '<script>jwplayer("v").setup({file:"https:\\/\\/cdn.example.com\\/hls\\/master.m3u8",});</script>',
      ),
      'https://cdn.example.com/hls/master.m3u8',
    );
    expect(
      extractMediaUrlFromHtml(
        '<video controls><source src="https://cdn.example.com/movie.mp4?token=1&amp;x=2"></video>',
      ),
      'https://cdn.example.com/movie.mp4?token=1&x=2',
    );
    expect(
      extractMediaUrlFromHtml(
        '<html><body><h1>403 Forbidden</h1></body></html>',
      ),
      isNull,
    );
  });

  test('isDrmManifest detects SAMPLE-AES', () {
    const text = '#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="key.bin"\nseg.ts\n';
    expect(isDrmManifest(text), isTrue);
  });

  test('isDrmManifest detects license url', () {
    expect(isDrmManifest('licenseUrl: https://x'), isTrue);
    expect(isDrmManifest('keyId: abc'), isTrue);
    expect(isDrmManifest('#EXTM3U\nseg.ts'), isFalse);
  });

  test('formatBytes', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(1500000000), '1.4 GB');
  });

  test('per-variant HLS sizes use their own BANDWIDTH', () {
    const master = """#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080
1080.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720
720.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
360.m3u8
""";
    const variant = """#EXTM3U
#EXTINF:10.0,
seg1.ts
#EXTINF:10.0,
seg2.ts
""";
    final hd = estimateHlsSizeFromText(
      masterText: master,
      variantText: variant,
      quality: '1080',
    );
    final sd = estimateHlsSizeFromText(
      masterText: master,
      variantText: variant,
      quality: '720',
    );
    expect(hd, 20000000);
    expect(sd, 7500000);
    expect(hd, isNot(sd));
  });

  test('probe size label is consistent everywhere', () {
    const exact = ProbeResult(
      total: 1024,
      isEstimate: false,
      source: 'HEAD',
      debugLog: '',
    );
    const estimate = ProbeResult(
      total: 1024,
      isEstimate: true,
      source: 'HLS estimate',
      debugLog: '',
    );
    expect(exact.sizeLabel, '1.0 KB');
    expect(estimate.sizeLabel, '~1.0 KB');
    expect(formatProbeSize(exact), exact.sizeLabel);
    expect(formatProbeSize(estimate), estimate.sizeLabel);
  });
}
