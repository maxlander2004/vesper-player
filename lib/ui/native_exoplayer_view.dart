import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

class NativeExoPlayerController {
  NativeExoPlayerController(this.viewId);

  final int viewId;
  MethodChannel get _channel => MethodChannel('vesper/exoplayer/$viewId');
  EventChannel get _events => EventChannel('vesper/exoplayer_events/$viewId');

  Stream<Map<String, dynamic>> get events =>
      _events.receiveBroadcastStream().map((e) => Map<String, dynamic>.from(e as Map));

  Future<void> play() => _channel.invokeMethod('play');
  Future<void> pause() => _channel.invokeMethod('pause');
  Future<void> seekTo(int ms) => _channel.invokeMethod('seekTo', {'ms': ms});
  Future<void> load(String url, {Map<String, String>? headers, int startMs = 0}) =>
      _channel.invokeMethod('load', {'url': url, 'headers': headers ?? {}, 'startMs': startMs});
  Future<Map<String, dynamic>> tracks() async {
    final r = await _channel.invokeMethod('getTracks');
    return Map<String, dynamic>.from(r as Map);
  }

  Future<void> selectTrack(String type, String id) =>
      _channel.invokeMethod('selectTrack', {'type': type, 'id': id});

  Future<void> addSubtitle(String url) =>
      _channel.invokeMethod('addSubtitle', {'url': url});

  Future<void> setResizeMode(String mode) =>
      _channel.invokeMethod('setResizeMode', {'mode': mode});

  Future<void> setSpeed(double speed) =>
      _channel.invokeMethod('setSpeed', {'speed': speed});

  Future<void> setAudioDelay(double seconds) =>
      _channel.invokeMethod('setAudioDelay', {'seconds': seconds});
}

class NativeExoPlayer extends StatefulWidget {
  const NativeExoPlayer({
    super.key,
    required this.url,
    this.headers = const <String, String>{},
    this.startMs = 0,
    required this.onCreated,
  });

  final String url;
  final Map<String, String> headers;
  final int startMs;
  final void Function(NativeExoPlayerController controller) onCreated;

  @override
  State<NativeExoPlayer> createState() => _NativeExoPlayerState();
}

class _NativeExoPlayerState extends State<NativeExoPlayer> {
  @override
  Widget build(BuildContext context) {
    return AndroidView(
      viewType: 'vesper/exoplayer',
      creationParams: <String, dynamic>{
        'url': widget.url,
        'headers': widget.headers,
        'startMs': widget.startMs,
      },
      creationParamsCodec: const StandardMessageCodec(),
      gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
      onPlatformViewCreated: (int id) {
        widget.onCreated(NativeExoPlayerController(id));
      },
    );
  }
}
