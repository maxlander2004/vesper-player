import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/hls_variant_choice.dart';

void main() {
  final master = File('test/fixtures/hls/master_with_audio.m3u8').readAsStringSync();

  test('chosen variant carries audio group', () {
    final choice = chooseVariant(master, '720p');
    expect(choice, isNotNull);
    expect(choice!.audioGroupId, 'audio');
  });

  test('default audio rendition chosen', () {
    final audio = chooseAudioRendition(master, 'audio');
    expect(audio, isNotNull);
    expect(audio!.uri, 'audio-en.m3u8');
    expect(audio.isDefault, isTrue);
  });

  test('preferred language chosen when no default match? default wins', () {
    final audio = chooseAudioRendition(master, 'audio', preferredLanguage: 'fr');
    // DEFAULT=YES wins per spec.
    expect(audio!.uri, 'audio-en.m3u8');
  });

  test('no audio group returns null', () {
    const plain = '''#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=1280x720
720.m3u8
''';
    final choice = chooseVariant(plain, '720p');
    expect(choice!.audioGroupId, isNull);
    expect(chooseAudioRendition(plain, choice.audioGroupId), isNull);
  });

  test('audio rendition with no URI returns null', () {
    final m = File('test/fixtures/hls/master_audio_no_uri.m3u8').readAsStringSync();
    expect(chooseAudioRendition(m, 'audio'), isNull);
  });
}
