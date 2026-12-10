import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/hls_variant_choice.dart';
import 'package:vesper_player/core/downloads/size_probe.dart';

void main() {
  final master = File('test/fixtures/hls/synthetic_master.m3u8').readAsStringSync();

  test('chooseVariant returns real heights, not HD-2', () {
    final choice = chooseVariant(master, '720p');
    expect(choice, isNotNull);
    expect(choice!.height, 720);
    expect(choice.bandwidth, 3000000);
    expect(choice.uri, '720.m3u8');
    expect(choice.reason, '');
  });

  test('chooseVariant handles every tapped quality', () {
    final expected = <String, String>{
      '1080p': '1080.m3u8',
      '720p': '720.m3u8',
      '360p': '360.m3u8',
    };
    for (final entry in expected.entries) {
      final choice = chooseVariant(master, entry.key)!;
      expect(choice.uri, entry.value, reason: entry.key);
    }
  });

  test('missing quality reports a reason and chooses the next lower height', () {
    final choice = chooseVariant(master, '480p')!;
    expect(choice.height, 360);
    expect(choice.uri, '360.m3u8');
    expect(choice.reason, '480p not offered by this source; using 360p');
  });

  test('HD-2 is never parsed as 2p', () {
    expect(parseRequestedHeight('HD-2'), 0);
    final choice = chooseVariant(master, 'HD-2')!;
    expect(choice.height, isNot(2));
  });

  test('four quality master picks the requested height', () {
    final master =
        File('test/fixtures/hls/four_quality_master.m3u8').readAsStringSync();
    final expected = <String, int>{
      '360p': 360,
      '480p': 480,
      '720p': 720,
      '1080p': 1080,
    };
    for (final entry in expected.entries) {
      final choice = chooseVariant(master, entry.key)!;
      expect(choice.height, entry.value, reason: entry.key);
    }
    expect(parseRequestedHeight('HD-2'), 0);
  });

  test('auto picks the highest bandwidth', () {
    final choice = chooseVariant(master, 'auto')!;
    expect(choice.uri, '1080.m3u8');
  });

  test('smallest picks the lowest bandwidth', () {
    final choice = chooseVariant(master, 'smallest')!;
    expect(choice.uri, '360.m3u8');
  });

  test('data saver also picks the lowest bandwidth', () {
    final choice = chooseVariant(master, 'data saver')!;
    expect(choice.uri, '360.m3u8');
  });

  test('a master without heights never picks the biggest file', () {
    const plain = '''#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=600000
low.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=4000000
high.m3u8
''';
    final choice = chooseVariant(plain, '480p')!;
    expect(choice.uri, 'low.m3u8');
    expect(choice.reason, contains('smallest stream'));
    expect(chooseVariant(plain, 'auto')!.uri, 'high.m3u8');
  });

  test('per-variant sizes use their own BANDWIDTH', () {
    const variantText = '''#EXTM3U
#EXTINF:10.0,
seg1.ts
#EXTINF:10.0,
seg2.ts
''';
    final hd = estimateHlsSizeFromText(
      masterText: master,
      variantText: variantText,
      quality: '1080p',
    );
    final sd = estimateHlsSizeFromText(
      masterText: master,
      variantText: variantText,
      quality: '720p',
    );
    expect(hd, 20000000);
    expect(sd, 7500000);
    expect(hd, isNot(sd));
  });
}
