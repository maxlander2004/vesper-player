import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/downloads/stream_size.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/core/video_quality.dart';

void main() {
  test('quality label from resolution', () {
    const s = StreamSource(url: 'u', type: 'mp4', height: 1080);
    expect(qualityLabel(s, 0), '1080p');
    const s4k = StreamSource(url: 'u', type: 'mp4', height: 2160);
    expect(qualityLabel(s4k, 0), '4K');
    const unknown = StreamSource(url: 'u', type: 'mp4');
    expect(qualityLabel(unknown, 2), 'Quality 3 (unknown quality)');
  });

  test('size formatting', () {
    expect(formatBytes(40 * 1024 * 1024), '40 MB');
    expect(formatBytes((1.2 * 1024 * 1024 * 1024).round()), '1.2 GB');
  });

  test('size parsing', () {
    expect(parseContentLength('1234'), 1234);
    expect(parseContentLength(null), isNull);
    expect(parseContentLength(''), isNull);
  });

  test('size mismatch check', () {
    expect(isSizeMismatch(100, 90), isTrue);
    expect(isSizeMismatch(100, 100), isFalse);
    expect(isSizeMismatch(null, 90), isFalse);
  });

  test('fallback order', () {
    expect(
      nextQualityIndex(['a', 'b', 'c'], {'a'}, 0),
      1,
    );
    expect(nextQualityIndex(['a'], {'a'}, 0), isNull);
  });
}
