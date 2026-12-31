import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/db/app_database.dart';
import 'native_exoplayer_view.dart';
import 'widgets.dart';

class NativePlayerScreen extends StatefulWidget {
  const NativePlayerScreen({
    super.key,
    required this.module,
    required this.item,
    required this.source,
    this.episode,
    this.episodes,
    this.episodeIndex,
    this.sources,
    this.sourceIndex,
    this.initialResumeMs,
    this.liveStreamUrls,
    this.liveStreamHeaders,
  });

  final Map<String, String>? liveStreamUrls;
  final Map<String, Map<String, String>>? liveStreamHeaders;

  final InstalledModule module;
  final MediaItem item;
  final StreamSource source;
  final Episode? episode;
  final List<Episode>? episodes;
  final int? episodeIndex;
  final List<StreamSource>? sources;
  final int? sourceIndex;
  final int? initialResumeMs;

  @override
  State<NativePlayerScreen> createState() => _NativePlayerScreenState();
}

class _NativePlayerScreenState extends State<NativePlayerScreen> {
  late final AppState _state;
  late MediaItem _currentItem;
  late StreamSource _source;
  List<StreamSource> _sources = const <StreamSource>[];
  int _sourceIndex = 0;
  NativeExoPlayerController? _controller;
  StreamSubscription<Map<String, dynamic>>? _sub;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _buffering = false;
  bool _playing = true;
  bool _ready = false;
  Timer? _saveTimer;

  String get _itemId => widget.episode == null
      ? widget.item.id
      : '${widget.item.id}:${widget.episode!.id}';

  @override
  void initState() {
    super.initState();
    _state = context.read<AppState>();
    _currentItem = widget.item;
    _source = widget.source;
    _sources = widget.sources ?? <StreamSource>[_source];
    if (_sources.isEmpty) _sources = <StreamSource>[_source];
    _sourceIndex = widget.sourceIndex ?? 0;
    if (_sourceIndex < 0 || _sourceIndex >= _sources.length) _sourceIndex = 0;
    _source = _sources[_sourceIndex];
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _saveProgress());
    unawaited(_boot());
  }

  Future<void> _boot() async {
    final resume = widget.initialResumeMs ?? await _state.resumeFor(widget.module.moduleId, _itemId);
    if (!mounted) return;
    setState(() => _ready = true);
    // The view will load with the initial url; seek after it is ready is handled by startMs.
    // Store resume for the view creation.
    _resumeMs = (resume != null && resume > 5000) ? resume : 0;
  }

  int _resumeMs = 0;

  @override
  void dispose() {
    _sub?.cancel();
    _saveTimer?.cancel();
    super.dispose();
  }

  Future<void> _saveProgress() async {
    if (_duration.inMilliseconds <= 0) return;
    await _state.saveProgress(
      widget.module.moduleId,
      _currentItem.id,
      _position.inMilliseconds,
      _duration.inMilliseconds,
      title: _currentItem.title,
    );
  }

  Future<void> _openSource(int index) async {
    if (index < 0 || index >= _sources.length) return;
    _sourceIndex = index;
    _source = _sources[index];
    final resume = _position.inMilliseconds > 5000 ? _position.inMilliseconds : 0;
    await _controller?.load(_source.url, headers: _headersFor(_source), startMs: resume);
    if (mounted) setState(() {});
  }

  Map<String, String> _headersFor(StreamSource s) {
    // Keep it simple: pass module headers if present.
    return const <String, String>{};
  }

  Future<void> _skip(int seconds) async {
    final ms = (_position.inMilliseconds + seconds * 1000).clamp(0, _duration.inMilliseconds);
    await _controller?.seekTo(ms);
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(body: Center(child: VesperLoading()));
    }
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          if (_source.url.isNotEmpty)
            NativeExoPlayer(
              url: _source.url,
              headers: _headersFor(_source),
              startMs: _resumeMs,
              onCreated: (c) {
                _controller = c;
                _sub = c.events.listen((e) {
                  if (!mounted) return;
                  if (e['event'] == 'state') {
                    setState(() {
                      _position = Duration(milliseconds: (e['positionMs'] as num?)?.toInt() ?? 0);
                      _duration = Duration(milliseconds: (e['durationMs'] as num?)?.toInt() ?? 0);
                      _buffering = e['buffering'] == true;
                      _playing = e['playing'] == true;
                    });
                  }
                });
              },
            ),
          if (_buffering) const Center(child: VesperLoading(size: 48)),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              color: Colors.black54,
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_duration.inMilliseconds > 0)
                    Slider(
                      value: _position.inMilliseconds.toDouble().clamp(0, _duration.inMilliseconds.toDouble()),
                      max: _duration.inMilliseconds.toDouble(),
                      onChanged: (v) => _controller?.seekTo(v.toInt()),
                    ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.replay_10, color: Colors.white),
                        onPressed: () => _skip(-10),
                      ),
                      IconButton(
                        icon: Icon(_playing ? Icons.pause : Icons.play_arrow, color: Colors.white, size: 36),
                        onPressed: () => _playing ? _controller?.pause() : _controller?.play(),
                      ),
                      IconButton(
                        icon: const Icon(Icons.forward_10, color: Colors.white),
                        onPressed: () => _skip(10),
                      ),
                      if (_sources.length > 1)
                        IconButton(
                          icon: const Icon(Icons.high_quality, color: Colors.white),
                          onPressed: _showQuality,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showQuality() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < _sources.length; i++)
              ListTile(
                title: Text(_sources[i].serverName ?? 'Source ${i + 1}'),
                selected: i == _sourceIndex,
                onTap: () {
                  Navigator.pop(ctx);
                  _openSource(i);
                },
              ),
          ],
        ),
      ),
    );
  }
}
