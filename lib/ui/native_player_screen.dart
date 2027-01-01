import 'dart:async';
import 'dart:io';

import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/orientation_policy.dart';
import '../core/models.dart';
import '../core/player_tools.dart';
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
    this.controllerOverride,
  });

  /// Test seam: inject a controller whose events drive this screen.
  final NativeExoPlayerController? controllerOverride;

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
  int _currentEpisodeIndex = 0;
  List<Episode> _episodes = const <Episode>[];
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
  Map<String, String> _playHeaders = {};
  StreamSubscription<Map<String, dynamic>>? _sub;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _buffering = false;
  bool _playing = true;
  bool _ready = false;
  String? _error;
  String? _errorDetails;
  bool _hasVideo = true;
  Duration _buffered = Duration.zero;
  bool _controlsVisible = true;
  bool _locked = false;
  bool _allowAutoRotate = false;
  double _speed = 1.0;
  double _audioDelay = 0.0;
  bool _fitFill = false;
  Timer? _sleepTimer;
  Timer? _sleepCountdown;
  Duration _sleepRemaining = Duration.zero;
  bool _sleepEndOfEpisode = false;
  String _toastText = '';
  Timer? _toastTimer;
  Timer? _hideTimer;
  bool _prefetchedNext = false;
  Timer? _saveTimer;
  final Set<String> _failedSourceKeys = <String>{};
  bool _handlingError = false;
  Timer? _noFirstFrameTimer;
  bool _firstFrameSeen = false;
  bool _noFirstFrameRetried = false;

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
    _episodes = widget.episodes ?? const <Episode>[];
    _currentEpisodeIndex = widget.episodeIndex ?? 0;
    _source = widget.source;
    _sources = widget.sources ?? <StreamSource>[_source];
    if (_sources.isEmpty) _sources = <StreamSource>[_source];
    _sourceIndex = widget.sourceIndex ?? 0;
    if (_sourceIndex < 0 || _sourceIndex >= _sources.length) _sourceIndex = 0;
    _source = _sources[_sourceIndex];
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _saveProgress());
    if (widget.controllerOverride != null) {
      _attachController(widget.controllerOverride!);
    }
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
    int resume = widget.initialResumeMs ?? 0;
    try {
      _allowAutoRotate = _state.playerAutoRotate;
    } catch (_) {}
    try {
      await _applyOrientation();
    } catch (_) {}
    if (!mounted) return;
    try {
      final dbResume = await _state.resumeFor(widget.module.moduleId, _itemId);
      if (dbResume != null) resume = dbResume;
    } catch (_) {
      // Database or test environment: fall back to no resume.
    }
    try {
      await _preparePlayback();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not play this stream: ${shortPlaybackError(e.toString())}';
          _errorDetails = e.toString();
        });
      }
    }
    if (!mounted) return;
    _resumeMs = (resume > 5000) ? resume : 0;
    setState(() => _ready = true);
    _armNoFirstFrameTimer();
    _controlsVisible = true;
    _resetHideTimer();
  }

  Future<void> _applyOrientation() async {
    if (!Platform.isAndroid) return;
    try {
      final side = await readCurrentDeviceSide();
      final allowed = preferredOrientationsForPlayer(
        currentSide: side,
        autoRotate: _allowAutoRotate,
      );
      await SystemChrome.setPreferredOrientations(allowed);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } catch (_) {
      try {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
        ]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } catch (_) {}
    }
  }

  Future<void> _restoreSystemUi() async {
    if (!Platform.isAndroid) return;
    try {
      await setHomePortraitAuto();
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {}
  }

  int _resumeMs = 0;
  List<Map<String, dynamic>> _audioTracks = const <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _subtitleTracks = const <Map<String, dynamic>>[];
  int _selectedAudio = 0;
  int _selectedSubtitle = -1;

  @override
  void dispose() {
    _noFirstFrameTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _saveTimer?.cancel();
    _hideTimer?.cancel();
    _sleepTimer?.cancel();
    _sleepCountdown?.cancel();
    _toastTimer?.cancel();
    unawaited(_controller?.setSpeed(1.0) ?? Future.value());
    unawaited(WakelockPlus.disable());
    unawaited(_restoreSystemUi());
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
    try {
      await _state.saveProgress(
      widget.module.moduleId,
      _currentItem.id,
      _position.inMilliseconds,
      _duration.inMilliseconds,
      title: _currentItem.title,
    );
    } catch (_) {}
  }

  Future<void> _preparePlayback() async {
    final source = _source;
    if (source.isTorrent) return;
    _originalPlayUrl = '';
    final headers = source.headers;
    final rawUrl = source.url;
    final path = Uri.tryParse(rawUrl)?.path.toLowerCase() ?? '';
    final isHls = source.isHls || path.endsWith('.m3u8');
    if (headers.isEmpty && !isHls) {
      _playUrl = rawUrl;
      _playHeaders = headers;
      if (_originalPlayUrl.isEmpty) _originalPlayUrl = rawUrl;
      return;
    }
    final proxied = await _proxy.wrap(rawUrl, headers, isHls: isHls);
    _playUrl = proxied;
    _playHeaders = headers;
    if (_originalPlayUrl.isEmpty) _originalPlayUrl = proxied;
  }

  Future<void> _openSource(int index) async {
    if (index < 0 || index >= _sources.length) return;
    _sourceIndex = index;
    _source = _sources[index];
    await _preparePlayback();
    final resume = _position.inMilliseconds > 5000 ? _position.inMilliseconds : 0;
    await _controller?.load(_playUrl.isNotEmpty ? _playUrl : _source.url, headers: _playHeaders, startMs: resume);
    _restartFirstFrameWatch();
  }

  Future<void> _handlePlayerError(String message) async {
    if (_handlingError) return;
    _handlingError = true;
    try {
      _failedSourceKeys.add(streamSourceKey(_source));
      final keys = _sources.map(streamSourceKey).toList(growable: false);
      final next = nextSourceIndex(_sourceIndex, keys, _failedSourceKeys);
      if (next != null) {
        _sourceIndex = next;
        _source = _sources[next];
        await _preparePlayback();
        final resume = _position.inMilliseconds > 5000 ? _position.inMilliseconds : 0;
        await _controller?.load(
          _playUrl.isNotEmpty ? _playUrl : _source.url,
          headers: _playHeaders,
          startMs: resume,
        );
        _restartFirstFrameWatch();
        return;
      }
      // All servers failed: show a clear message instead of a black screen.
      if (mounted) {
        setState(() {
          _error = 'Could not play this stream: ${shortPlaybackError(message)}';
          _errorDetails = message;
          _buffering = false;
          _controlsVisible = true;
        });
        _hideTimer?.cancel();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not play this stream: ${shortPlaybackError(e.toString())}';
          _errorDetails = e.toString();
          _buffering = false;
          _controlsVisible = true;
        });
        _hideTimer?.cancel();
      }
    } finally {
      _handlingError = false;
    }
  }

  Map<String, String> _headersFor(StreamSource s) {
    // Pass module headers through to the player when a stream is played
    // directly (no proxy).
    return Map<String, String>.from(s.headers);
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


  void _attachController(NativeExoPlayerController c) {
    _controller = c;
    _sub?.cancel();
    _sub = c.events.listen((e) {
      if (!mounted) return;
      if (e['event'] == 'error') {
        final msg = e['message']?.toString() ?? 'Playback failed.';
        unawaited(_handlePlayerError(msg));
        return;
      }
      if (e['event'] == 'tracks') {
        try {
          final raw = e['tracks'];
          final decoded = raw is String ? jsonDecode(raw) : raw;
          final m = Map<String, dynamic>.from(decoded as Map);
          final audio = (m['audio'] as List?) ?? const [];
          final subs = (m['subtitle'] as List?) ?? const [];
          final video = (m['video'] as List?) ?? const [];
          setState(() {
            _audioTracks = audio.map((x) => Map<String, dynamic>.from(x as Map)).toList();
            _subtitleTracks = subs.map((x) => Map<String, dynamic>.from(x as Map)).toList();
            if (video.isEmpty && audio.isNotEmpty) {
              _hasVideo = false;
            } else if (video.isNotEmpty) {
              _hasVideo = true;
            }
          });
          _autoPickTracks();
        } catch (_) {}
      }
      if (e['event'] == 'state') {
        setState(() {
          _position = Duration(milliseconds: (e['positionMs'] as num?)?.toInt() ?? 0);
          _duration = Duration(milliseconds: (e['durationMs'] as num?)?.toInt() ?? 0);
          _buffered = Duration(milliseconds: (e['bufferedMs'] as num?)?.toInt() ?? _buffered.inMilliseconds);
          _buffering = e['buffering'] == true;
          _playing = e['playing'] == true;
          if (!_firstFrameSeen && (_duration.inMilliseconds > 0 || _position.inMilliseconds > 0)) {
            _firstFrameSeen = true;
            _noFirstFrameTimer?.cancel();
          }
          if (!_playing || _buffering || _error != null) {
            _controlsVisible = true;
          }
        });
        if (!_playing || _buffering || _error != null) {
          _hideTimer?.cancel();
        } else if (_controlsVisible) {
          _resetHideTimer();
        }
        _maybePrefetchNext();
        _checkSleepEndOfEpisode();
      }
    });
  }

  void _armNoFirstFrameTimer() {
    _noFirstFrameTimer?.cancel();
    _noFirstFrameTimer = Timer(const Duration(seconds: 15), () {
      if (!mounted || _firstFrameSeen || _error != null) return;
      unawaited(_handleNoFirstFrame());
    });
  }

  /// Each newly loaded link gets its own 15 seconds and its own retry.
  void _restartFirstFrameWatch() {
    _firstFrameSeen = false;
    _noFirstFrameRetried = false;
    _duration = Duration.zero;
    if (mounted) {
      setState(() {
        _error = null;
        _errorDetails = null;
      });
    }
    _armNoFirstFrameTimer();
  }

  Future<void> _handleNoFirstFrame() async {
    if (_firstFrameSeen || _error != null) return;
    if (!_noFirstFrameRetried) {
      _noFirstFrameRetried = true;
      try {
        await _controller?.load(
          _playUrl.isNotEmpty ? _playUrl : _source.url,
          headers: _playHeaders,
          startMs: _position.inMilliseconds,
        );
      } catch (_) {}
      if (mounted) _armNoFirstFrameTimer();
      return;
    }
    if (mounted) {
      setState(() {
        _error = 'Could not play this stream: no first frame';
        _errorDetails = 'No video frame arrived within 15 seconds.';
        _buffering = false;
        _controlsVisible = true;
      });
      _hideTimer?.cancel();
    }
  }

  Future<void> _tryNextSource() async {
    final keys = _sources.map(streamSourceKey).toList(growable: false);
    final next = nextSourceIndex(_sourceIndex, keys, _failedSourceKeys);
    if (next == null) {
      if (mounted) showSnack(context, 'No more sources to try.');
      return;
    }
    _failedSourceKeys.add(streamSourceKey(_source));
    _sourceIndex = next;
    _source = _sources[next];
    await _preparePlayback();
    await _controller?.load(
      _playUrl.isNotEmpty ? _playUrl : _source.url,
      headers: _playHeaders,
      startMs: 0,
    );
    _restartFirstFrameWatch();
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
      return const Scaffold(body: Center(child: VesperLoader(size: 72)));
    }
    final url = _playUrl.isNotEmpty ? _playUrl : _source.url;
    return Scaffold(
      backgroundColor: _hasVideo ? Colors.black : const Color(0xFF0E1A2B),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleControls,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (url.isNotEmpty && widget.controllerOverride == null)
              NativeExoPlayer(
                url: url,
                headers: _playHeaders,
                startMs: _resumeMs,
                onCreated: (c) {
                  _controller = c;
                  _sub = c.events.listen((e) {
                    if (!mounted) return;
                    if (e['event'] == 'error') {
                      final msg = e['message']?.toString() ?? 'Playback failed.';
                      unawaited(_handlePlayerError(msg));
                      return;
                    }
                    if (e['event'] == 'tracks') {
                      try {
                        final raw = e['tracks'];
                        final decoded = raw is String ? jsonDecode(raw) : raw;
                        final m = Map<String, dynamic>.from(decoded as Map);
                        final audio = (m['audio'] as List?) ?? const [];
                        final subs = (m['subtitle'] as List?) ?? const [];
                        final video = (m['video'] as List?) ?? const [];
                        setState(() {
                          _audioTracks = audio.map((x) => Map<String, dynamic>.from(x as Map)).toList();
                          _subtitleTracks = subs.map((x) => Map<String, dynamic>.from(x as Map)).toList();
                          if (video.isEmpty && audio.isNotEmpty) {
                            _hasVideo = false;
                          } else if (video.isNotEmpty) {
                            _hasVideo = true;
                          }
                        });
                        _autoPickTracks();
                      } catch (_) {}
                    }
                    if (e['event'] == 'state') {
                      setState(() {
                        _position = Duration(milliseconds: (e['positionMs'] as num?)?.toInt() ?? 0);
                        _duration = Duration(milliseconds: (e['durationMs'] as num?)?.toInt() ?? 0);
                        _buffered = Duration(milliseconds: (e['bufferedMs'] as num?)?.toInt() ?? _buffered.inMilliseconds);
                        _buffering = e['buffering'] == true;
                        _playing = e['playing'] == true;
                        if (!_firstFrameSeen && (_duration.inMilliseconds > 0 || _position.inMilliseconds > 0)) {
                          _firstFrameSeen = true;
                          _noFirstFrameTimer?.cancel();
                        }
                      });
                      _maybePrefetchNext();
        _checkSleepEndOfEpisode();
                    }
                  });
                },
              ),
            if (!_hasVideo && _error == null)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.audiotrack, size: 72, color: Colors.white54),
                    const SizedBox(height: 12),
                    Text(
                      _currentItem.title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70, fontSize: 18),
                    ),
                  ],
                ),
              ),
            if (_buffering && _error == null)
              const Center(child: VesperLoader(size: 48)),
            if (_toastText.isNotEmpty)
              Positioned(
                bottom: 140,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(_toastText, style: const TextStyle(color: Colors.white, fontSize: 13)),
                  ),
                ),
              ),
            if (_controlsVisible && !_locked)
              _buildControls(context),
            if (_error != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.redAccent, fontSize: 16),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed: _retry,
                            child: const Text('Retry'),
                          ),
                          TextButton(
                            onPressed: _tryNextSource,
                            child: const Text('Try next source'),
                          ),
                        ],
                      ),
                      if (_errorDetails != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            _errorDetails!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white38, fontSize: 11),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (_locked)
              Positioned(
                left: 12,
                top: MediaQuery.of(context).size.height / 2 - 20,
                child: IconButton(
                  icon: const Icon(Icons.lock, color: Colors.white),
                  onPressed: () => setState(() {
                    _locked = false;
                    _controlsVisible = true;
                    _resetHideTimer();
                  }),
                ),
              ),
          ],
        ),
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

  void _toggleControls() {
    if (_locked) return;
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) {
      _resetHideTimer();
    } else {
      _hideTimer?.cancel();
    }
  }

  bool get _shouldAutoHide =>
      _playing && !_buffering && _error == null && !_locked;

  void _resetHideTimer() {
    _hideTimer?.cancel();
    if (!_shouldAutoHide) return;
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || !_shouldAutoHide) return;
      setState(() => _controlsVisible = false);
    });
  }

  Future<void> _retry() async {
    await _controller?.load(_playUrl.isNotEmpty ? _playUrl : _source.url, headers: _playHeaders, startMs: _position.inMilliseconds);
    _restartFirstFrameWatch();
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (h > 0) return '$h:$m:$s';
    return '$m:$s';
  }

  String get _currentAudioLabel {
    if (_audioTracks.isEmpty) return 'None';
    if (_selectedAudio >= 0 && _selectedAudio < _audioTracks.length) {
      return _audioLabel(_audioTracks[_selectedAudio], _selectedAudio);
    }
    return _audioLabel(_audioTracks.first, 0);
  }

  String get _currentSubtitleLabel {
    if (_selectedSubtitle < 0) return 'None';
    if (_selectedSubtitle < _subtitleTracks.length) {
      return _subtitleLabel(_subtitleTracks[_selectedSubtitle], _selectedSubtitle);
    }
    return 'None';
  }


  Widget _buildControls(BuildContext context) {
    final title = _currentItem.title;
    final episodeLine = _currentEpisode == null ? '' : _currentEpisode!.label;
    return Positioned.fill(
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x66000000), Colors.transparent, Color(0x99000000)],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    _roundBtn(Icons.arrow_back, () => Navigator.of(context).maybePop()),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                          if (episodeLine.isNotEmpty)
                            Text(episodeLine, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white70, fontSize: 13)),
                        ],
                      ),
                    ),
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        _roundBtn(Icons.nights_stay_outlined, _showSleepSheet),
                        if (_sleepTimer != null || _sleepEndOfEpisode)
                          Positioned(
                            right: 2, top: 2,
                            child: Container(width: 8, height: 8, decoration: const BoxDecoration(color: Colors.amber, shape: BoxShape.circle)),
                          ),
                      ],
                    ),
                    const SizedBox(width: 8),
                    _roundBtn(_locked ? Icons.lock : Icons.lock_open, _toggleLock),
                    const SizedBox(width: 8),
                    _roundBtn(Icons.cast, _showCastSheet),
                    const SizedBox(width: 8),
                    _swBadge(),
                  ],
                ),
              ),
              Expanded(
                // The spinner and the error panel use the middle of the screen.
                child: _buffering || _error != null
                    ? const SizedBox.shrink()
                    : Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _bigRoundBtn(Icons.replay_10, () { _skip(-10); _resetHideTimer(); }),
                      const SizedBox(width: 24),
                      _bigRoundBtn(_playing ? Icons.pause : Icons.play_arrow, () {
                        if (_playing) { _controller?.pause(); } else { _controller?.play(); }
                        _resetHideTimer();
                      }),
                      const SizedBox(width: 24),
                      _bigRoundBtn(Icons.forward_10, () { _skip(10); _resetHideTimer(); }),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Text(_fmt(_position), style: const TextStyle(color: Colors.white, fontSize: 12)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 3,
                              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                              activeTrackColor: Colors.white,
                              inactiveTrackColor: Colors.white24,
                              thumbColor: Colors.white,
                            ),
                            child: Slider(
                              value: _duration.inMilliseconds > 0 ? _position.inMilliseconds.toDouble().clamp(0, _duration.inMilliseconds.toDouble()) : 0,
                              max: _duration.inMilliseconds > 0 ? _duration.inMilliseconds.toDouble() : 1,
                              onChanged: (v) { _controller?.seekTo(v.toInt()); _resetHideTimer(); },
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(_fmt(_duration), style: const TextStyle(color: Colors.white, fontSize: 12)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _labeledBtn(Icons.graphic_eq, _currentAudioLabel, _showAudioSheet),
                          _labeledBtn(Icons.subtitles, _currentSubtitleLabel, _showSubtitlesSheet),
                          _labeledBtn(Icons.speed, '${_speed.toStringAsFixed(1)}x', _showSpeedSheet),
                          _labeledBtn(Icons.picture_in_picture_alt, 'PiP', () { unawaited(PictureInPicture.enter()); _resetHideTimer(); }),
                          _labeledBtn(Icons.hd, _currentQualityLabel, _showSwSheet),
                          _labeledBtn(Icons.fit_screen, _fitFill ? 'Fill' : 'Fit', () { setState(() => _fitFill = !_fitFill); unawaited(_controller?.setResizeMode(_fitFill ? 'fill' : 'fit') ?? Future.value()); _resetHideTimer(); }),
                          _labeledBtn(Icons.list, 'Episodes', () { _showEpisodes(); _resetHideTimer(); }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _roundBtn(IconData icon, VoidCallback onTap, {double size = 40}) {
    return InkWell(
      onTap: () { onTap(); _resetHideTimer(); },
      child: Container(
        width: size, height: size,
        decoration: const BoxDecoration(color: Colors.white24, shape: BoxShape.circle),
        child: Icon(icon, color: Colors.white, size: size * 0.5),
      ),
    );
  }

  Widget _bigRoundBtn(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: () { onTap(); _resetHideTimer(); },
      child: Container(
        width: 64, height: 64,
        decoration: const BoxDecoration(color: Colors.white24, shape: BoxShape.circle),
        child: Icon(icon, color: Colors.white, size: 36),
      ),
    );
  }

  Widget _swBadge() {
    return InkWell(
      onTap: () { _showSwSheet(); _resetHideTimer(); },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(16)),
        child: const Text('SW', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
      ),
    );
  }

  Widget _labeledBtn(IconData icon, String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 24),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(color: Colors.white, fontSize: 11)),
          ],
        ),
      ),
    );
  }

  void _toggleLock() {
    setState(() {
      _locked = !_locked;
      if (_locked) {
        _controlsVisible = false;
        _hideTimer?.cancel();
        final o = MediaQuery.of(context).orientation;
        if (o == Orientation.portrait) {
          SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
        } else {
          SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
        }
      } else {
        _controlsVisible = true;
        _resetHideTimer();
        SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      }
    });
  }

  void _showStub(String name) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('$name control is coming in the next part.',
            style: const TextStyle(color: Colors.white)),
        ),
      ),
    );
  }

  void _showEpisodes() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: 420,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                child: Row(
                  children: [
                    const Icon(Icons.list, color: Colors.white),
                    const SizedBox(width: 8),
                    Text('Episodes (${_episodes.length})', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                    const Spacer(),
                    IconButton(icon: const Icon(Icons.close, color: Colors.white), onPressed: () => Navigator.pop(ctx)),
                  ],
                ),
              ),
              Expanded(
                child: _episodes.isEmpty
                    ? const Center(child: Text('No episodes', style: TextStyle(color: Colors.white)))
                    : ListView.builder(
                  itemCount: _episodes.length,
                  itemBuilder: (_, i) {
                    final ep = _episodes[i];
                    final current = i == _currentEpisodeIndex;
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      child: InkWell(
                        onTap: () async {
                          Navigator.pop(ctx);
                          _currentEpisodeIndex = i;
                          _currentEpisode = ep;
                          await _preparePlayback();
                          await _controller?.load(_playUrl.isNotEmpty ? _playUrl : _source.url, headers: _playHeaders, startMs: 0);
                          if (mounted) setState(() {});
                        },
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            border: Border.all(color: current ? Colors.white : Colors.white24, width: current ? 1.5 : 1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 80, height: 45,
                                decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(8)),
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    const Icon(Icons.play_circle, color: Colors.white, size: 20),
                                    Positioned(
                                      bottom: 2, left: 4,
                                      child: Text('EP ${ep.number ?? (i + 1)}', style: const TextStyle(color: Colors.white, fontSize: 10)),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(child: Text('Episode ${ep.number > 0 ? ep.number : i + 1}: ${ep.title}', style: TextStyle(color: current ? Colors.white : Colors.white70, fontWeight: current ? FontWeight.bold : FontWeight.normal))),
                              if (current) const Icon(Icons.check_circle, color: Colors.white, size: 16),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }


  void _showToast(String text) {
    _toastTimer?.cancel();
    setState(() => _toastText = text);
    _toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toastText = '');
    });
  }

  Future<void> _setSpeed(double speed) async {
    _speed = speed;
    await _controller?.setSpeed(speed);
    if (mounted) setState(() {});
    final label = speed == 1.0 ? 'Normal speed' : '${_formatSpeed(speed)}× speed';
    _showToast(label);
  }

  String _formatSpeed(double s) {
    if (s == s.roundToDouble()) return s.toStringAsFixed(0);
    return s.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  void _showSpeedSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setSheet) {
          final values = <double>[0.25, 0.5, 0.75, 1.0, 1.25, 1.35, 1.5, 1.75, 2.0];
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                  const SizedBox(height: 12),
                  const Text('PLAYBACK SPEED', style: TextStyle(color: Color(0xFF9AA3AD), fontSize: 11, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 16),
                  Text('${_speed.toStringAsFixed(2)}x', style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _sheetRoundBtn(Icons.remove, () async {
                        final idx = values.indexOf(_speed);
                        if (idx > 0) {
                          await _setSpeed(values[idx - 1]);
                          setSheet(() {});
                        }
                      }),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 2,
                            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 0),
                            activeTrackColor: Colors.white54,
                            inactiveTrackColor: Colors.white24,
                          ),
                          child: Slider(
                            value: values.indexOf(_speed).toDouble().clamp(0, (values.length - 1).toDouble()),
                            min: 0,
                            max: (values.length - 1).toDouble(),
                            divisions: values.length - 1,
                            onChanged: (v) {},
                            onChangeEnd: (v) async {
                              final i = v.round().clamp(0, values.length - 1);
                              await _setSpeed(values[i]);
                              setSheet(() {});
                            },
                          ),
                        ),
                      ),
                      _sheetRoundBtn(Icons.add, () async {
                        final idx = values.indexOf(_speed);
                        if (idx >= 0 && idx < values.length - 1) {
                          await _setSpeed(values[idx + 1]);
                          setSheet(() {});
                        }
                      }),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: values.map((v) {
                      final chosen = v == _speed;
                      return InkWell(
                        onTap: () async {
                          await _setSpeed(v);
                          setSheet(() {});
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            border: Border.all(color: chosen ? Colors.white : Colors.white24, width: chosen ? 1.5 : 1),
                            borderRadius: BorderRadius.circular(24),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('${v.toString()}x', style: const TextStyle(color: Colors.white, fontSize: 13)),
                              if (v == 1.0) const Text('Normal', style: TextStyle(color: Colors.white70, fontSize: 10)),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          );
        });
      },
    );
  }

  void _showSleepSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setSheet) {
          final options = <int?>[null, 15, 30, 45, 60, -1];
          final labels = <String>['Off', '15 min', '30 min', '45 min', '60 min', 'End of episode'];
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                  const SizedBox(height: 12),
                  const Text('SLEEP TIMER', style: TextStyle(color: Color(0xFF9AA3AD), fontSize: 11, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 16),
                  Text(_sleepLabelBig(), style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _sheetRoundBtn(Icons.remove, () {}),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(trackHeight: 2),
                          child: Slider(value: 0, min: 0, max: 1, onChanged: (_) {}),
                        ),
                      ),
                      _sheetRoundBtn(Icons.add, () {}),
                    ],
                  ),
                  const Text('Adjust by 5 minutes', style: TextStyle(color: Color(0xFF9AA3AD), fontSize: 11)),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: List.generate(options.length, (i) {
                      final chosen = _isSleepChosen(options[i]);
                      return InkWell(
                        onTap: () {
                          _chooseSleep(options[i]);
                          setSheet(() {});
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            border: Border.all(color: chosen ? Colors.white : Colors.white24, width: chosen ? 1.5 : 1),
                            borderRadius: BorderRadius.circular(24),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(labels[i], style: const TextStyle(color: Colors.white, fontSize: 13)),
                              if (chosen) ...[
                                const SizedBox(width: 6),
                                const Icon(Icons.check_circle, color: Colors.white, size: 16),
                              ],
                            ],
                          ),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          );
        });
      },
    );
  }

  String _sleepLabelBig() {
    if (_sleepEndOfEpisode) return 'End of episode';
    if (_sleepTimer == null) return 'Off';
    if (_sleepRemaining.inMinutes > 0) return '${_sleepRemaining.inMinutes} min left';
    return 'Off';
  }

  bool _isSleepChosen(int? opt) {
    if (opt == null) return _sleepTimer == null && !_sleepEndOfEpisode;
    if (opt == -1) return _sleepEndOfEpisode;
    return _sleepRemaining.inMinutes == opt && _sleepTimer != null;
  }

  void _chooseSleep(int? opt) {
    _sleepCountdown?.cancel();
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndOfEpisode = false;
    if (opt == null) {
      _sleepRemaining = Duration.zero;
      setState(() {});
      return;
    }
    if (opt == -1) {
      _sleepEndOfEpisode = true;
      setState(() {});
      return;
    }
    _sleepRemaining = Duration(minutes: opt);
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _sleepRemaining -= const Duration(seconds: 1);
      if (_sleepRemaining <= Duration.zero) {
        _sleepCountdown?.cancel();
        _sleepTimer?.cancel();
        _sleepTimer = null;
        _controller?.pause();
        _showToast('Sleep timer ended');
        setState(() {
          _sleepRemaining = Duration.zero;
        });
      } else {
        setState(() {});
      }
    });
    setState(() {});
  }

  Widget _sheetRoundBtn(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Container(
        width: 40, height: 40,
        decoration: const BoxDecoration(color: Colors.white24, shape: BoxShape.circle),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    );
  }


  void _checkSleepEndOfEpisode() {
    if (!_sleepEndOfEpisode) return;
    if (_playing) return;
    if (_duration.inMilliseconds <= 0) return;
    if (_position.inMilliseconds < _duration.inMilliseconds - 1000) return;
    _sleepEndOfEpisode = false;
    _controller?.pause();
    _showToast('Sleep timer ended');
    setState(() {});
  }

  void _showSubtitlesSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setSheet) {
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                  const SizedBox(height: 12),
                  const Text('SUBTITLES', style: TextStyle(color: Color(0xFF9AA3AD), fontSize: 11, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 12),
                  _trackCard(
                    icon: Icons.subtitles_off,
                    title: 'Disabled',
                    subtitle: '',
                    chosen: _selectedSubtitle < 0,
                    onTap: () {
                      setState(() => _selectedSubtitle = -1);
                      _controller?.selectTrack('subtitle', '');
                      Navigator.pop(ctx);
                    },
                  ),
                  for (var i = 0; i < _subtitleTracks.length; i++)
                    _trackCard(
                      icon: Icons.subtitles,
                      title: _subtitleLabel(_subtitleTracks[i], i),
                      subtitle: '${_subtitleTracks[i]['mimeType'] ?? 'application/x-media3-cues'} · ${_subtitleLabel(_subtitleTracks[i], i)}',
                      chosen: i == _selectedSubtitle,
                      onTap: () {
                        final t = _subtitleTracks[i];
                        _controller?.selectTrack('subtitle', t['id'].toString());
                        setState(() => _selectedSubtitle = i);
                        Navigator.pop(ctx);
                      },
                    ),
                  _trackCard(
                    icon: Icons.search,
                    title: 'Search online subtitles',
                    subtitle: '',
                    chosen: false,
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(_searchSubtitles());
                    },
                  ),
                ],
              ),
            ),
          );
        });
      },
    );
  }

  void _showAudioSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setSheet) {
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                  const SizedBox(height: 12),
                  const Text('AUDIO', style: TextStyle(color: Color(0xFF9AA3AD), fontSize: 11, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.white24),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.audiotrack, color: Colors.white),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Audio delay', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                              Text(_delayText(), style: const TextStyle(color: Color(0xFF9AA3AD), fontSize: 13)),
                            ],
                          ),
                        ),
                        _sheetRoundBtn(Icons.remove, () => _adjustDelay(-0.05)),
                        const SizedBox(width: 8),
                        Text('${_audioDelay.toStringAsFixed(2)}s', style: const TextStyle(color: Colors.white, fontSize: 13)),
                        const SizedBox(width: 8),
                        _sheetRoundBtn(Icons.add, () => _adjustDelay(0.05)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (var i = 0; i < _audioTracks.length; i++)
                    _trackCard(
                      icon: Icons.audiotrack,
                      title: _audioLabel(_audioTracks[i], i),
                      subtitle: '${_audioTracks[i]['mimeType'] ?? 'audio/mp4a-latm'} · ${i + 1}. ${_audioLabel(_audioTracks[i], i)}',
                      chosen: i == _selectedAudio,
                      onTap: () {
                        final t = _audioTracks[i];
                        _controller?.selectTrack('audio', t['id'].toString());
                        setState(() => _selectedAudio = i);
                        Navigator.pop(ctx);
                      },
                    ),
                ],
              ),
            ),
          );
        });
      },
    );
  }

  String _delayText() {
    if (_audioDelay == 0) return 'In sync';
    if (_audioDelay > 0) return '${_audioDelay.toStringAsFixed(2)}s late';
    return '${(-_audioDelay).toStringAsFixed(2)}s early';
  }

  void _adjustDelay(double delta) {
    var next = _audioDelay + delta;
    if (next < -5.0) next = -5.0;
    if (next > 5.0) next = 5.0;
    _audioDelay = (next * 20).round() / 20.0;
    unawaited(_controller?.setAudioDelay(_audioDelay) ?? Future.value());
    setState(() {});
  }

  Widget _trackCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool chosen,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border.all(color: chosen ? Colors.white : Colors.white24, width: chosen ? 1.5 : 1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(icon, color: Colors.white),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
                    if (subtitle.isNotEmpty)
                      Text(subtitle, style: const TextStyle(color: Color(0xFF9AA3AD), fontSize: 12)),
                  ],
                ),
              ),
              if (chosen) const Icon(Icons.check_circle, color: Colors.white),
            ],
          ),
        ),
      ),
    );
  }


  bool _isDrmLocked(StreamSource s) {
    final ct = (s.contentType ?? '').toLowerCase();
    final label = (s.label ?? '').toLowerCase();
    return ct == 'drm' || label.contains('drm') || s.url.toLowerCase().contains('drm');
  }

  void _showSwSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      isScrollControlled: true,
      builder: (ctx) {
        return SafeArea(
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.7,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                  const SizedBox(height: 12),
                  const Row(
                    children: [
                      Expanded(child: Text('SERVER', style: TextStyle(color: Color(0xFF9AA3AD), fontSize: 11, letterSpacing: 1.5, fontWeight: FontWeight.w600))),
                      SizedBox(width: 1),
                      Expanded(child: Text('QUALITY', style: TextStyle(color: Color(0xFF9AA3AD), fontSize: 11, letterSpacing: 1.5, fontWeight: FontWeight.w600))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: ListView.builder(
                          itemCount: _sources.length,
                          itemBuilder: (_, i) {
                            final s = _sources[i];
                            final chosen = i == _sourceIndex;
                            final locked = _isDrmLocked(s);
                            final q = s.height != null ? '${s.height}' : (s.quality.isNotEmpty ? s.quality : 'auto');
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 8, right: 4),
                              child: InkWell(
                                onTap: locked ? null : () async {
                                  final pos = _position.inMilliseconds;
                                  await _openSource(i);
                                  if (_duration.inMilliseconds > 0) {
                                    await _controller?.seekTo(pos);
                                  } else {
                                    _showToast('Restarted from start');
                                  }
                                  if (mounted) setState(() {});
                                  Navigator.pop(ctx);
                                },
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    border: Border.all(color: chosen ? Colors.white : Colors.white24, width: chosen ? 1.5 : 1),
                                    borderRadius: BorderRadius.circular(12),
                                    color: locked ? Colors.white10 : null,
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          const Icon(Icons.dns, color: Colors.white, size: 18),
                                          const SizedBox(width: 6),
                                          Expanded(child: Text(s.serverName ?? 'Source ${i + 1}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14))),
                                          if (chosen) const Icon(Icons.check_circle, color: Colors.white, size: 16),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          _badge(q),
                                          const SizedBox(width: 4),
                                          _badge('CC ${s.subtitles.length}'),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(locked ? 'DRM locked' : '${s.type.toUpperCase()} · ${s.subtitles.length} subtitles',
                                        style: TextStyle(color: locked ? Colors.redAccent : const Color(0xFF9AA3AD), fontSize: 11)),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        )),
                        Container(width: 1, color: Colors.white24),
                        Expanded(child: ListView(
                          children: [
                            _qualityCard('Auto', 'Adaptive bitrate · ${_topQuality()}', chosen: _currentQualityLabel == 'Auto', onTap: () {
                              _switchQuality('Auto');
                              Navigator.pop(ctx);
                            }),
                            for (final h in _availableHeights())
                              _qualityCard('${h}p', _qualitySubtitle(h), chosen: _currentQualityLabel == '${h}p', onTap: () {
                                _switchQuality('${h}p');
                                Navigator.pop(ctx);
                              }),
                          ],
                        )),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _topQuality() {
    final hs = _availableHeights();
    if (hs.isEmpty) return 'unknown';
    return '${hs.first}p';
  }

  List<int> _availableHeights() {
    final set = <int>{};
    for (final s in _sources) {
      if (s.height != null) set.add(s.height!);
    }
    final list = set.toList()..sort((a, b) => b.compareTo(a));
    return list;
  }

  String _qualitySubtitle(int h) {
    // No real bitrate available in StreamSource; report honestly.
    return 'Quality unknown';
  }

  String get _currentQualityLabel {
    return _currentQualityLabelCache ?? 'Auto';
  }

  set _currentQualityLabel(String v) {
    _currentQualityLabelCache = v;
  }

  String? _currentQualityLabelCache;

  Widget _qualityCard(String title, String sub, {required bool chosen, required VoidCallback onTap}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            border: Border.all(color: chosen ? Colors.white : Colors.white24, width: chosen ? 1.5 : 1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              const Icon(Icons.high_quality, color: Colors.white, size: 18),
              const SizedBox(width: 6),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)),
                  Text(sub, style: const TextStyle(color: Color(0xFF9AA3AD), fontSize: 11)),
                ],
              )),
              if (chosen) const Icon(Icons.check_circle, color: Colors.white, size: 16),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badge(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(8)),
      child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 10)),
    );
  }

  void _showCastSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                const SizedBox(height: 12),
                _castRow('Vega Cast', Icons.qr_code, Icons.info_outline, 'No receivers found'),
                _castRow('Google Cast', Icons.cast, null, 'Searching for Cast devices on this Wi-Fi...'),
                _castRow('DLNA', Icons.wifi, null, 'Searching this Wi-Fi network...'),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _castRow(String title, IconData icon, IconData? trailing, String subtitle) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(border: Border.all(color: Colors.white24), borderRadius: BorderRadius.circular(12)),
        child: Row(
          children: [
            Icon(icon, color: Colors.white),
            const SizedBox(width: 12),
            Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                Text(subtitle, style: const TextStyle(color: Color(0xFF9AA3AD), fontSize: 12)),
              ],
            )),
            if (trailing != null) Icon(trailing, color: Colors.white),
          ],
        ),
      ),
    );
  }


  Future<void> _switchQuality(String label) async {
    _currentQualityLabelCache = label;
    final pos = _position.inMilliseconds;
    await _controller?.load(_playUrl.isNotEmpty ? _playUrl : _source.url, headers: _playHeaders, startMs: pos);
    if (mounted) setState(() {});
    _showToast('Quality: $label');
  }

  Future<void> _skip(int seconds) async {
    final ms = (_position.inMilliseconds + seconds * 1000).clamp(0, _duration.inMilliseconds);
    await _controller?.seekTo(ms);
  }

  Future<void> _nextEpisode() async {
    if (_currentEpisodeIndex + 1 >= _episodes.length) return;
    _currentEpisodeIndex++;
    _currentEpisode = _episodes[_currentEpisodeIndex];
    _resumeMs = 0;
    await _preparePlayback();
    await _controller?.load(_playUrl.isNotEmpty ? _playUrl : _source.url, headers: _playHeaders, startMs: 0);
    if (mounted) setState(() {});
  }

  Future<void> _prevEpisode() async {
    if (_currentEpisodeIndex <= 0) return;
    _currentEpisodeIndex--;
    _currentEpisode = _episodes[_currentEpisodeIndex];
    _resumeMs = 0;
    await _preparePlayback();
    await _controller?.load(_playUrl.isNotEmpty ? _playUrl : _source.url, headers: _playHeaders, startMs: 0);
    if (mounted) setState(() {});
  }
}
