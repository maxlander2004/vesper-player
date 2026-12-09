import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/db/app_database.dart';
import 'package:vesper_player/core/models.dart';

void main() {
  test('compareVersions detects module updates', () {
    expect(compareVersions('1.2.0', '1.1.9'), greaterThan(0));
    expect(compareVersions('1.0.0', '1.0.0'), 0);
    expect(compareVersions('0.9.0', '1.0.0'), lessThan(0));
  });

  test('DownloadEntry carries resumeToken through serialization', () {
    final entry = DownloadEntry(
      key: 'k',
      moduleId: 'm',
      title: 't',
      url: 'https://example.com/v.mp4',
      kind: 'file',
      createdAt: DateTime(2026),
      resumeToken: 'etag-123',
    );
    final row = entry.toRow();
    expect(row['resume_token'], 'etag-123');
    final restored = DownloadEntry.fromRow(row);
    expect(restored.resumeToken, 'etag-123');
  });

  test('StreamSource treats type hls as HLS even for tokenized URLs', () {
    const source = StreamSource(
      url: 'https://og.bakayaro.live/stream/abc123token',
      type: 'hls',
    );
    expect(source.isHls, isTrue);
  });

  test('StreamSource treats type mp4 as direct even for tokenized URLs', () {
    const source = StreamSource(
      url: 'https://og.bakayaro.live/stream/abc123token',
      type: 'mp4',
    );
    expect(source.isHls, isFalse);
  });
}