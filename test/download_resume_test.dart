import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/download_service.dart';

void main() {
  group('download resume position from Range response', () {
    test('206 keeps the partial bytes', () {
      expect(
        resumeBytePositionFromRangeResponse(
          statusCode: 206,
          contentRange: 'bytes 500-999/1000',
          existingBytes: 500,
        ),
        500,
      );
    });

    test('200 restarts from zero', () {
      expect(
        resumeBytePositionFromRangeResponse(
          statusCode: 200,
          contentRange: null,
          existingBytes: 500,
        ),
        0,
      );
    });

    test('416 with complete file returns total', () {
      expect(
        resumeBytePositionFromRangeResponse(
          statusCode: 416,
          contentRange: 'bytes */1000',
          existingBytes: 1000,
        ),
        1000,
      );
    });

    test('next byte after content range end', () {
      expect(nextByteAfterContentRange('bytes 500-999/1000'), 1000);
      expect(nextByteAfterContentRange(null), isNull);
    });
  });

  group('temp file to final file move', () {
    test('renames temp into final and removes temp', () async {
      final dir = await Directory.systemTemp.createTemp('vesper_test_');
      try {
        final temp = File('${dir.path}/a.part');
        final finalFile = File('${dir.path}/a.mp4');
        await temp.writeAsString('hello');
        final result = await moveTempFileToFinal(temp, finalFile);
        expect(result.path, finalFile.path);
        expect(await finalFile.readAsString(), 'hello');
        expect(await temp.exists(), isFalse);
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('works across directories via copy fallback', () async {
      final dir1 = await Directory.systemTemp.createTemp('vesper_a_');
      final dir2 = await Directory.systemTemp.createTemp('vesper_b_');
      try {
        final temp = File('${dir1.path}/a.part');
        final finalFile = File('${dir2.path}/a.mp4');
        await temp.writeAsString('world');
        // Force cross-filesystem by using rename that may fail; function handles.
        final result = await moveTempFileToFinal(temp, finalFile);
        expect(await finalFile.readAsString(), 'world');
        expect(result, finalFile);
      } finally {
        await dir1.delete(recursive: true);
        await dir2.delete(recursive: true);
      }
    });
  });
}
