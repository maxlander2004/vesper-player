import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/playback/player_volume.dart';

void main() {
  group('app volume mapping', () {
    test('clamps to 0..200', () {
      expect(clampAppVolume(-10), 0);
      expect(clampAppVolume(250), 200);
      expect(clampAppVolume(135), 135);
    });
    test('gain equals percent', () {
      expect(appVolumeToPlayerGain(0), 0);
      expect(appVolumeToPlayerGain(100), 100);
      expect(appVolumeToPlayerGain(200), 200);
      expect(appVolumeToPlayerGain(300), 200);
    });
    test('boosted above 100', () {
      expect(isBoostedAppVolume(100), isFalse);
      expect(isBoostedAppVolume(101), isTrue);
      expect(isBoostedAppVolume(200), isTrue);
      expect(isBoostedAppVolume(50), isFalse);
    });
    test('saved value round trip', () {
      expect(parseAppVolume('135'), 135);
      expect(formatAppVolume(135), '135%');
      expect(parseAppVolume(null), 100);
      expect(parseAppVolume('garbage'), 100);
      expect(parseAppVolume('250'), 200);
      expect(parseAppVolume(''), 100);
    });
  });
}
