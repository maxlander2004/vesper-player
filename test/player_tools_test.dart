import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/player_tools.dart';

void main() {
  group('subtitle delay clamp', () {
    test('clamps to range', () {
      expect(clampSubtitleDelay(100), 10);
      expect(clampSubtitleDelay(-100), -10);
      expect(clampSubtitleDelay(0.5), 0.5);
    });
  });

  group('subtitle style mapping', () {
    test('maps to mpv properties', () {
      const style = SubtitleStyle(
        sizeIndex: 2,
        colorIndex: 1,
        background: false,
        positionIndex: 2,
      );
      final props = style.toMpvProperties();
      expect(props['sub-scale'], '1.3');
      expect(props['sub-color'], '#FFFF00');
      expect(props['sub-back-color'], '#00000000');
      expect(props['sub-pos'], '0');
    });

    test('round trips encode/decode', () {
      const style = SubtitleStyle(sizeIndex: 3, colorIndex: 2, background: true, positionIndex: 1);
      final decoded = SubtitleStyle.decode(style.encode());
      expect(decoded.sizeIndex, 3);
      expect(decoded.colorIndex, 2);
      expect(decoded.background, true);
      expect(decoded.positionIndex, 1);
    });
  });

  group('sleep timer maths', () {
    test('remaining never negative', () {
      final now = DateTime(2026, 1, 1, 12, 0, 0);
      final wake = now.subtract(const Duration(minutes: 1));
      expect(SleepTimer.remaining(now, wake), Duration.zero);
    });

    test('formats remaining', () {
      expect(SleepTimer.formatRemaining(const Duration(minutes: 1, seconds: 5)), '01:05');
    });
  });

  group('equalizer', () {
    test('flat preset gives no filter', () {
      const settings = EqualizerSettings(enabled: true, preset: 'Flat');
      expect(settings.toAudioFilter(), isEmpty);
    });

    test('disabled gives no filter', () {
      const settings = EqualizerSettings(enabled: false, preset: 'Bass');
      expect(settings.toAudioFilter(), isEmpty);
    });

    test('enabled preset gives valid mpv syntax', () {
      const settings = EqualizerSettings(enabled: true, preset: 'Bass');
      expect(
        settings.toAudioFilter(),
        matches(RegExp(r'^lavfi=\[equalizer=f=\d+:t=o:w=1:g=-?\d+(?:\.\d+)?(?:,equalizer=f=\d+:t=o:w=1:g=-?\d+(?:\.\d+)?){9}\]$')),
      );
    });

    test('every preset produces valid syntax or empty', () {
      for (final preset in EqualizerSettings.presets) {
        final settings = EqualizerSettings(enabled: true, preset: preset);
        final filter = settings.toAudioFilter();
        if (preset == 'Flat') {
          expect(filter, isEmpty);
        } else {
          expect(filter, startsWith('lavfi=['));
          expect(filter, contains('equalizer='));
        }
      }
    });

    test('default and off states produce empty af', () {
      expect(const EqualizerSettings().toAudioFilter(), isEmpty);
      expect(
        const EqualizerSettings(enabled: false, preset: 'Bass').toAudioFilter(),
        isEmpty,
      );
      expect(
        const EqualizerSettings(enabled: true, preset: 'Flat').toAudioFilter(),
        isEmpty,
      );
    });

    test('flat filter has no equalizer when disabled', () {
      const settings = EqualizerSettings(enabled: false);
      expect(settings.toAudioFilter(), isNot(contains('equalizer')));
    });

    test('enabled filter contains equalizer', () {
      const settings = EqualizerSettings(enabled: true, preset: 'Bass');
      expect(settings.toAudioFilter(), contains('equalizer'));
    });

    test('round trips encode/decode', () {
      const settings = EqualizerSettings(enabled: true, preset: 'Rock', bassBoost: 3);
      final decoded = EqualizerSettings.decode(settings.encode());
      expect(decoded.enabled, true);
      expect(decoded.preset, 'Rock');
      expect(decoded.bassBoost, 3);
    });
  });

  group('failed sources', () {
    test('skips failed sources', () {
      final keys = <String>['a', 'b', 'c'];
      final failed = <String>{'b'};
      expect(nextSourceIndex(0, keys, failed), 2);
    });

    test('returns null when all others failed', () {
      final keys = <String>['a', 'b'];
      final failed = <String>{'b'};
      expect(nextSourceIndex(0, keys, failed), isNull);
    });
  });

  group('mpv options', () {
    test('includes demuxer lavf option for fake extensions', () {
      final opts = buildMpvOptions();
      expect(opts['demuxer-lavf-o'],
          'allowed_segment_extensions=ALL,allowed_extensions=ALL,extension_picky=0');
      expect(opts['stream-lavf-o'],
          'reconnect=1,reconnect_streamed=1,reconnect_delay_max=4');
    });

    test('audio filter disabled clears af', () {
      final opts = buildMpvOptions(audioFilterDisabled: true);
      expect(opts['af'], '');
    });

    test('aliases agree', () {
      expect(mpvOptions(), buildMpvOptions());
      expect(defaultMpvOptions()['demuxer-lavf-o'],
          contains('allowed_segment_extensions=ALL'));
    });
  });

  group('A-B repeat', () {
    test('active only when B after A', () {
      const repeat = ABRepeat(
        pointA: Duration(seconds: 10),
        pointB: Duration(seconds: 20),
      );
      expect(repeat.isActive, true);
      const bad = ABRepeat(pointA: Duration(seconds: 20), pointB: Duration(seconds: 10));
      expect(bad.isActive, false);
    });
  });
}
