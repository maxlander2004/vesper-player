import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/backup/backup_format.dart';
import 'package:vesper_player/core/downloads/season_download.dart';
import 'package:vesper_player/core/downloads/wifi_rule.dart';
import 'package:vesper_player/core/server_preference.dart';

void main() {
  group('best server preference', () {
    test('save and pick', () {
      final prefs = savePreferredServer({}, 'm1', 't1', 'srvA|1080');
      expect(preferredServerFor(prefs, 'm1', 't1'), 'srvA|1080');
      expect(preferredSourceOrder(['x', 'srvA|1080'], 'srvA|1080'), [1, 0]);
    });
  });

  group('season download queue', () {
    test('builds the queue', () {
      final ids = seasonEpisodeIds([
        {'id': 'e1', 'season': 1},
        {'id': 'e2', 'season': 2},
        {'id': 'e3', 'season': 1},
      ], 1);
      expect(ids, ['e1', 'e3']);
    });

    test('progress text', () {
      expect(seasonDownloadProgressLine(3, 12), '3 of 12 done');
    });
  });

  group('wifi hold rule', () {
    test('holds on mobile data', () {
      expect(shouldHoldForWifi(true, false), isTrue);
      expect(shouldHoldForWifi(true, true), isFalse);
      expect(shouldHoldForWifi(false, false), isFalse);
    });
  });

  group('backup round trip', () {
    test('write read and version check', () async {
      final dir = await Directory.systemTemp.createTemp('backup');
      final file = File('${dir.path}/b.json');
      final encoded = encodeBackup({'settings': {'a': '1'}, 'library': []});
      await file.writeAsString(encoded);
      final decoded = decodeBackup(await file.readAsString());
      expect(decoded['version'], backupFormatVersion);
      expect(() => decodeBackup('{"version": 99}'), throwsA(isA<BackupFormatException>()));
      await dir.delete(recursive: true);
    });
  });
}
