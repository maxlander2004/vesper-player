import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/live_playback.dart';

void main() {
  test('live items skip progress saving', () {
    expect(shouldSaveProgress(true), isFalse);
    expect(shouldSaveProgress(false), isTrue);
  });

  test('live items skip autoplay-next', () {
    expect(shouldAutoplayNext(true), isFalse);
    expect(shouldAutoplayNext(false), isTrue);
  });
}
