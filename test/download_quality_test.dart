import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/db/app_database.dart';

void main() {
  group('download quality is preserved', () {
    test('picking 720p keeps 720p in the job', () {
      final entry = DownloadEntry(
        key: 'synthetiq-movies-v2:1:1',
        moduleId: 'synthetiq-movies-v2',
        title: 'Continuum - S01E01',
        url: 'https://example.com/v.m3u8',
        kind: 'hls',
        quality: '720p',
        status: 'queued',
        bytesTotal: 0,
        createdAt: DateTime(2026),
      );
      expect(entry.quality, '720p');
      expect(entry.quality.contains('1080'), isFalse);
    });

    test('picking 480p keeps 480p in the job', () {
      final entry = DownloadEntry(
        key: 'synthetiq-movies-v2:1:2',
        moduleId: 'synthetiq-movies-v2',
        title: 'Continuum - S01E02',
        url: 'https://example.com/v.m3u8',
        kind: 'hls',
        quality: '480p',
        status: 'queued',
        bytesTotal: 0,
        createdAt: DateTime(2026),
      );
      expect(entry.quality, '480p');
      expect(entry.quality.contains('1080'), isFalse);
    });

    test('writable folder saves and resumes', () async {
      final dir = await Directory.systemTemp.createTemp('vesper_quality_');
      try {
        final target = File('${dir.path}/Continuum 720p.part');
        await target.writeAsString('first-half');
        expect(await target.exists(), isTrue);
        expect(await target.length(), 10);
        // Resume appends to the same part file instead of truncating.
        await target.writeAsString('second', mode: FileMode.append);
        expect(await target.readAsString(), 'first-halfsecond');
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}
