import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:file_picker/file_picker.dart';
import 'package:provider/provider.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/app_state.dart';
import '../core/live_playback.dart';
import '../core/media_helpers.dart';
import '../core/server_preference.dart';
import '../core/video_quality.dart';
import '../core/downloads/stream_size.dart';
import '../core/downloads/stream_size_probe.dart';
import '../core/player_tools.dart';
import '../core/subtitles/online_subtitles.dart';
import 'online_subtitle_search_sheet.dart';
import '../core/telemetry.dart';
import '../core/db/app_database.dart';
import '../core/feature_flags.dart';
import '../core/orientation_policy.dart';
import '../core/live_favorites.dart';
import '../core/log.dart';
import '../core/models.dart';
import '../core/torrent/torrent_engine.dart';
import '../core/torrent/torrent_tracker.dart';
import '../core/playback/player_gestures.dart';
import '../core/playback/player_volume.dart';
import '../core/playback/stream_proxy.dart';
import '../core/pip.dart';
import '../core/downloads/subtitle_helpers.dart';
import '../core/downloads/size_probe.dart';
import 'downloads_screen.dart';
import 'player_controls.dart';
import 'player_queue_sheet.dart';
import 'widgets.dart';

/// Friendly translator for raw mpv/network errors.
String shortPlaybackError(String raw) {
  final lower = raw.toLowerCase();
  if (raw.contains('0xffffff92') ||
      lower.contains('ffffff92') ||
      lower.contains('-110') ||
      lower.contains('etimedout') ||
      lower.contains('timed out') ||
      lower.contains('timeout')) {
    return 'The server didn\'t respond in time. Check your connection or try another source.';
  }
  if (lower.contains('econnrefused') ||
      lower.contains('connection refused') ||
      lower.contains('unreachable') ||
      lower.contains('no route to host') ||
      lower.contains('network is unreachable')) {
    return 'Can\'t reach this server.';
  }
  if (lower.contains('ssl') ||
      lower.contains('certificate') ||
      lower.contains('cert') ||
      lower.contains('handshake')) {
    return 'Secure connection failed.';
  }
  if (lower.contains('403') || lower.contains('401')) {
    return 'This channel is blocked';
  }
  if (lower.contains('404') || lower.contains('410')) {
    return 'This link is dead';
  }
  if (lower.contains('connection reset') ||
      lower.contains('input/output error') ||
      lower.contains('tcp:')) {
    return 'The connection was interrupted. Try again.';
  }
  if (lower.contains('bad state') ||
      lower.contains('no peers') ||
      lower.contains('no peer')) {
    return 'Could not find peers for this torrent. Tap Retry or try another source.';
  }
  if (raw.trim().isEmpty) {
    return 'Playback failed. Tap View details for the full error.';
  }
  final firstLine = raw.split('\n').first.trim();
  return firstLine.length > 120 ? '${firstLine.substring(0, 120)}…' : firstLine;
}

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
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

  /// Resume position passed by Continue Watching, so a backup source keeps it.
  final int? initialResumeMs;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  late final Player _player;
  late final VideoController _controller;
  late final AppState _state;
  final StreamProxy _proxy = StreamProxy();
  Timer? _saveTimer;
  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String? _error;
  String? _errorDetails;
  bool _buffering = false;
  String? _statusText;
  int _retryAttempt = 0;
  bool _handlingError = false;
  bool _allowAutoRotate = false;
  final List<SubtitleTrack> _subtitleTracks = <SubtitleTrack>[];
  List<DownloadedSubtitle> _downloadedSubtitles = const <DownloadedSubtitle>[];
  final Set<String> _failedSubtitleUrls = <String>{};
  int _selectedSubtitle = -1;
  final List<AudioTrack> _audioTracks = <AudioTrack>[];
  int _selectedAudio = 0;
  int _skipIntroSeconds = 0;

  // First-frame / black-picture watchdog state.
  double _videoAspect = 16 / 9;
  String _videoSize = '';
  bool _sawVideo = false;
  bool _videoReopenTried = false;
  bool _softwareTried = false;
  int _openToken = 0;
  Timer? _firstFrameTimer;
  Timer? _liveFirstFrameTimer;
  String? _lastMpvError;
  bool _diagLoading = false;

  late MediaItem _currentItem;
  late StreamSource _source;

  String get _sourceInfoLine {
    final parts = <String>[];
    final server = _source.serverName?.trim() ?? '';
    if (server.isNotEmpty) parts.add(server);
    final label = _source.label?.trim() ?? '';
    if (label.isNotEmpty && label != server) parts.add(label);
    final fileName = _source.torrentFileName?.trim();
    if (fileName != null && fileName.isNotEmpty) {
      parts.add(fileName);
    } else {
      try {
        final name = Uri.parse(_source.url).pathSegments.last;
        if (name.isNotEmpty && !name.endsWith('.m3u8')) parts.add(Uri.decodeComponent(name));
      } on Object {
        // URL parsing is only a hint.
      }
    }
    return parts.join(' · ');
  }
  final List<TorrentSession> _torrentSessions = <TorrentSession>[];
  List<StreamSource> _sources = const <StreamSource>[];
  int _sourceIndex = 0;
  final Set<String> _failedSourceKeys = <String>{};
  Episode? _currentEpisode;
  late int _currentEpisodeIndex;
  late List<Episode> _episodes;
  final Set<String> _failedLiveChannels = <String>{};
  bool _failoverScheduled = false;
  int _liveDeadCount = 0;
  bool _autoSwitching = false;
  bool _liveSkipExhausted = false;
  bool _locked = false;
  bool _autoplayNext = true;
  double _appVolume = 100.0;
  EqualizerSettings _equalizer = const EqualizerSettings();
  bool _audioFilterDisabled = false;
  SubtitleStyle _subtitleStyle = const SubtitleStyle();
  double _subtitleDelay = 0.0;
  int? _sleepTimerMinutes;
  DateTime? _sleepTimerEnd;
  Timer? _sleepTimerTicker;
  ABRepeat _abRepeat = const ABRepeat();
  bool _audioOnly = false;
  int _nextCountdown = 0;
  int? _pendingNextIndex;
  Timer? _nextCountdownTimer;
  BoxFit _fit = BoxFit.contain;
  int _fitIndex = 0;
  final TransformationController _zoomController = TransformationController();
  bool _zoomed = false;
  final List<BoxFit> _fits = const [BoxFit.contain, BoxFit.cover, BoxFit.fill];

  String get _itemId => _currentEpisode == null
      ? _currentItem.id
      : '${_currentItem.id}:${_currentEpisode!.id}';

  String get _titleText => _currentEpisode == null
      ? _currentItem.title
      : '${_currentItem.title} · ${_currentEpisode!.label}';

  bool get _isLive =>
      kLiveTvV1 &&
      (widget.item.isLive ||
          (_currentItem.isLive) ||
          (_currentEpisode?.isLive ?? false));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _state = context.read<AppState>();
    _equalizer = EqualizerSettings.decode(_state.settings['player.equalizer']);
    _subtitleStyle = SubtitleStyle.decode(_state.settings['player.subtitleStyle']);
    _subtitleDelay = double.tryParse(_state.settings['player.subtitleDelay'] ?? '') ?? 0.0;
    _player = Player(
      configuration: const PlayerConfiguration(
        bufferSize: 96 * 1024 * 1024,
        logLevel: MPVLogLevel.warn,
      ),
    );
    _controller = VideoController(_player);
    _zoomController.addListener(_onZoomChanged);
    // _applyMpvOptions() is awaited in _boot() before the first open so the
    // demuxer/cache/header options are in place before playback starts.
    _currentItem = widget.item;
    _source = widget.source;
    _sources = widget.sources ?? <StreamSource>[_source];
    if (_sources.isEmpty) _sources = <StreamSource>[_source];
    _applyPreferredServerOrder();
    _sourceIndex =
        widget.sourceIndex ?? _sources.indexWhere((s) => s.url == _source.url);
    if (_sourceIndex < 0) _sourceIndex = 0;
    _currentEpisode = widget.episode;
    _episodes = widget.episodes ?? const <Episode>[];
    _currentEpisodeIndex = widget.episodeIndex ?? 0;
    _subs.add(_player.stream.position.listen((v) {
      _position = v;
      // A-B repeat.
      if (!_isLive &&
          _abRepeat.isActive &&
          _abRepeat.pointB != null &&
          v >= _abRepeat.pointB!) {
        unawaited(_player.seek(_abRepeat.pointA!));
      }
      // End-of-episode sleep timer.
      if (_sleepTimerMinutes == 0 &&
          _player.state.duration.inMilliseconds > 0 &&
          v >= _player.state.duration - const Duration(seconds: 2)) {
        unawaited(_finishSleepTimer());
      }
      if (mounted) setState(() {});
    }));
    _subs.add(_player.stream.buffering.listen((v) {
      if (!mounted) return;
      setState(() => _buffering = v);
    }));
    _subs.add(_player.stream.duration.listen((v) {
      _duration = v;
      if (mounted) setState(() {});
    }));
    _subs.add(_player.stream.videoParams.listen((p) {
      final w = p.w ?? 0;
      final h = p.h ?? 0;
      if (w <= 0 || h <= 0) return;
      var aspect = w / h;
      final reported = p.aspect;
      if (reported != null && reported > 0.2 && reported < 5) aspect = reported;
      if (!mounted) return;
      _firstFrameTimer?.cancel();
      _liveFirstFrameTimer?.cancel();
      setState(() {
        _sawVideo = true;
        _videoSize = '${w}x$h';
        _videoAspect = aspect;
      });
    }));
    _subs.add(_player.stream.tracks.listen((tracks) {
      if (!mounted) return;
      setState(() {
        _refreshAudioTracks(tracks.audio
            .where((t) => t.id != 'auto' && t.id != 'no')
            .toList(growable: false));
        final existing = _subtitleTracks.map((t) => t.id).toSet();
        for (final t in tracks.subtitle) {
          if (t.id == 'auto' || t.id == 'no') continue;
          if (existing.contains(t.id)) continue;
          _subtitleTracks.add(t);
          existing.add(t.id);
        }
      });
      // Auto-select preferred languages once tracks appear.
      if (_audioTracks.isNotEmpty) {
        final pref =
            _state.audioLangFor(widget.module.moduleId, _itemId).toLowerCase();
        if (pref.isNotEmpty) {
          for (var i = 0; i < _audioTracks.length; i++) {
            final t = _audioTracks[i];
            final lang = (t.language ?? t.title ?? '').toLowerCase();
            if (lang.contains(pref)) {
              if (_selectedAudio != i) {
                _selectedAudio = i;
                try {
                  _player.setAudioTrack(_audioTracks[i]);
                } catch (e, s) {
                  AppLog.caught('select an audio track', e, s);
                }
              }
              break;
            }
          }
        }
      }
      if (_subtitleTracks.isNotEmpty) {
        final pref = _state
            .subtitleLangFor(widget.module.moduleId, _itemId)
            .toLowerCase();
        if (pref.isNotEmpty) {
          for (var i = 0; i < _subtitleTracks.length; i++) {
            final t = _subtitleTracks[i];
            final lang = (t.language ?? t.title ?? '').toLowerCase();
            if (lang.contains(pref)) {
              if (_selectedSubtitle != i) {
                _selectedSubtitle = i;
                try {
                  _player.setSubtitleTrack(_subtitleTracks[i]);
                } catch (e, s) {
                  AppLog.caught('select a subtitle track', e, s);
                }
              }
              break;
            }
          }
        }
      }
    }));
    _subs.add(_player.stream.error.listen((m) {
      if (!mounted) return;
      if (_isSubtitleError(m)) {
        _handleSubtitleError(m);
        return;
      }
      if (_isAudioFilterError(m) && !_audioFilterDisabled) {
        unawaited(_handleAudioFilterFailure());
        return;
      }
      unawaited(_handlePlaybackError(m));
    }));
    _subs.add(_player.stream.completed.listen((completed) {
      if (!_isLive && completed && mounted) {
        unawaited(_saveProgress());
      }
      if (!_isLive &&
          completed &&
          mounted &&
          PlayerGestureDecisions.shouldStartNextEpisode(
            autoplayNext: _autoplayNext,
            isLive: _isLive,
            currentIndex: _currentEpisodeIndex,
            episodeCount: _episodes.length,
            completed: completed,
          )) {
        final next = PlayerGestureDecisions.nextEpisodeIndex(
          _currentEpisodeIndex,
          _episodes.length,
        );
        if (next != null) {
          _startNextEpisodeCountdown(next);
        }
      }
    }));
    _saveTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _saveProgress(),
    );
    unawaited(WakelockPlus.enable());
    unawaited(_boot());
  }

  /// Read the setting first, then make exactly one orientation decision, then
  /// open the stream. Two unawaited calls is what let the player open portrait.
  Future<void> _boot() async {
    await _loadSetting();
    if (!mounted) return;
    await _applyOrientation();
    if (!mounted) return;
    await _applyMpvOptions();
    if (!mounted) return;
    await _open();
  }

  Future<void> _loadSetting() async {
    try {
      if (!mounted) return;
      final state = context.read<AppState>();
      setState(() {
        _allowAutoRotate = state.playerAutoRotate;
        _autoplayNext = _isLive ? false : state.playerAutoplayNext;
        _skipIntroSeconds = _isLive ? 0 : state.playerSkipIntroSeconds;
        _appVolume = parseAppVolume(state.settings['player.appVolume']);
      });
    } catch (e, s) {
      AppLog.caught('load player settings', e, s);
    }
  }

  Future<void> _applyOrientation() async {
    if (!kPlayerOrientationV2) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      return;
    }
    // Pick the landscape side the phone is in right now (or landscapeLeft when
    // it is portrait) and stay on that single side for the whole video. The
    // phone's own auto-rotate setting is respected for portrait, but landscape
    // never flips to the opposite side.
    final side = await readCurrentDeviceSide();
    final allowed = preferredOrientationsForPlayer(
      currentSide: side,
      autoRotate: _allowAutoRotate,
    );
    await SystemChrome.setPreferredOrientations(allowed);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  Future<void> _applyMpvOptions() async {
    final opts = buildMpvOptions(
      equalizer: _equalizer,
      audioFilterDisabled: _audioFilterDisabled,
      hwdec: _hwdecValue,
    );
    for (final entry in opts.entries) {
      try {
        await (_player.platform as dynamic)
            ?.setProperty(entry.key, entry.value);
      } catch (e, s) {
        AppLog.caught('apply mpv option ${entry.key}', e, s);
      }
    }
  }

  String get _hwdecValue => switch (_state.playerHwdec) {
        'hardware' => 'mediacodec-copy',
        'software' => 'no',
        _ => 'auto-safe',
      };

  /// 6 s after an open: if no video track has produced a frame while the
  /// position is moving, try the two cheap fixes once each.
  void _startVideoWatchdog() {
    if (!kPlayerBlackScreenFix) return;
    _firstFrameTimer?.cancel();
    if (_sawVideo) return;
    final token = ++_openToken;
    _firstFrameTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted || token != _openToken || _sawVideo) return;
      if (_position < const Duration(seconds: 1) && !_player.state.playing) {
        return;
      }
      unawaited(_recoverBlackPicture(token));
    });
  }

  void _startLiveFirstFrameTimeout() {
    if (!_isLive || _sawVideo) return;
    _liveFirstFrameTimer?.cancel();
    _liveFirstFrameTimer = Timer(kLiveStallTimeout, () {
      if (!mounted || _sawVideo || !_isLive) return;
      unawaited(_handleDeadLiveChannel(
          'No video frame within ${kLiveStallTimeout.inSeconds}s'));
    });
  }

  Future<void> _recoverBlackPicture(int token) async {
    if (!mounted || token != _openToken || _sawVideo) return;
    // 1. No video track at all: ask for vid=auto and re-open the same source.
    if (!_videoReopenTried) {
      _videoReopenTried = true;
      _lastMpvError =
          'No video track/video-params after 6 s; re-opening with vid=auto.';
      debugPrint('[player] $_lastMpvError');
      try {
        await (_player.platform as dynamic).setProperty('vid', 'auto');
      } catch (e, s) {
        AppLog.caught('set vid=auto', e, s);
      }
      await _reopenCurrent();
      _startVideoWatchdog();
      _startLiveFirstFrameTimeout();
      return;
    }
    // 2. Still black: software decoding once, remembered on this device.
    if (!_softwareTried && _state.playerHwdec != 'software') {
      _softwareTried = true;
      _lastMpvError =
          'Still no picture after vid=auto; switching to software decoding.';
      debugPrint('[player] $_lastMpvError');
      try {
        await _state.setSetting('player.hwdec', 'software');
      } catch (e, s) {
        AppLog.caught('save the hwdec setting', e, s);
      }
      try {
        await (_player.platform as dynamic).setProperty('hwdec', 'no');
      } catch (e, s) {
        AppLog.caught('set hwdec=no', e, s);
      }
      await _reopenCurrent();
      _startVideoWatchdog();
      _startLiveFirstFrameTimeout();
    }
  }

  Future<void> _reopenCurrent() async {
    try {
      final resume = _isLive
          ? null
          : (_position.inMilliseconds > 2000 ? _position : null);
      final target = await _preparePlayback(_source);
      await _player.open(
        Media(
          target.url,
          httpHeaders: target.headers,
          start: resume,
        ),
        play: true,
      );
      unawaited(_applyMpvOptions());
    } on Object catch (e) {
      _lastMpvError = 'Re-open failed: $e';
      debugPrint('[player] $_lastMpvError');
    }
  }

  Future<Map<String, String>> _readDiagnostics() async {
    const properties = [
      'hwdec',
      'hwdec-current',
      'video-format',
      'video-params',
      'vid',
      'width',
      'height',
      'audio-codec-name',
      'video-codec',
    ];
    final out = <String, String>{};
    for (final property in properties) {
      try {
        final value = await (_player.platform as dynamic).getProperty(property);
        out[property] = value?.toString() ?? '';
      } on Object catch (e) {
        out[property] = 'error: $e';
      }
    }
    return out;
  }

  Future<void> _showDiagnostics() async {
    if (_diagLoading) return;
    setState(() => _diagLoading = true);
    final values = await _readDiagnostics();
    if (!mounted) return;
    setState(() => _diagLoading = false);
    final videos = _player.state.tracks.video
        .where((t) => t.id != 'auto' && t.id != 'no')
        .map((t) => '${t.id} · ${t.title ?? ''} ${t.language ?? ''}'.trim())
        .toList();
    final text = <String>[
      'setting hwdec: ${_state.playerHwdec} ($_hwdecValue)',
      for (final e in values.entries) '${e.key}: ${e.value}',
      'video tracks: ${videos.isEmpty ? '(none)' : videos.join(', ')}',
      'selected vid: ${_player.state.track.video.id}',
      'size seen: ${_videoSize.isEmpty ? '(none)' : _videoSize}',
      'last error: ${_lastMpvError ?? _errorDetails ?? _error ?? '(none)'}',
    ].join('\n');
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Playback diagnostics',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy',
                    icon: const Icon(Icons.copy),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: text));
                      Navigator.of(context).pop();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: SingleChildScrollView(
                  child: SelectableText(
                    text,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _applySubtitleDefaults() async {
    try {
      await (_player.platform as dynamic)?.setProperty('sub-visibility', 'yes');
    } catch (e, s) {
      AppLog.caught('show subtitles', e, s);
    }
    await _applySubtitleStyle();
  }

  Future<void> _applySubtitleStyle() async {
    for (final entry in _subtitleStyle.toMpvProperties().entries) {
      try {
        await (_player.platform as dynamic)?.setProperty(entry.key, entry.value);
      } catch (e, s) {
        AppLog.caught('apply subtitle style ${entry.key}', e, s);
      }
    }
    try {
      await (_player.platform as dynamic)
          ?.setProperty('sub-delay', _subtitleDelay.toString());
    } catch (e, s) {
      AppLog.caught('apply subtitle delay', e, s);
    }
  }

  Future<void> _handlePlaybackError(String message) async {
    if (_isLive && isSeekError(message)) {
      if (mounted) {
        setState(() => _statusText = liveCannotSeekMessage);
        Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => _statusText = null);
        });
      }
      return;
    }
    _lastMpvError = message;
    if (!mounted) return;
    if (!_state.playerResilience) {
      setState(() {
        _error = shortPlaybackError(message);
        _errorDetails = _detailsText(message);
      });
      return;
    }
    if (_handlingError) return;
    _handlingError = true;
    try {
      if (_isAudioFilterError(message) && !_audioFilterDisabled) {
        await _handleAudioFilterFailure();
        _handlingError = false;
        return;
      }
      // Retry once with a fresh link from the module: these links expire, and
      // the first URL can be a dead or half-read one (ffurl_read errors).
      if (_retryAttempt < 1) {
        _retryAttempt++;
        final backoff = 2;
        setState(() => _statusText = 'Trying a fresh link... ($_retryAttempt/2)');
        await Future<void>.delayed(Duration(seconds: backoff));
        if (!mounted) return;
        final resume = _isLive
            ? null
            : (_position.inMilliseconds > 5000
                ? _position.inMilliseconds
                : null);
        await _refreshSource();
        if (!mounted) return;
        final target = await _preparePlayback(_source);
        await _player.open(
          Media(
            target.url,
            httpHeaders: target.headers,
            start: resume != null ? Duration(milliseconds: resume) : null,
          ),
          play: true,
        );
        _startVideoWatchdog();
        setState(() => _statusText = null);
        _handlingError = false;
        return;
      }
      // Fall to next source.
      _failedSourceKeys.add(_sourceKey(_source));
      final nextIndex = _nextSourceIndex();
      if (nextIndex != null) {
        // Re-resolve once before giving up? We'll try re-resolve if no next.
        setState(() => _statusText =
            'Trying next quality: ${qualityLabel(_sources[nextIndex], nextIndex)}...');
        await _switchToSource(nextIndex);
        setState(() => _statusText = null);
        _handlingError = false;
        return;
      }
      // Re-resolve sources once.
      await _refreshSource();
      // If new sources appeared, retry first unfailed.
      final ri = _nextSourceIndex();
      if (ri != null) {
        setState(() => _statusText =
            'Trying next quality: ${qualityLabel(_sources[ri], ri)}...');
        await _switchToSource(ri);
        setState(() => _statusText = null);
        _handlingError = false;
        return;
      }
      // All failed.
      _state.markPlaybackHostFailed(_source.url);
      setState(() {
        _error = _isLive
            ? 'Channel is offline, try another'
            : shortPlaybackError(message);
        _errorDetails = _detailsText(message);
        _statusText = null;
      });
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _error = shortPlaybackError(e.toString());
          _errorDetails = _detailsText(e.toString());
        });
      }
    } finally {
      _handlingError = false;
    }
  }

  bool _isAudioFilterError(String m) {
    final l = m.toLowerCase();
    return l.contains('audio filter') ||
        l.contains('filter initialized') ||
        l.contains('could not create audio filter');
  }

  Future<void> _handleAudioFilterFailure() async {
    if (_audioFilterDisabled) return;
    _audioFilterDisabled = true;
    // Keep the equalizer off for the rest of this session and in saved
    // settings so the next launch starts clean.
    _equalizer = EqualizerSettings(
      enabled: false,
      preset: _equalizer.preset,
      bands: _equalizer.bands,
      bassBoost: _equalizer.bassBoost,
    );
    try {
      await (_player.platform as dynamic)?.setProperty('af', '');
    } catch (e, s) {
      AppLog.caught('clear audio filter', e, s);
    }
    try {
      await _state.setSetting('player.equalizer', _equalizer.encode());
    } catch (e, s) {
      AppLog.caught('save equalizer off', e, s);
    }
    if (!mounted) return;
    setState(() {
      _error = null;
      _errorDetails = null;
      _statusText = 'Audio filter disabled; using normal sound.';
    });
    await _reopenCurrent();
    if (mounted) {
      Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _statusText = null);
      });
    }
  }

  String _sourceKey(StreamSource s) => '${s.serverName ?? ''}|${s.url}';

  int? _nextSourceIndex() {
    final keys = _sources.map(_sourceKey).toList(growable: false);
    return nextSourceIndex(_sourceIndex, keys, _failedSourceKeys);
  }

  String _serverKey(StreamSource source) =>
      serverKey(source.serverName ?? '', source.quality);

  void _applyPreferredServerOrder() {
    final preferred = _state.preferredServer(widget.module.moduleId, _itemId);
    if (preferred == null || _sources.isEmpty) return;
    final keys = _sources.map(_serverKey).toList(growable: false);
    final order = preferredSourceOrder(keys, preferred);
    if (order.isEmpty || order.first == 0) {
      _source = _sources.first;
      _sourceIndex = 0;
      return;
    }
    _sources = order.map((i) => _sources[i]).toList(growable: false);
    _source = _sources.first;
    _sourceIndex = 0;
  }

  Future<void> _switchToSource(int index) async {
    _sourceIndex = index;
    _source = _sources[index];
    _retryAttempt = 0;
    _sawVideo = false;
    _firstFrameTimer?.cancel();
    final resume =
        _position.inMilliseconds > 5000 ? _position.inMilliseconds : null;
    final target = await _preparePlayback(_source);
    try {
      await _player.open(
        Media(
          target.url,
          httpHeaders: target.headers,
          start: resume != null ? Duration(milliseconds: resume) : null,
        ),
        play: true,
      );
    } catch (e) {
      rethrow;
    }
    unawaited(_state.setPreferredServer(
      widget.module.moduleId,
      _itemId,
      _serverKey(_source),
    ));
    _startVideoWatchdog();
    unawaited(_player.setVolume(appVolumeToPlayerGain(_appVolume)));
    final prevSubtitleId = (_selectedSubtitle >= 0 &&
            _selectedSubtitle < _subtitleTracks.length)
        ? _subtitleTracks[_selectedSubtitle].id
        : null;
    _failedSubtitleUrls.clear();
    _subtitleTracks
      ..clear()
      ..addAll(_subtitleTracksFor(_source));
    _appendDownloadedSubtitleTracks();
    if (prevSubtitleId != null) {
      final idx =
          _subtitleTracks.indexWhere((t) => t.id == prevSubtitleId);
      if (idx >= 0) {
        _selectedSubtitle = idx;
        try {
          _player.setSubtitleTrack(_subtitleTracks[idx]);
        } catch (e, s) {
          AppLog.caught('keep subtitle track', e, s);
        }
      } else {
        _selectedSubtitle = -1;
        try {
          _player.setSubtitleTrack(SubtitleTrack.no());
        } catch (e, s) {
          AppLog.caught('disable missing subtitle', e, s);
        }
        if (mounted) {
          setState(() => _statusText = 'Subtitle not available in this stream');
          Timer(const Duration(seconds: 2), () {
            if (mounted) setState(() => _statusText = null);
          });
        }
      }
    } else if (_selectedSubtitle >= _subtitleTracks.length) {
      _selectedSubtitle = -1;
    }
  }

  /// Track id -> external audio file path for the sibling dub/original file.
  final Map<String, String> _externalAudio = {};

  /// Track id -> index in [_sources] for a sub/dub source offered as audio.
  final Map<String, int> _sourceAudio = {};

  String _subtitleTitle(SubtitleRef sub) {
    final label = sub.label.trim();
    if (label.isNotEmpty) return label;
    var lang = sub.language.trim();
    if (lang.isEmpty) lang = guessSubtitleLanguage(sub.url);
    return lang == 'und' ? 'Subtitles' : subtitleLanguageName(lang);
  }

  /// Module subtitles plus sidecar files sitting next to a downloaded video.
  static bool _isValidSubtitleUrl(String url) {
    final t = url.trim();
    if (t.isEmpty) return false;
    if (!(t.startsWith('http://') || t.startsWith('https://'))) return false;
    if (t.contains('{') || t.contains('}')) return false;
    if (t != url) return false; // surrounding spaces
    return true;
  }

  /// Turns a relative subtitle path into a full URL, using the stream URL as
  /// the base. Modules often send `/subs/1.vtt` instead of a full URL.
  String _absoluteSubtitleUrl(String url, StreamSource source) {
    final t = url.trim();
    if (t.startsWith('http://') || t.startsWith('https://')) return t;
    if (t.startsWith('//')) return 'https:$t';
    final base = Uri.tryParse(source.url);
    if (base == null || !base.hasScheme) return t;
    if (t.startsWith('/')) return '${base.scheme}://${base.authority}$t';
    return base.resolve(t).toString();
  }

  List<SubtitleTrack> _subtitleTracksFor(StreamSource source) {
    final out = <SubtitleTrack>[];
    final seen = <String>{};
    // A dub source often carries no subtitles of its own. Take them from every
    // source of this episode so switching audio does not remove subtitles.
    final all = _sources.isEmpty ? <StreamSource>[source] : _sources;
    for (final s in all) {
      for (final sub in s.subtitles) {
        final url = _absoluteSubtitleUrl(sub.url, s);
        if (!_isValidSubtitleUrl(url)) {
          // ignore: avoid_print
          debugPrint('[player] skipping invalid subtitle url: ${sub.url}');
          continue;
        }
        if (!seen.add(url)) continue;
        out.add(SubtitleTrack.uri(url, title: _subtitleTitle(sub)));
      }
    }
    if (kPlayerSidecarV2) {
      for (final sub in _sidecarSubtitles(source.url)) {
        if (!seen.add(sub.url)) continue;
        out.add(SubtitleTrack.uri(sub.url, title: _subtitleTitle(sub)));
      }
    }
    return out;
  }

  void _appendDownloadedSubtitleTracks() {
    final seen = _subtitleTracks.map((t) => t.id).toSet();
    for (final d in _downloadedSubtitles) {
      if (!File(d.path).existsSync()) continue;
      if (!seen.add(d.path)) continue;
      _subtitleTracks.add(SubtitleTrack.uri(d.path, title: d.label));
    }
  }

  Future<void> _searchOnlineSubtitles() async {
    final title = _currentItem.title;
    final year = _extractYear(_currentItem);
    final language = OnlineSubtitleService.defaultLanguageCode(
      phoneLanguage: PlatformDispatcher.instance.locale.languageCode,
    );
    final query = OnlineSubtitleQuery(
      title: title,
      year: year,
      season: _currentEpisode?.season,
      episode: _currentEpisode?.number,
      language: language,
      imdbId: _extractId(_currentItem, 'imdb'),
      tmdbId: _extractId(_currentItem, 'tmdb'),
    );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Material(
        type: MaterialType.transparency,
        child: FractionallySizedBox(
          heightFactor: 0.85,
          child: Container(
            decoration: const BoxDecoration(
              color: Color(0xFF1A1B22),
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(16),
                topRight: Radius.circular(16),
              ),
            ),
            child: OnlineSubtitleSearchSheet(
              query: query,
              storageKey: _itemId,
              onLoaded: (file, result) async {
                final track =
                    SubtitleTrack.uri(file.path, title: result.name);
                if (!_subtitleTracks.any((t) => t.id == track.id)) {
                  _subtitleTracks.add(track);
                }
                final idx =
                    _subtitleTracks.indexWhere((t) => t.id == track.id);
                if (idx >= 0) {
                  setState(() => _selectedSubtitle = idx);
                  try {
                    _player.setSubtitleTrack(_subtitleTracks[idx]);
                  } catch (e, s) {
                    AppLog.caught('select downloaded subtitle', e, s);
                  }
                }
                await _state.registerDownloadedSubtitle(
                  _itemId,
                  DownloadedSubtitle(
                    path: file.path,
                    language: result.language,
                    label: result.name,
                  ),
                );
                _downloadedSubtitles = await _state.downloadedSubtitles(_itemId);
                if (mounted) {
                  setState(() => _statusText = 'Subtitle loaded');
                  Timer(const Duration(seconds: 2), () {
                    if (mounted) setState(() => _statusText = null);
                  });
                }
              },
            ),
          ),
        ),
      ),
    );
  }

  int? _extractYear(MediaItem item) {
    final sub = item.subtitle?.trim();
    if (sub != null && sub.isNotEmpty) {
      final y = int.tryParse(sub);
      if (y != null && y > 1900 && y < 2100) return y;
    }
    final payload = item.payload;
    for (final key in const <String>[
      'year',
      'release_year',
      'releaseYear',
      'first_air_date',
    ]) {
      final raw = payload[key]?.toString() ?? '';
      final y = int.tryParse(raw.length >= 4 ? raw.substring(0, 4) : raw);
      if (y != null && y > 1900 && y < 2100) return y;
    }
    return null;
  }

  String? _extractId(MediaItem item, String kind) {
    final payload = item.payload;
    final keys = kind == 'imdb'
        ? const <String>['imdb', 'imdb_id', 'imdbId', 'imdbID']
        : const <String>['tmdb', 'tmdb_id', 'tmdbId', 'tmdbID'];
    for (final key in keys) {
      final v = payload[key]?.toString().trim();
      if (v != null && v.isNotEmpty) return v;
    }
    if (kind == 'imdb' && item.id.startsWith('tt')) {
      return item.id;
    }
    return null;
  }

  static bool _isLocalPath(String url) =>
      url.startsWith('/') || url.startsWith('file://');

  static String _localPath(String url) =>
      url.startsWith('file://') ? Uri.parse(url).toFilePath() : url;

  /// `<video stem>.<lang>.srt` files next to a downloaded episode.
  List<SubtitleRef> _sidecarSubtitles(String url) {
    if (!_isLocalPath(url)) return const <SubtitleRef>[];
    try {
      final file = File(_localPath(url));
      final dir = file.parent;
      if (!dir.existsSync()) return const <SubtitleRef>[];
      final stem = p.basenameWithoutExtension(file.path);
      final out = <SubtitleRef>[];
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final lower = name.toLowerCase();
        final isSub = lower.endsWith('.srt') ||
            lower.endsWith('.vtt') ||
            lower.endsWith('.ass') ||
            lower.endsWith('.ssa');
        if (!isSub) continue;
        if (!name.startsWith(stem)) continue;
        final rest = name.substring(stem.length);
        if (rest.isNotEmpty && !rest.startsWith('.')) continue;
        final lang = guessSubtitleLanguage(name);
        out.add(SubtitleRef(
          url: entity.path,
          language: lang,
          label: subtitleLanguageName(lang),
        ));
      }
      return out;
    } catch (_) {
      return const <SubtitleRef>[];
    }
  }

  /// A downloaded episode's sibling dub/original file, if both were saved.
  List<({String label, String path})> _siblingAudio(String url) {
    if (!kPlayerSiblingAudioV2 || !kPlayerSidecarV2 || !_isLocalPath(url)) {
      return const [];
    }
    try {
      final file = File(_localPath(url));
      final dir = file.parent;
      if (!dir.existsSync()) return const [];
      final stem = p.basenameWithoutExtension(file.path);
      final base = stem.replaceFirst(RegExp(r' · (Dub|Original)$'), '');
      const videoExts = {'.mp4', '.mkv', '.webm', '.m4v', '.mov', '.ts'};
      final out = <({String label, String path})>[];
      for (final entity in dir.listSync()) {
        if (entity is! File || entity.path == file.path) continue;
        final name = p.basenameWithoutExtension(entity.path);
        if (name != base &&
            name != '$base · Dub' &&
            name != '$base · Original') {
          continue;
        }
        if (!videoExts.contains(p.extension(entity.path).toLowerCase())) {
          continue;
        }
        final isDub = name.endsWith(' · Dub');
        out.add((
          label: isDub ? 'English dub' : 'Original (Japanese)',
          path: entity.path,
        ));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// A plugin can offer the same episode in more than one audio language as
  /// separate sources (sub and dub). Name those choices by language.
  String _sourceAudioLabel(StreamSource s) {
    final kind = s.audio.toLowerCase();
    final lang = (s.language ?? '').trim();
    if (kind == 'dub') return 'English dub';
    if (kind == 'sub') {
      return lang.isEmpty
          ? 'Original audio'
          : 'Original audio (${subtitleLanguageName(lang)})';
    }
    final name = (s.serverName ?? '').trim();
    return name.isEmpty ? 'Audio' : name;
  }

  void _refreshAudioTracks(List<AudioTrack> embedded) {
    final selectedId = (_selectedAudio >= 0 &&
            _selectedAudio < _audioTracks.length)
        ? _audioTracks[_selectedAudio].id
        : null;
    _audioTracks
      ..clear()
      ..addAll(embedded);
    _externalAudio.clear();
    _sourceAudio.clear();
    for (final sibling in _siblingAudio(_source.url)) {
      final track = AudioTrack.uri(sibling.path, title: sibling.label);
      _audioTracks.add(track);
      _externalAudio[track.id] = sibling.path;
    }
    // Sub/dub versions arrive as separate sources, not as embedded tracks.
    final hasAudioVariants = _sources.length > 1 &&
        _sources.any((s) => s.audio.isNotEmpty);
    if (hasAudioVariants) {
      final seen = _audioTracks.map((t) => t.id).toSet();
      for (var i = 0; i < _sources.length; i++) {
        final s = _sources[i];
        if (!seen.add(s.url)) continue;
        final track = AudioTrack.uri(s.url, title: _sourceAudioLabel(s));
        _audioTracks.add(track);
        _sourceAudio[track.id] = i;
      }
    }
    if (selectedId != null) {
      final newIndex =
          _audioTracks.indexWhere((t) => t.id == selectedId);
      if (newIndex >= 0) _selectedAudio = newIndex;
    }
    if (_selectedAudio >= _audioTracks.length) _selectedAudio = 0;
    if (selectedId != null &&
        !_audioTracks.any((t) => t.id == selectedId) &&
        mounted) {
      setState(() => _statusText = 'Audio track not available in this stream');
      Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _statusText = null);
      });
    }
  }

  Future<void> _selectAudio(int index) async {
    if (index < 0 || index >= _audioTracks.length) return;
    final track = _audioTracks[index];
    setState(() => _selectedAudio = index);
    final sourceIndex = _sourceAudio[track.id];
    if (sourceIndex != null) {
      // A different audio language is a different stream URL.
      await _switchToSource(sourceIndex);
      return;
    }
    final external = _externalAudio.containsKey(track.id);
    if (!external) {
      try {
        await _player.setAudioTrack(track);
      } catch (e, s) {
        AppLog.caught('select an audio track', e, s);
      }
      return;
    }
    // Switching to the sibling file must not restart the episode.
    final resume = _position;
    try {
      await _player.setAudioTrack(track);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (!_isLive && resume.inMilliseconds > 0) await _player.seek(resume);
    } catch (e, s) {
      AppLog.caught('switch to an external audio file', e, s);
    }
  }

  bool _isSubtitleError(String message) {
    for (final t in _subtitleTracks) {
      final id = t.id;
      if (id.isNotEmpty && message.contains(id)) return true;
    }
    return false;
  }

  void _handleSubtitleError(String message) {
    // ignore: avoid_print
    debugPrint('[player] subtitle failed: $message');
    String? failed;
    for (final t in _subtitleTracks) {
      if (t.id.isNotEmpty && message.contains(t.id)) {
        failed = t.id;
        break;
      }
    }
    if (failed != null && mounted) {
      setState(() => _failedSubtitleUrls.add(failed!));
    }
  }

  Future<String> _torrentPlaybackUrl(StreamSource source) async {
    if (!source.isTorrent) return source.url;
    final session = TorrentSession(
      infoHashHex: source.torrentInfoHash!,
      trackers: source.torrentTrackers.isNotEmpty
          ? source.torrentTrackers
          : List<String>.from(kDefaultTorrentTrackers),
      fileIndexHint: source.torrentFileIndex,
      onStatus: (status) {
        if (!mounted) return;
        setState(() => _statusText = status);
      },
    );
    _torrentSessions.add(session);
    try {
      await session.start();
    } on Object catch (e) {
      final msg = e.toString();
      final plain = msg.toLowerCase().contains('bad state')
          ? 'Could not find peers for this torrent. Try another source.'
          : msg;
      throw StateError(plain);
    }
    await session.waitUntilPlayable();
    if (mounted) setState(() => _statusText = null);
    return session.playbackUrl;
  }

  /// Builds the URL the player should open. Network sources go through the
  /// local proxy so every playlist, key and segment request carries the
  /// module's headers, not only the first URL.
  Future<({String url, Map<String, String> headers})> _preparePlayback(
    StreamSource source,
  ) async {
    final rawUrl = await _torrentPlaybackUrl(source);
    if (source.isTorrent) {
      return (url: rawUrl, headers: const <String, String>{});
    }
    final headers = playbackHeaders(source.headers, rawUrl);
    final path = Uri.tryParse(rawUrl)?.path.toLowerCase() ?? '';
    final isHls = source.isHls || path.endsWith('.m3u8');
    if (headers.isEmpty && !isHls) {
      return (url: rawUrl, headers: headers);
    }
    final proxied = await _proxy.wrap(rawUrl, headers);
    return (url: proxied, headers: const <String, String>{});
  }

  Future<void> _open() async {
    try {
      _sawVideo = false;
      final resume = _isLive
          ? null
          : (widget.initialResumeMs ?? await _state.resumeFor(widget.module.moduleId, _itemId));
      final target = await _preparePlayback(_source);
      final resumeDuration = (resume != null && resume > 5000)
          ? Duration(milliseconds: resume)
          : null;
      await _player.open(
        Media(
          target.url,
          httpHeaders: target.headers,
          start: resumeDuration,
        ),
        play: true,
      );
      if (resumeDuration != null && mounted) {
        setState(() => _statusText = 'Resume from ${_format(resumeDuration)}');
        Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => _statusText = null);
        });
      }
      unawaited(PictureInPicture.setPlaying(true));
      unawaited(_player.setVolume(appVolumeToPlayerGain(_appVolume)));
      _failedLiveChannels.clear();
      _liveDeadCount = 0;
      _liveSkipExhausted = false;
      _startVideoWatchdog();
      _startLiveFirstFrameTimeout();
      _failedSubtitleUrls.clear();
      try {
        _downloadedSubtitles = await _state.downloadedSubtitles(_itemId);
      } catch (_) {
        _downloadedSubtitles = const <DownloadedSubtitle>[];
      }
      _subtitleTracks
        ..clear()
        ..addAll(_subtitleTracksFor(_source));
      _appendDownloadedSubtitleTracks();
      _refreshAudioTracks(_player.state.tracks.audio
          .where((t) => t.id != 'auto' && t.id != 'no')
          .toList(growable: false));
      // Apply readable subtitle defaults.
      _applySubtitleDefaults();
      // Auto-select preferred subtitle for local files: prefer the sidecar
      // whose language matches the user's subtitle language setting.
      if (_subtitleTracks.isNotEmpty) {
        int idx = 0;
        final pref = _state
            .subtitleLangFor(widget.module.moduleId, _itemId)
            .toLowerCase();
        if (pref.isNotEmpty) {
          for (var i = 0; i < _subtitleTracks.length; i++) {
            final t = _subtitleTracks[i];
            final lang = (t.language ?? t.title ?? '').toLowerCase();
            if (lang.contains(pref)) {
              idx = i;
              break;
            }
          }
        } else {
          for (var i = 0; i < _subtitleTracks.length; i++) {
            final t = (_subtitleTracks[i].title ?? '').toLowerCase();
            if (t.contains('english') || t == 'en') {
              idx = i;
              break;
            }
          }
        }
        _selectedSubtitle = idx;
        try {
          _player.setSubtitleTrack(_subtitleTracks[idx]);
        } catch (e, s) {
          AppLog.caught('select a subtitle track', e, s);
        }
      }
    } on Object catch (error) {
      if (!mounted) return;
      unawaited(Telemetry.recordPlaybackFailure(
        context: 'live_channel',
        error: error,
      ));
      if (_isAudioFilterError(error.toString()) && !_audioFilterDisabled) {
        unawaited(_handleAudioFilterFailure());
      } else if (_state.playerResilience) {
        unawaited(_handlePlaybackError(error.toString()));
      } else {
        setState(() {
          _error = _shortPlaybackError(error.toString());
          _errorDetails = _detailsText(error.toString());
        });
      }
      if (_isLive && !isSeekError(error.toString())) {
        unawaited(_handleDeadLiveChannel(error.toString()));
      }
    }
  }

  Future<void> _showQueue() async {
    if (!kPlayerQueueSheet || !mounted) return;
    // A live channel opened without a channel list still gets the full list,
    // so the Q menu is never empty for live TV.
    if (_isLive && _episodes.isEmpty) {
      try {
        final runtime = await _state.runtimeFor(widget.module);
        final channels = await runtime.liveChannels();
        if (!mounted) return;
        if (channels.isNotEmpty) {
          setState(() {
            _episodes = <Episode>[
              for (final c in channels)
                Episode(
                  id: c.id,
                  title: c.title,
                  thumbnail: c.poster,
                  isLive: true,
                ),
            ];
            final index = _episodes.indexWhere((e) => e.id == _currentItem.id);
            _currentEpisodeIndex = index < 0 ? 0 : index;
          });
        }
      } on Object catch (error) {
        debugPrint('player_screen: load live channels: $error');
      }
    }
    final favs = _isLive ? await LiveFavorites.load() : <String>{};
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => PlayerQueueSheet(
        episodes: _episodes,
        currentIndex: _currentEpisodeIndex,
        isLive: _isLive,
        favoriteIds: favs,
        onToggleFavorite: _isLive
            ? (id) async {
                final added = await LiveFavorites.toggle(id);
                if (added) {
                  favs.add(id);
                } else {
                  favs.remove(id);
                }
                // Rebuild the sheet by popping and reopening is simpler; keep state.
              }
            : null,
        onSelected: (i) {
          Navigator.of(context).pop();
          unawaited(_switchEpisode(i));
        },
      ),
    );
  }

  Future<void> _handleDeadLiveChannel(String error) async {
    _failedLiveChannels.add(_currentEpisode?.id ?? _currentItem.id);
    _liveDeadCount++;
    // Never skip when there is only one channel in the list.
    if (_episodes.length <= 1) {
      if (mounted) {
        setState(() {
          _error = 'Channel not responding. Tap to retry.';
          _errorDetails = _detailsText(error);
          _statusText = null;
        });
      }
      return;
    }
    if (_liveDeadCount >= 5) {
      _liveSkipExhausted = true;
      if (mounted) {
        setState(() {
          _error = 'Channel not working. Tap Retry.';
          _errorDetails = _detailsText(error);
          _statusText = null;
        });
      }
      return;
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Channel not working, trying next')),
      );
    }
    if (!_failoverScheduled) {
      _failoverScheduled = true;
      _autoSwitching = true;
      Future<void>.delayed(const Duration(seconds: 2), () {
        _failoverScheduled = false;
        if (!mounted || _error != null) return;
        // Find the next channel that has not already failed.
        int next = -1;
        for (var i = _currentEpisodeIndex + 1; i < _episodes.length; i++) {
          if (!_failedLiveChannels.contains(_episodes[i].id)) {
            next = i;
            break;
          }
        }
        if (next < 0) {
          for (var i = 0; i < _currentEpisodeIndex; i++) {
            if (!_failedLiveChannels.contains(_episodes[i].id)) {
              next = i;
              break;
            }
          }
        }
        if (next >= 0) {
          unawaited(_switchEpisode(next));
        }
      });
    }
  }

  Future<void> _switchEpisode(int newIndex) async {
    if (newIndex < 0 || newIndex >= _episodes.length) return;
    // A manual pick resets the dead-channel counter.
    if (!_autoSwitching) {
      _liveDeadCount = 0;
      _failedLiveChannels.clear();
      _liveSkipExhausted = false;
    }
    _autoSwitching = false;
    unawaited(_saveProgress());
    // M3U live sources have no runtime: open the channel URL directly.
    if (widget.module.moduleId == 'live' &&
        widget.liveStreamUrls != null) {
      final url = widget.liveStreamUrls![_episodes[newIndex].id] ?? '';
      if (url.isEmpty) return;
      final headers = widget.liveStreamHeaders?[_episodes[newIndex].id] ??
          const <String, String>{};
      final type = url.toLowerCase().contains('.m3u8') ? 'hls' : 'auto';
      _sawVideo = false;
      _firstFrameTimer?.cancel();
      _liveFirstFrameTimer?.cancel();
      setState(() => _busy = true);
      try {
        _sources = <StreamSource>[
          StreamSource(url: url, type: type, quality: 'auto', headers: headers),
        ];
        _source = _sources.first;
        _sourceIndex = 0;
        final target = await _preparePlayback(_source);
        await _player.open(
          Media(target.url, httpHeaders: target.headers),
          play: true,
        );
        _startVideoWatchdog();
      _startLiveFirstFrameTimeout();
        unawaited(_player.setVolume(appVolumeToPlayerGain(_appVolume)));
        setState(() {
          _currentEpisode = _episodes[newIndex];
          _currentEpisodeIndex = newIndex;
          _busy = false;
        });
      } on Object {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    final state = _state;
    _sawVideo = false;
    _firstFrameTimer?.cancel();
    setState(() => _busy = true);
    try {
      final runtime = await state.runtimeFor(widget.module);
      final sources =
          await runtime.sources(_currentItem, episode: _episodes[newIndex]);
      if (!mounted || sources.isEmpty) {
        setState(() => _busy = false);
        return;
      }
      _sources = sources;
      _applyPreferredServerOrder();
      StreamSource chosen = _sources.first;
      for (final s in _sources) {
        if (s.serverName != null && s.serverName == _source.serverName) {
          chosen = s;
          break;
        }
      }
      if (chosen == _sources.first) {
        for (final s in _sources) {
          if (s.quality == _source.quality) {
            chosen = s;
            break;
          }
        }
      }
      _source = chosen;
      _sourceIndex = _sources.indexOf(chosen);
      if (_sourceIndex < 0) _sourceIndex = 0;
      _failedSubtitleUrls.clear();
      _subtitleTracks
        ..clear()
        ..addAll(_subtitleTracksFor(chosen));
      final resume = _isLive
          ? null
          : await _state.resumeFor(
              widget.module.moduleId,
              '${_currentItem.id}:${_episodes[newIndex].id}',
            );
      final target = await _preparePlayback(chosen);
      await _player.open(
        Media(
          target.url,
          httpHeaders: target.headers,
          start: resume != null && resume > 5000
              ? Duration(milliseconds: resume)
              : null,
        ),
        play: true,
      );
      _startVideoWatchdog();
      _startLiveFirstFrameTimeout();
      unawaited(_player.setVolume(appVolumeToPlayerGain(_appVolume)));
      setState(() {
        _currentEpisode = _episodes[newIndex];
        _currentEpisodeIndex = newIndex;
        _busy = false;
      });
    } on Object {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _busy = false;

  void _startNextEpisodeCountdown(int nextIndex) {
    _nextCountdownTimer?.cancel();
    _pendingNextIndex = nextIndex;
    _nextCountdown = PlayerGestureDecisions.nextEpisodeCountdownSeconds;
    if (mounted) setState(() {});
    _nextCountdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      _nextCountdown--;
      if (_nextCountdown <= 0) {
        t.cancel();
        final idx = _pendingNextIndex;
        _pendingNextIndex = null;
        _nextCountdown = 0;
        if (mounted) setState(() {});
        if (idx != null) unawaited(_switchEpisode(idx));
      } else {
        if (mounted) setState(() {});
      }
    });
  }

  void _cancelNextEpisode() {
    _nextCountdownTimer?.cancel();
    _pendingNextIndex = null;
    _nextCountdown = 0;
    if (mounted) setState(() {});
  }

  void _playNextNow() {
    _nextCountdownTimer?.cancel();
    final idx = _pendingNextIndex;
    _pendingNextIndex = null;
    _nextCountdown = 0;
    if (mounted) setState(() {});
    if (idx != null) unawaited(_switchEpisode(idx));
  }

  Future<void> _saveProgress() async {
    if (!mounted || _isLive) return;
    if (_position.inMilliseconds < 5000) return;
    await _state.saveProgress(
      widget.module.moduleId,
      _currentItem.id,
      _position.inMilliseconds,
      _duration.inMilliseconds,
      episodeId: _currentEpisode?.id,
      title: _currentEpisode == null
          ? _currentItem.title
          : '${_currentItem.title} - ${_currentEpisode!.title}',
      subtitle: _currentEpisode?.label,
      poster: _currentItem.poster,
      thumbUrl: _currentEpisode?.thumbnail ?? _currentItem.poster,
      audioLang: _audioTracks.isNotEmpty && _selectedAudio < _audioTracks.length
          ? (_audioTracks[_selectedAudio].language ??
              _audioTracks[_selectedAudio].title)
          : null,
      subtitleLang: _subtitleTracks.isNotEmpty &&
              _selectedSubtitle >= 0 &&
              _selectedSubtitle < _subtitleTracks.length
          ? (_subtitleTracks[_selectedSubtitle].language ??
              _subtitleTracks[_selectedSubtitle].title)
          : null,
      payload: jsonEncode(_currentItem.toJson()),
      episodeJson: _currentEpisode == null
          ? null
          : jsonEncode(_currentEpisode!.toJson()),
      season: _currentEpisode?.season,
      episodeNumber: _currentEpisode?.number,
      lastQuality: _source.quality,
      completed: _duration.inMilliseconds > 0 &&
          _position.inMilliseconds >= (_duration.inMilliseconds * 0.95).round(),
    );
  }

  Future<void> _refreshSource() async {
    try {
      final sources = await _state.resolveStreams(
        widget.module,
        _currentItem,
        _currentEpisode,
        refresh: true,
      );
      if (sources.isEmpty) return;
      final currentQuality = _source.quality;
      StreamSource chosen = sources.first;
      for (final s in sources) {
        if (s.quality == currentQuality) {
          chosen = s;
          break;
        }
      }
      if (mounted) setState(() => _source = chosen);
    } on Object {
      // Keep the current source; playback will surface the original error.
    }
  }

  String _shortPlaybackError(String raw) => shortPlaybackError(raw);

  Future<void> _openPhoneVolume() async {
    try {
      final v = await VolumeController.instance.getVolume();
      VolumeController.instance.showSystemUI = true;
      await VolumeController.instance.setVolume(v);
      VolumeController.instance.showSystemUI = false;
    } catch (e, s) {
      AppLog.caught('open phone volume', e, s);
    }
  }

  Future<void> _applyEqualizer() async {
    _audioFilterDisabled = false;
    try {
      await (_player.platform as dynamic)
          ?.setProperty('af', _equalizer.toAudioFilter());
    } catch (e, s) {
      AppLog.caught('apply equalizer', e, s);
    }
    await _state.setSetting('player.equalizer', _equalizer.encode());
  }

  void _startSleepTimer(int minutes) {
    _cancelSleepTimer();
    _sleepTimerMinutes = minutes;
    if (minutes == 0) {
      // End of this episode: no fixed wake time.
      _sleepTimerEnd = null;
    } else {
      _sleepTimerEnd = SleepTimer.wakeAt(DateTime.now(),
          SleepTimer.durationForMinutes(minutes));
      _sleepTimerTicker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        if (_sleepTimerEnd != null &&
            DateTime.now().isAfter(_sleepTimerEnd!)) {
          unawaited(_finishSleepTimer());
        } else {
          setState(() {});
        }
      });
    }
    setState(() {});
  }

  void _cancelSleepTimer() {
    _sleepTimerTicker?.cancel();
    _sleepTimerTicker = null;
    _sleepTimerMinutes = null;
    _sleepTimerEnd = null;
    if (mounted) setState(() {});
  }

  Future<void> _finishSleepTimer() async {
    _cancelSleepTimer();
    try {
      await _player.pause();
    } catch (e, s) {
      AppLog.caught('sleep timer pause', e, s);
    }
    if (mounted) {
      setState(() => _statusText = 'Sleep timer ended');
      Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _statusText = null);
      });
    }
  }

  Future<void> _toggleAudioOnly() async {
    _audioOnly = !_audioOnly;
    if (_audioOnly) {
      try {
        FlutterForegroundTask.init(
          androidNotificationOptions: AndroidNotificationOptions(
            channelId: 'vesper_audio',
            channelName: 'Vesper audio',
            channelDescription: 'Audio playback',
            channelImportance: NotificationChannelImportance.LOW,
            priority: NotificationPriority.LOW,
          ),
          iosNotificationOptions: const IOSNotificationOptions(),
          foregroundTaskOptions: ForegroundTaskOptions(
            eventAction: ForegroundTaskEventAction.repeat(5000),
            autoRunOnBoot: false,
            autoRunOnMyPackageReplaced: false,
            allowWakeLock: true,
            allowWifiLock: false,
          ),
        );
        FlutterForegroundTask.addTaskDataCallback(_onAudioOnlyData);
        await FlutterForegroundTask.startService(
          notificationTitle: _titleText,
          notificationText: 'Playing audio',
          notificationButtons: [
            const NotificationButton(id: 'playpause', text: 'Play/Pause'),
          ],
          callback: vesperAudioOnlyTaskCallback,
        );
      } catch (e, s) {
        AppLog.caught('start audio-only service', e, s);
      }
    } else {
      try {
        FlutterForegroundTask.removeTaskDataCallback(_onAudioOnlyData);
        await FlutterForegroundTask.stopService();
      } catch (e, s) {
        AppLog.caught('stop audio-only service', e, s);
      }
    }
    if (mounted) setState(() {});
  }

  void _onAudioOnlyData(Object data) {
    if (data == 'toggle') {
      if (_player.state.playing) {
        unawaited(_player.pause());
      } else {
        unawaited(_player.play());
      }
    }
  }

  Future<void> _showOptionsSheet() async {
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        return StreamBuilder<Tracks>(
          stream: _player.stream.tracks,
          builder: (ctx, _) {
            final sizes = <int, int?>{};
            final probe = StreamSizeProbe();
            var started = false;
            return StatefulBuilder(
              builder: (ctx, setSheetState) {
            if (!started) {
              started = true;
              for (var i = 0; i < _sources.length; i++) {
                probe.probe(_sources[i]).then((value) {
                  if (mounted) {
                    setSheetState(() => sizes[i] = value);
                  }
                });
              }
            }
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Options',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Text('Quality',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      for (var i = 0; i < _sources.length; i++)
                        ListTile(
                          dense: true,
                          leading: Icon(
                            i == _sourceIndex
                                ? Icons.check_circle
                                : Icons.circle_outlined,
                            color: i == _sourceIndex
                                ? Colors.blueAccent
                                : null,
                          ),
                          title: Text(
                            '${qualityLabel(_sources[i], i)}'
                            '${_serverKey(_sources[i]) == _state.preferredServer(widget.module.moduleId, _itemId) ? '  ·  Last good' : ''}',
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                streamName(_sources[i]),
                                style: const TextStyle(fontSize: 10, color: Colors.white54),
                              ),
                              Text(
                                sizes.containsKey(i)
                                    ? (sizes[i] == null ? 'Size unknown' : sizeLabel(sizes[i]))
                                    : 'checking size…',
                                style: const TextStyle(fontSize: 10, color: Colors.white54),
                              ),
                            ],
                          ),
                          onTap: () {
                            Navigator.of(ctx).pop();
                            unawaited(_switchToSource(i));
                          },
                        ),
                      const SizedBox(height: 8),
                      const Text('Video fit',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final entry in {
                            'Fit': BoxFit.contain,
                            'Fill': BoxFit.fill,
                            'Zoom': BoxFit.cover,
                          }.entries)
                            ChoiceChip(
                              label: Text(entry.key),
                              selected: _fit == entry.value,
                              onSelected: (_) {
                                setState(() => _fit = entry.value);
                                setSheetState(() {});
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text('Speed',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 8,
                        children: [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
                            .map((v) {
                          final current = _player.state.rate;
                          return ChoiceChip(
                            label: Text('${v}x'),
                            selected: (v - current).abs() < 0.01,
                            onSelected: (_) {
                              unawaited(_player.setRate(v));
                              setSheetState(() {});
                            },
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 8),
                      const Text('Audio',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      if (_audioTracks.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            'No audio tracks in this stream',
                            style: TextStyle(color: Colors.white70),
                          ),
                        ),
                      for (var i = 0; i < _audioTracks.length; i++)
                        ListTile(
                          dense: true,
                          title: Text(
                            _audioTracks[i].language ??
                                _audioTracks[i].title ??
                                'Audio ${i + 1}',
                          ),
                          trailing: _selectedAudio == i
                              ? const Icon(Icons.check,
                                  color: Colors.blueAccent)
                              : null,
                          onTap: () {
                            unawaited(_selectAudio(i));
                            setSheetState(() {});
                          },
                        ),
                      const SizedBox(height: 8),
                      const Text('Subtitles',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      ListTile(
                        dense: true,
                        title: const Text('Off'),
                        trailing: _selectedSubtitle == -1
                            ? const Icon(Icons.check,
                                color: Colors.blueAccent)
                            : null,
                        onTap: () {
                          setState(() => _selectedSubtitle = -1);
                          _player.setSubtitleTrack(SubtitleTrack.no());
                          setSheetState(() {});
                        },
                      ),
                      if (_subtitleTracks.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            'No subtitle tracks in this stream',
                            style: TextStyle(color: Colors.white70),
                          ),
                        ),
                      for (var i = 0; i < _subtitleTracks.length; i++)
                        ListTile(
                          dense: true,
                          title: Text(
                            _subtitleTracks[i].title ??
                                'Subtitle ${i + 1}',
                          ),
                          trailing: _selectedSubtitle == i
                              ? const Icon(Icons.check,
                                  color: Colors.blueAccent)
                              : null,
                          onTap: () {
                            setState(() => _selectedSubtitle = i);
                            _player.setSubtitleTrack(_subtitleTracks[i]);
                            setSheetState(() {});
                          },
                        ),
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.add),
                        title: const Text('Load subtitle file…'),
                        onTap: () async {
                          // reuse file picker
                          // ignore: avoid_dynamic_calls
                          try {
                            final result = await FilePicker.pickFiles();
                            if (result.isEmpty) return;
                            final path = result.single.path;
                            if (path == null) return;
                            final track = SubtitleTrack.uri(
                              path,
                              title: path.split('/').last,
                            );
                            _subtitleTracks.add(track);
                            final idx = _subtitleTracks.length - 1;
                            setState(() => _selectedSubtitle = idx);
                            _player.setSubtitleTrack(track);
                            setSheetState(() {});
                          } catch (e) {
                            // ignore
                          }
                        },
                      ),
                      const SizedBox(height: 8),
                      const Text('App volume',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Slider(
                        value: _appVolume.clamp(0.0, 200.0),
                        min: 0,
                        max: 200,
                        divisions: 40,
                        label: formatAppVolume(_appVolume),
                        activeColor: _appVolume > 100
                            ? Colors.orangeAccent
                            : null,
                        onChanged: (v) {
                          setState(() => _appVolume = v);
                          unawaited(
                              _player.setVolume(appVolumeToPlayerGain(v)));
                          setSheetState(() {});
                        },
                        onChangeEnd: (v) {
                          unawaited(
                              _state.setSetting('player.appVolume', '$v'));
                        },
                      ),
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.volume_up),
                        title: const Text('Phone volume'),
                        subtitle: const Text(
                            'Open the phone volume control'),
                        onTap: () => unawaited(_openPhoneVolume()),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => PictureInPicture.enter(),
                              icon: const Icon(Icons.picture_in_picture_alt),
                              label: const Text('Picture in Picture'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text('Equalizer',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      SwitchListTile(
                        dense: true,
                        title: const Text('Equalizer on'),
                        value: _equalizer.enabled,
                        onChanged: (v) {
                          setState(() => _equalizer = EqualizerSettings(
                                enabled: v,
                                preset: _equalizer.preset,
                                bands: _equalizer.bands,
                                bassBoost: _equalizer.bassBoost,
                              ));
                          unawaited(_applyEqualizer());
                          setSheetState(() {});
                        },
                      ),
                      Wrap(
                        spacing: 8,
                        children: EqualizerSettings.presets.map((preset) {
                          return ChoiceChip(
                            label: Text(preset),
                            selected: _equalizer.preset == preset,
                            onSelected: (_) {
                              final bands = EqualizerSettings.presetBands[preset] ??
                                  _equalizer.bands;
                              setState(() => _equalizer = EqualizerSettings(
                                    enabled: _equalizer.enabled,
                                    preset: preset,
                                    bands: List<double>.from(bands),
                                    bassBoost: _equalizer.bassBoost,
                                  ));
                              unawaited(_applyEqualizer());
                              setSheetState(() {});
                            },
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 4),
                      Text('Bass boost: ${_equalizer.bassBoost.toStringAsFixed(0)}'),
                      Slider(
                        value: _equalizer.bassBoost.clamp(0.0, 10.0),
                        min: 0,
                        max: 10,
                        divisions: 10,
                        onChanged: (v) {
                          setState(() => _equalizer = EqualizerSettings(
                                enabled: _equalizer.enabled,
                                preset: _equalizer.preset,
                                bands: _equalizer.bands,
                                bassBoost: v,
                              ));
                          unawaited(_applyEqualizer());
                          setSheetState(() {});
                        },
                      ),
                      const SizedBox(height: 8),
                      const Text('Sleep timer',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 8,
                        children: SleepTimer.options.map((m) {
                          final label = m == 0 ? 'End of episode' : '$m min';
                          final selected = _sleepTimerMinutes == m;
                          return ChoiceChip(
                            label: Text(label),
                            selected: selected,
                            onSelected: (_) {
                              if (selected) {
                                _cancelSleepTimer();
                              } else {
                                _startSleepTimer(m);
                              }
                              setSheetState(() {});
                            },
                          );
                        }).toList(),
                      ),
                      if (_sleepTimerMinutes != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Text(
                                _sleepTimerEnd == null
                                    ? 'Ends with this episode'
                                    : 'Time left: ${SleepTimer.formatRemaining(SleepTimer.remaining(DateTime.now(), _sleepTimerEnd!))}',
                              ),
                              const Spacer(),
                              TextButton(
                                onPressed: () {
                                  _cancelSleepTimer();
                                  setSheetState(() {});
                                },
                                child: const Text('Cancel'),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 8),
                      const Text('Subtitle style',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 8,
                        children: SubtitleStyle.sizeLabels
                            .asMap()
                            .entries
                            .map((e) => ChoiceChip(
                                  label: Text(e.value),
                                  selected: _subtitleStyle.sizeIndex == e.key,
                                  onSelected: (_) {
                                    setState(() => _subtitleStyle = SubtitleStyle(
                                          sizeIndex: e.key,
                                          colorIndex: _subtitleStyle.colorIndex,
                                          background: _subtitleStyle.background,
                                          positionIndex:
                                              _subtitleStyle.positionIndex,
                                        ));
                                    unawaited(_applySubtitleStyle());
                                    unawaited(_state.setSetting(
                                        'player.subtitleStyle',
                                        _subtitleStyle.encode()));
                                    setSheetState(() {});
                                  },
                                ))
                            .toList(),
                      ),
                      Wrap(
                        spacing: 8,
                        children: SubtitleStyle.colorLabels
                            .asMap()
                            .entries
                            .map((e) => ChoiceChip(
                                  label: Text(e.value),
                                  selected: _subtitleStyle.colorIndex == e.key,
                                  onSelected: (_) {
                                    setState(() => _subtitleStyle = SubtitleStyle(
                                          sizeIndex: _subtitleStyle.sizeIndex,
                                          colorIndex: e.key,
                                          background: _subtitleStyle.background,
                                          positionIndex:
                                              _subtitleStyle.positionIndex,
                                        ));
                                    unawaited(_applySubtitleStyle());
                                    unawaited(_state.setSetting(
                                        'player.subtitleStyle',
                                        _subtitleStyle.encode()));
                                    setSheetState(() {});
                                  },
                                ))
                            .toList(),
                      ),
                      SwitchListTile(
                        dense: true,
                        title: const Text('Background box'),
                        value: _subtitleStyle.background,
                        onChanged: (v) {
                          setState(() => _subtitleStyle = SubtitleStyle(
                                sizeIndex: _subtitleStyle.sizeIndex,
                                colorIndex: _subtitleStyle.colorIndex,
                                background: v,
                                positionIndex: _subtitleStyle.positionIndex,
                              ));
                          unawaited(_applySubtitleStyle());
                          unawaited(_state.setSetting(
                              'player.subtitleStyle', _subtitleStyle.encode()));
                          setSheetState(() {});
                        },
                      ),
                      const SizedBox(height: 4),
                      const Text('Subtitle position'),
                      Wrap(
                        spacing: 8,
                        children: SubtitleStyle.positionLabels
                            .asMap()
                            .entries
                            .map((e) => ChoiceChip(
                                  label: Text(e.value),
                                  selected: _subtitleStyle.positionIndex == e.key,
                                  onSelected: (_) {
                                    setState(() => _subtitleStyle = SubtitleStyle(
                                          sizeIndex: _subtitleStyle.sizeIndex,
                                          colorIndex: _subtitleStyle.colorIndex,
                                          background: _subtitleStyle.background,
                                          positionIndex: e.key,
                                        ));
                                    unawaited(_applySubtitleStyle());
                                    unawaited(_state.setSetting(
                                        'player.subtitleStyle',
                                        _subtitleStyle.encode()));
                                    setSheetState(() {});
                                  },
                                ))
                            .toList(),
                      ),
                      const SizedBox(height: 8),
                      const Text('Subtitle delay',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Text('Current: ${_subtitleDelay.toStringAsFixed(1)} s'),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final d in [-1.0, -0.5, 0.5, 1.0])
                            ActionChip(
                              label: Text(d > 0 ? '+${d}s' : '${d}s'),
                              onPressed: () {
                                setState(() => _subtitleDelay =
                                    clampSubtitleDelay(_subtitleDelay + d));
                                unawaited(_applySubtitleStyle());
                                unawaited(_state.setSetting(
                                    'player.subtitleDelay',
                                    _subtitleDelay.toString()));
                                setSheetState(() {});
                              },
                            ),
                          ActionChip(
                            label: const Text('Reset'),
                            onPressed: () {
                              setState(() => _subtitleDelay = 0);
                              unawaited(_applySubtitleStyle());
                              unawaited(_state.setSetting(
                                  'player.subtitleDelay', '0'));
                              setSheetState(() {});
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text('A-B repeat',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () {
                                setState(() => _abRepeat = ABRepeat(
                                      pointA: _position,
                                      pointB: _abRepeat.pointB,
                                    ));
                                setSheetState(() {});
                              },
                              child: Text(
                                _abRepeat.pointA == null
                                    ? 'Set A'
                                    : 'A: ${_abRepeat.pointA!.inSeconds}s',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () {
                                setState(() => _abRepeat = ABRepeat(
                                      pointA: _abRepeat.pointA,
                                      pointB: _position,
                                    ));
                                setSheetState(() {});
                              },
                              child: Text(
                                _abRepeat.pointB == null
                                    ? 'Set B'
                                    : 'B: ${_abRepeat.pointB!.inSeconds}s',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            onPressed: () {
                              setState(() => _abRepeat = const ABRepeat());
                              setSheetState(() {});
                            },
                            icon: const Icon(Icons.clear),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        dense: true,
                        title: const Text('Play audio only (screen off)'),
                        value: _audioOnly,
                        onChanged: (_) => unawaited(_toggleAudioOnly()),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  },
);
  }

  Future<void> _showSourcePicker() async {
    if (!mounted) return;
    final remaining = <int>[];
    for (var i = 0; i < _sources.length; i++) {
      remaining.add(i);
    }
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        return SafeArea(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: remaining.length,
            itemBuilder: (ctx, idx) {
              final i = remaining[idx];
              final s = _sources[i];
              final failed = _failedSourceKeys.contains(_sourceKey(s));
              return ListTile(
                leading: Icon(
                  failed ? Icons.error_outline : Icons.play_circle_outline,
                  color: failed ? Colors.redAccent : null,
                ),
                title: Text('${s.serverName ?? s.quality}  ·  ${s.quality}'),
                subtitle: Text(s.isHls ? 'HLS stream' : 'Direct file'),
                trailing: failed
                    ? const Text('failed',
                        style: TextStyle(color: Colors.redAccent))
                    : null,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_switchToSource(i));
                  setState(() {
                    _error = null;
                    _errorDetails = null;
                  });
                },
              );
            },
          ),
        );
      },
    );
  }

  String _detailsText(String message) {
    final masked = _source.headers.map((k, v) {
      final low = k.toLowerCase();
      final val = (low.contains('key') ||
              low.contains('token') ||
              low.contains('auth') ||
              low.contains('cookie'))
          ? '***'
          : v;
      return MapEntry(k, val);
    });
    return '${_source.url}\n\nHeaders: ${masked.entries.map((e) => '${e.key}: ${e.value}').join(', ')}\n\n$message';
  }

  Future<void> _download() async {
    final key = _itemId.contains(':')
        ? '${widget.module.moduleId}:$_itemId'
        : '${widget.module.moduleId}:$_itemId';
    final existing = _state.downloadList.where((e) => e.key == key).toList();
    if (existing.isNotEmpty) {
      final e = existing.first;
      if (!mounted) return;
      final msg = e.status == 'done'
          ? 'Already downloaded'
          : 'Already in your downloads';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          action: SnackBarAction(
            label: 'View',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                    builder: (_) => const DownloadsScreen()),
              );
            },
          ),
        ),
      );
      return;
    }
    if (!await _state.ensureDownloadLocation(context)) return;
    if (!mounted) return;
    try {
      await _state.queueDownload(
        moduleId: widget.module.moduleId,
        itemId: _itemId,
        title: _currentEpisode == null
            ? _currentItem.title
            : '${_currentItem.title} - ${_currentEpisode!.title}',
        source: _source,
        poster: _currentItem.poster,
        payload: jsonEncode(_currentItem.toJson()),
      );
      if (!mounted) return;
      showSnack(context, 'Queued for download.');
    } on Object catch (error) {
      if (!mounted) return;
      showSnack(context, error.toString());
    }
  }

  void _skipIntro() {
    if (_isLive) return;
    final pos = _position + Duration(seconds: _skipIntroSeconds);
    unawaited(_player.seek(pos));
  }

  Future<void> _setAutoplay(bool value) async {
    setState(() => _autoplayNext = value);
    try {
      await context
          .read<AppState>()
          .setSetting('player.autoplayNext', value ? '1' : '0');
    } catch (e, s) {
      AppLog.caught('save autoplayNext', e, s);
    }
  }

  void _onZoomChanged() {
    final scale = _zoomController.value.getMaxScaleOnAxis();
    final now = scale > 1.05;
    if (now != _zoomed && mounted) setState(() => _zoomed = now);
  }

  Future<void> _restoreSystemUi() async {
    // Leaving the player must hand orientation and system UI back to the app,
    // whether the exit came from Back, system back or Navigator.pop. Portrait
    // follows the phone's own auto-rotate setting (not a hard lock).
    await setHomePortraitAuto();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
          SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
      return;
    }
    // The system can kill a backgrounded app without ever calling dispose.
    // Save the position now, while the player still has it, so the resume
    // point does not lose the last few seconds.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(_saveProgress());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _nextCountdownTimer?.cancel();
    _saveTimer?.cancel();
    _firstFrameTimer?.cancel();
    _liveFirstFrameTimer?.cancel();
    unawaited(PictureInPicture.setPlaying(false));
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    // dispose cannot await. _saveProgress reads the position before its first
    // await, so the values are captured here and the write completes in the
    // running isolate. The lifecycle save above covers an app kill.
    unawaited(_saveProgress());
    for (final s in _torrentSessions) {
      s.dispose();
    }
    _torrentSessions.clear();
    unawaited(_proxy.close());
    _player.dispose();
    unawaited(WakelockPlus.disable());
    _zoomController.dispose();
    unawaited(_restoreSystemUi());
    try {
      unawaited(ScreenBrightness().resetApplicationScreenBrightness());
    } catch (e, s) {
      AppLog.caught('reset screen brightness', e, s);
    }
    super.dispose();
  }

  /// Portrait fallback: the video sits in its real aspect ratio at the top
  /// instead of being a thin band in the middle of a black screen.
  Widget _videoBox(Widget child) {
    if (!kPlayerOrientationV2) return child;
    if (MediaQuery.of(context).orientation != Orientation.portrait) {
      return child;
    }
    return Align(
      alignment: Alignment.topCenter,
      child: AspectRatio(
        aspectRatio: _videoAspect.clamp(1.0, 2.4),
        child: child,
      ),
    );
  }

  /// Controls shown under the video when the phone is held upright.
  Widget _buildPortraitPanel() {
    final duration = _duration.inMilliseconds;
    return ColoredBox(
      color: Colors.black,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              _titleText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
            const SizedBox(height: 12),
            if (!_isLive)
              Row(
                children: [
                  Text(_format(_position),
                      style:
                          const TextStyle(color: Colors.white54, fontSize: 11)),
                  Expanded(
                    child: Slider(
                      value: duration <= 0
                          ? 0
                          : (_position.inMilliseconds / duration).clamp(0.0, 1.0),
                      onChanged: (v) => setState(() => _position =
                          Duration(milliseconds: (v * duration).round())),
                      onChangeEnd: (v) => unawaited(
                        _player
                            .seek(Duration(milliseconds: (v * duration).round())),
                      ),
                    ),
                  ),
                  Text(_format(_duration),
                      style:
                          const TextStyle(color: Colors.white54, fontSize: 11)),
                ],
              ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                StreamBuilder<bool>(
                  stream: _player.stream.playing,
                  initialData: _player.state.playing,
                  builder: (context, snap) {
                    final playing = snap.data ?? _player.state.playing;
                    return IconButton(
                      iconSize: 44,
                      tooltip: playing ? 'Pause' : 'Play',
                      icon: Icon(
                        playing ? Icons.pause : Icons.play_arrow,
                        color: Colors.white,
                      ),
                      onPressed: () =>
                          playing ? _player.pause() : _player.play(),
                    );
                  },
                ),
                if (_skipIntroSeconds > 0)
                  IconButton(
                    icon: const Icon(Icons.fast_forward, color: Colors.white),
                    tooltip: 'Skip intro (${_skipIntroSeconds}s)',
                    onPressed: _skipIntro,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'Rotate the phone or turn on Auto-rotate for fullscreen.',
              style: TextStyle(color: Colors.white38, fontSize: 11),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!kNewPlayerScreen) {
      return _buildLegacy();
    }
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) unawaited(_restoreSystemUi());
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            Positioned.fill(
              child: _videoBox(InteractiveViewer(
                transformationController: _zoomController,
                minScale: 1.0,
                maxScale: 3.0,
                panEnabled: true,
                scaleEnabled: true,
                child: Video(
                controller: _controller,
                fit: _fit,
                controls: (vs) => SynthetiqControls(
                  videoState: vs,
                  player: _player,
                  title: _currentItem.title,
                  infoLine: _sourceInfoLine,
                  episodeLabel: _currentEpisode?.label,
                  onBack: () => Navigator.of(context).maybePop(),
                  onDownload: _download,
                  episodes: _episodes,
                  episodeIndex: _currentEpisodeIndex,
                  onEpisodeChange: (i) => unawaited(_switchEpisode(i)),
                  onQueueTap: _showQueue,
                  onOptionsTap: _showOptionsSheet,
                  initialVolume: _appVolume,
                  onVolumeChanged: (v) {
                    setState(() => _appVolume = v);
                    unawaited(_state.setSetting('player.appVolume', '$v'));
                  },
                  subtitleTracks: _subtitleTracks,
                  failedSubtitleUrls: _failedSubtitleUrls,
                  selectedSubtitle: _selectedSubtitle,
                  onSubtitleSelect: (i) {
                    setState(() => _selectedSubtitle = i);
                    if (i < 0) {
                      _player.setSubtitleTrack(SubtitleTrack.no());
                    } else if (i < _subtitleTracks.length) {
                      _player.setSubtitleTrack(_subtitleTracks[i]);
                    }
                  },
                  audioTracks: _audioTracks,
                  selectedAudio: _selectedAudio,
                  onAudioSelect: (i) => unawaited(_selectAudio(i)),
                  locked: _locked,
                  onLockChanged: (v) => setState(() => _locked = v),
                  onAspectRatioTap: () {
                    setState(() {
                      _fitIndex = (_fitIndex + 1) % _fits.length;
                      _fit = _fits[_fitIndex];
                    });
                  },
                  onSubtitleTap: () {},
                  onSearchOnlineSubtitles: _searchOnlineSubtitles,
                  playerTrackSheet: !_isLive && _state.playerTrackSheet,
                  isLive: _isLive,
                  onSkipIntro: _skipIntro,
                  skipIntroSeconds: _skipIntroSeconds,
                  onTitleLongPress: () => unawaited(_showDiagnostics()),
                  autoplayNext: _autoplayNext,
                  onAutoplayChanged: (v) => unawaited(_setAutoplay(v)),
                  holdSpeed: _state.playerHoldSpeed,
                ),
              ),
              )),
            ),
            if (kPlayerOrientationV2 &&
                MediaQuery.of(context).orientation == Orientation.portrait)
              Positioned(
                top: MediaQuery.of(context).size.width /
                    _videoAspect.clamp(1.0, 2.4),
                left: 0,
                right: 0,
                bottom: 0,
                child: _buildPortraitPanel(),
              ),
            if (_error != null)
              Positioned.fill(
                child: Center(
                  child: Card(
                    color: const Color(0xFF1A1B22),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!,
                              style: const TextStyle(color: Colors.redAccent),
                              textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 4,
                            children: [
                              TextButton(
                                onPressed: () {
                                  setState(() {
                                    _error = null;
                                    _errorDetails = null;
                                  });
                                  _retryAttempt = 0;
                                  unawaited(_refreshSource());
                                  unawaited(_open());
                                },
                                child: const Text('Retry'),
                              ),
                              TextButton(
                                onPressed: _showSourcePicker,
                                child: const Text('Try another source'),
                              ),
                              if (_isLive && kPlayerQueueSheet)
                                TextButton(
                                  onPressed: _showQueue,
                                  child: const Text('Try another channel'),
                                ),
                              TextButton(
                                onPressed: () {
                                  showModalBottomSheet<void>(
                                    context: context,
                                    showDragHandle: true,
                                    isScrollControlled: true,
                                    builder: (context) => SafeArea(
                                      child: Padding(
                                        padding: const EdgeInsets.all(16),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            const Text(
                                              'Playback details',
                                              style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            const SizedBox(height: 8),
                                            SelectableText(
                                              _errorDetails ?? _source.url,
                                              style: const TextStyle(
                                                fontFamily: 'monospace',
                                                fontSize: 11,
                                              ),
                                            ),
                                            const SizedBox(height: 12),
                                            FilledButton.icon(
                                              onPressed: () {
                                                Clipboard.setData(
                                                  ClipboardData(
                                                    text: _errorDetails ??
                                                        _source.url,
                                                  ),
                                                );
                                                Navigator.of(context).pop();
                                              },
                                              icon: const Icon(Icons.copy),
                                              label: const Text('Copy'),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                                child: const Text('View details'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (_statusText != null)
              Positioned(
                top: 24,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    color: Colors.black54,
                    child: Text(
                      _statusText!,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            if (_buffering && _error == null)
              const Positioned.fill(
                child: Center(
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: Colors.white70,
                    ),
                  ),
                ),
              ),
            if (_buffering && _error == null)
              const Positioned(
                bottom: 80,
                left: 0,
                right: 0,
                child: Center(
                  child: Text(
                    'Buffering...',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              ),
            if (_pendingNextIndex != null)
              Positioned(
                left: 16,
                right: 16,
                bottom: 96,
                child: Center(
                  child: Card(
                    color: const Color(0xFF1A1B22),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Next episode in $_nextCountdown...',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _pendingNextIndex! < _episodes.length
                                ? _episodes[_pendingNextIndex!].label
                                : '',
                            style: const TextStyle(color: Colors.white70),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextButton(
                                onPressed: _cancelNextEpisode,
                                child: const Text('Cancel'),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: _playNextNow,
                                child: const Text('Play now'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (_zoomed)
              Positioned(
                top: 56,
                right: 12,
                child: IconButton(
                  icon: const Icon(Icons.zoom_out_map, color: Colors.white),
                  tooltip: 'Reset zoom',
                  onPressed: () =>
                      _zoomController.value = Matrix4.identity(),
                ),
              ),
            if (_busy)
              const Positioned.fill(
                child: ColoredBox(
                  color: Colors.black54,
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLegacy() {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(_titleText, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
              tooltip: 'Download',
              icon: const Icon(Icons.download_outlined),
              onPressed: _download),
          IconButton(
              tooltip: 'Picture in Picture',
              icon: const Icon(Icons.picture_in_picture_alt),
              onPressed: () => PictureInPicture.enter()),
        ],
      ),
      body: Column(
        children: [
          Expanded(
              child: Video(
                  controller: _controller, controls: MaterialVideoControls)),
          if (_error != null)
            Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_error!,
                        style: const TextStyle(
                            color: Colors.redAccent, fontSize: 12)),
                    if (_isLive && _liveSkipExhausted) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          FilledButton(
                            onPressed: () {
                              setState(() {
                                _liveDeadCount = 0;
                                _failedLiveChannels.clear();
                                _liveSkipExhausted = false;
                                _error = null;
                                _errorDetails = null;
                              });
                              unawaited(_reopenCurrent());
                            },
                            child: const Text('Retry'),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: () {
                              int next = -1;
                              for (var i = _currentEpisodeIndex + 1;
                                  i < _episodes.length;
                                  i++) {
                                if (!_failedLiveChannels
                                    .contains(_episodes[i].id)) {
                                  next = i;
                                  break;
                                }
                              }
                              if (next < 0) {
                                for (var i = 0;
                                    i < _currentEpisodeIndex;
                                    i++) {
                                  if (!_failedLiveChannels
                                      .contains(_episodes[i].id)) {
                                    next = i;
                                    break;
                                  }
                                }
                              }
                              if (next >= 0) {
                                unawaited(_switchEpisode(next));
                              }
                            },
                            child: const Text('Next channel'),
                          ),
                        ],
                      ),
                    ],
                  ],
                )),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Text(_format(_position),
                    style:
                        const TextStyle(color: Colors.white54, fontSize: 12)),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: LinearProgressIndicator(
                      value: _duration.inMilliseconds <= 0
                          ? 0
                          : (_position.inMilliseconds /
                                  _duration.inMilliseconds)
                              .clamp(0.0, 1.0),
                      minHeight: 2,
                    ),
                  ),
                ),
                Text(_format(_duration),
                    style:
                        const TextStyle(color: Colors.white54, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _format(Duration value) {
    final hours = value.inHours;
    final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }
}

@pragma('vm:entry-point')
void vesperAudioOnlyTaskCallback() {
  FlutterForegroundTask.setTaskHandler(_VesperAudioOnlyTaskHandler());
}

class _VesperAudioOnlyTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp) async {}

  @override
  void onReceiveData(Object data) {}

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'playpause') {
      FlutterForegroundTask.sendDataToMain('toggle');
    }
  }

  @override
  void onNotificationPressed() {}

  @override
  void onNotificationDismissed() {}
}
