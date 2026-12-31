import 'dart:async';

import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/audio/cross_module_audio.dart';
import '../core/pip.dart';
import '../core/downloads/subtitle_helpers.dart';
import 'player_screen.dart';
import 'online_subtitle_search_sheet.dart';
import '../core/subtitles/online_subtitles.dart';
import '../core/playback/stream_proxy.dart';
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

class _NativePlayerScreenState extends State<NativePlayerScreen> with WidgetsBindingObserver {
  late final AppState _state;
  late MediaItem _currentItem;
  Episode? _currentEpisode;
  late StreamSource _source;
  List<StreamSource> _sources = const <StreamSource>[];
  int _sourceIndex = 0;
  NativeExoPlayerController? _controller;
  final StreamProxy _proxy = StreamProxy();
  String _playUrl = '';
  String _originalPlayUrl = '';
  String? _dualAudioPath;
  String? _dualAudioModule;
  bool _usingDualAudio = false;
  Map<String, String> _playHeaders = const <String, String>{};
  StreamSubscription<Map<String, dynamic>>? _sub;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _buffering = false;
  bool _playing = true;
  bool _ready = false;
  bool _prefetchedNext = false;
  Timer? _saveTimer;

  String get _itemId => widget.episode == null
      ? widget.item.id
      : '${widget.item.id}:${widget.episode!.id}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(WakelockPlus.enable());
    _state = context.read<AppState>();
    _currentItem = widget.item;
    _currentEpisode = widget.episode;
    _source = widget.source;
    _sources = widget.sources ?? <StreamSource>[_source];
    if (_sources.isEmpty) _sources = <StreamSource>[_source];
    _sourceIndex = widget.sourceIndex ?? 0;
    if (_sourceIndex < 0 || _sourceIndex >= _sources.length) _sourceIndex = 0;
    _source = _sources[_sourceIndex];
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _saveProgress());
    if (widget.source.isTorrent) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => PlayerScreen(
              module: widget.module,
              item: widget.item,
              source: widget.source,
              episode: widget.episode,
              episodes: widget.episodes,
              episodeIndex: widget.episodeIndex,
              sources: widget.sources,
              sourceIndex: widget.sourceIndex,
              initialResumeMs: widget.initialResumeMs,
              liveStreamUrls: widget.liveStreamUrls,
              liveStreamHeaders: widget.liveStreamHeaders,
            ),
          ),
        );
      });
      return;
    }
    unawaited(_boot());
  }

  Future<void> _boot() async {
    final resume = widget.initialResumeMs ?? await _state.resumeFor(widget.module.moduleId, _itemId);
    await _preparePlayback();
    if (!mounted) return;
    _resumeMs = (resume != null && resume > 5000) ? resume : 0;
    setState(() => _ready = true);
  }

  int _resumeMs = 0;
  List<Map<String, dynamic>> _audioTracks = const <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _subtitleTracks = const <Map<String, dynamic>>[];
  int _selectedAudio = 0;
  int _selectedSubtitle = -1;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _saveTimer?.cancel();
    unawaited(WakelockPlus.disable());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      unawaited(_saveProgress());
    }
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

  Future<void> _preparePlayback() async {
    if (widget.source.isTorrent) return;
    _originalPlayUrl = '';
    final headers = widget.source.headers;
    final rawUrl = widget.source.url;
    final path = Uri.tryParse(rawUrl)?.path.toLowerCase() ?? '';
    final isHls = widget.source.isHls || path.endsWith('.m3u8');
    if (headers.isEmpty && !isHls) {
      _playUrl = rawUrl;
      _playHeaders = headers;
      if (_originalPlayUrl.isEmpty) _originalPlayUrl = rawUrl;
      return;
    }
    final proxied = await _proxy.wrap(rawUrl, headers);
    _playUrl = proxied;
    _playHeaders = const <String, String>{};
    if (_originalPlayUrl.isEmpty) _originalPlayUrl = proxied;
  }

  Future<void> _openSource(int index) async {
    if (index < 0 || index >= _sources.length) return;
    _sourceIndex = index;
    _source = _sources[index];
    await _preparePlayback();
    final resume = _position.inMilliseconds > 5000 ? _position.inMilliseconds : 0;
    await _controller?.load(_playUrl.isNotEmpty ? _playUrl : _source.url, headers: _playHeaders, startMs: resume);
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


  String _audioLabel(Map<String, dynamic> t, int index) {
    final lang = (t['language'] ?? '').toString().trim();
    if (lang.isNotEmpty) return subtitleLanguageName(lang);
    return 'Audio ${index + 1} (language not given)';
  }

  String _subtitleLabel(Map<String, dynamic> t, int index) {
    final lang = (t['language'] ?? '').toString().trim();
    if (lang.isNotEmpty) return subtitleLanguageName(lang);
    final title = (t['title'] ?? '').toString().trim();
    if (title.isNotEmpty) return title;
    return 'Subtitle ${index + 1} (language not given)';
  }

  void _autoPickTracks() {
    final preferredAudio = _state.preferredAudioLang.trim().toLowerCase();
    if (preferredAudio.isNotEmpty && _audioTracks.isNotEmpty) {
      for (var i = 0; i < _audioTracks.length; i++) {
        final lang = (_audioTracks[i]['language'] ?? '').toString().trim().toLowerCase();
        if (lang == preferredAudio) {
          _controller?.selectTrack('audio', _audioTracks[i]['id'].toString());
          setState(() => _selectedAudio = i);
          break;
        }
      }
    }
    final preferredSub = _state.preferredSubtitleLang.trim().toLowerCase();
    if (preferredSub.isNotEmpty && _subtitleTracks.isNotEmpty) {
      for (var i = 0; i < _subtitleTracks.length; i++) {
        final lang = (_subtitleTracks[i]['language'] ?? '').toString().trim().toLowerCase();
        if (lang == preferredSub) {
          _controller?.selectTrack('subtitle', _subtitleTracks[i]['id'].toString());
          setState(() => _selectedSubtitle = i);
          break;
        }
      }
    }
  }

  void _showAudioTracks() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < _audioTracks.length; i++)
              ListTile(
                title: Text(_audioLabel(_audioTracks[i], i)),
                selected: i == _selectedAudio,
                onTap: () {
                  Navigator.pop(ctx);
                  _controller?.selectTrack('audio', _audioTracks[i]['id'].toString());
                  setState(() => _selectedAudio = i);
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showSubtitleTracks() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Off'),
              selected: _selectedSubtitle < 0,
              onTap: () {
                Navigator.pop(ctx);
                setState(() => _selectedSubtitle = -1);
              },
            ),
            for (var i = 0; i < _subtitleTracks.length; i++)
              ListTile(
                title: Text(_subtitleLabel(_subtitleTracks[i], i)),
                selected: i == _selectedSubtitle,
                onTap: () {
                  Navigator.pop(ctx);
                  _controller?.selectTrack('subtitle', _subtitleTracks[i]['id'].toString());
                  setState(() => _selectedSubtitle = i);
                },
              ),
          ],
        ),
      ),
    );
  }


  void _maybePrefetchNext() {
    if (_prefetchedNext) return;
    if (_duration.inMilliseconds <= 0) return;
    final remaining = _duration.inMilliseconds - _position.inMilliseconds;
    if (remaining > 180000) return;
    final eps = widget.episodes;
    final idx = widget.episodeIndex;
    if (eps == null || idx == null || idx + 1 >= eps.length) return;
    _prefetchedNext = true;
    final next = eps[idx + 1];
    final nextSource = _sources.isNotEmpty ? _sources.first : _source;
    unawaited(_preparePlaybackFor(nextSource));
  }

  Future<void> _preparePlaybackFor(StreamSource source) async {
    try {
      final headers = source.headers;
      final rawUrl = source.url;
      final path = Uri.tryParse(rawUrl)?.path.toLowerCase() ?? '';
      final isHls = source.isHls || path.endsWith('.m3u8');
      if (headers.isEmpty && !isHls) return;
      await _proxy.wrap(rawUrl, headers);
    } catch (_) {}
  }


  Future<void> _findEnglishAudio() async {
    final service = CrossModuleAudioService(_state);
    final result = await service.findAndMux(
      currentModule: widget.module,
      item: _currentItem,
      episode: _currentEpisode,
      currentSource: _source,
      targetLanguage: _state.preferredAudioLang.isEmpty ? 'en' : _state.preferredAudioLang,
      currentVideoPath: _playUrl.isNotEmpty ? _playUrl : _source.url,
    );
    if (!mounted) return;
    if (result == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No English audio found for this title.')),
      );
      return;
    }
    final pos = _position.inMilliseconds;
    _dualAudioPath = result.path;
    _dualAudioModule = result.moduleName;
    _usingDualAudio = true;
    await _controller?.load(result.path, startMs: pos);
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('English audio from ${result.moduleName}')),
      );
    }
  }

  Future<void> _restoreOriginalAudio() async {
    if (!_usingDualAudio) return;
    final pos = _position.inMilliseconds;
    _usingDualAudio = false;
    await _controller?.load(_originalPlayUrl.isNotEmpty ? _originalPlayUrl : _source.url, headers: _playHeaders, startMs: pos);
    if (mounted) setState(() {});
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
          if ((_playUrl.isNotEmpty ? _playUrl : _source.url).isNotEmpty)
            NativeExoPlayer(
              url: _playUrl.isNotEmpty ? _playUrl : _source.url,
              headers: _playHeaders,
              startMs: _resumeMs,
              onCreated: (c) {
                _controller = c;
                _sub = c.events.listen((e) {
                  if (!mounted) return;
                  if (e['event'] == 'tracks') {
                    try {
                      final raw = e['tracks'];
                      final decoded = raw is String ? jsonDecode(raw) : raw;
                      final m = Map<String, dynamic>.from(decoded as Map);
                      final audio = (m['audio'] as List?) ?? const [];
                      final subs = (m['subtitle'] as List?) ?? const [];
                      setState(() {
                        _audioTracks = audio.map((x) => Map<String, dynamic>.from(x as Map)).toList();
                        _subtitleTracks = subs.map((x) => Map<String, dynamic>.from(x as Map)).toList();
                      });
                      _autoPickTracks();
                    } catch (_) {}
                  }
                  if (e['event'] == 'state') {
                    setState(() {
                      _position = Duration(milliseconds: (e['positionMs'] as num?)?.toInt() ?? 0);
                      _duration = Duration(milliseconds: (e['durationMs'] as num?)?.toInt() ?? 0);
                      _buffering = e['buffering'] == true;
                      _playing = e['playing'] == true;
                    });
                    _maybePrefetchNext();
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
                  if (_dualAudioModule != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        _usingDualAudio
                            ? 'English audio from $_dualAudioModule'
                            : 'Original audio',
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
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
                      if (_audioTracks.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.audiotrack, color: Colors.white),
                          onPressed: _showAudioTracks,
                        ),
                      if (_subtitleTracks.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.subtitles, color: Colors.white),
                          onPressed: _showSubtitleTracks,
                        ),
                      IconButton(
                        icon: const Icon(Icons.picture_in_picture_alt, color: Colors.white),
                        onPressed: () => unawaited(PictureInPicture.enter()),
                      ),
                      IconButton(
                        icon: const Icon(Icons.record_voice_over, color: Colors.white),
                        onPressed: _usingDualAudio ? _restoreOriginalAudio : _findEnglishAudio,
                        tooltip: _usingDualAudio ? 'Original audio' : 'Find English audio',
                      ),
                      IconButton(
                        icon: const Icon(Icons.search, color: Colors.white),
                        onPressed: _searchSubtitles,
                        tooltip: 'Search subtitles',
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


  Future<void> _searchSubtitles() async {
    final ep = _currentEpisode;
    final year = int.tryParse((_currentItem.subtitle ?? '').toString());
    final query = OnlineSubtitleQuery(
      title: _currentItem.title,
      year: year,
      season: ep?.season,
      episode: ep?.number,
      language: _state.preferredSubtitleLang.isEmpty ? 'en' : _state.preferredSubtitleLang,
    );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => OnlineSubtitleSearchSheet(
        query: query,
        storageKey: 'native:${_currentItem.id}',
        onLoaded: (file, result) async {
          await _controller?.addSubtitle(file.path);
          if (mounted) setState(() => _selectedSubtitle = _subtitleTracks.length);
        },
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
