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

  test('live channels cannot seek', () {
    expect(canSeek(true), isFalse);
    expect(canSeek(false), isTrue);
    expect(showSeekBar(true), isFalse);
  });

  test('seek errors are detected', () {
    expect(isSeekError('mpv: cannot seek in this stream'), isTrue);
    expect(isSeekError('Seeking is not possible'), isTrue);
    expect(isSeekError('Connection refused'), isFalse);
    expect(isLiveSeekError('not seekable'), isTrue);
    expect(liveCannotSeekMessage, 'Live channel, cannot seek');
  });
}
