import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';
import 'package:screen_brightness/screen_brightness.dart';

import '../core/app_state.dart';
import '../core/cast.dart';
import '../core/feature_flags.dart';
import '../core/models.dart';
import '../core/pip.dart';

const Color _accent = Color(0xFF2979FF);

class PlayerGestureConfig {
  const PlayerGestureConfig._();
  static const double doubleTapZoneLeft = 0.4;
  static const double doubleTapZoneRight = 0.4;
  static const Duration doubleTapWindow = Duration(milliseconds: 600);
  static const Duration holdToSpeedDelay = Duration(milliseconds: 280);
  static const Duration controlsAutoHide = Duration(seconds: 3);
  static const double minSpeed = 0.25;
  static const double maxSpeed = 4.0;
  static const int seekSeconds = 10;
}

class SynthetiqControls extends StatefulWidget {
  const SynthetiqControls({
    super.key,
    required this.videoState,
    required this.player,
    required this.title,
    this.infoLine,
    required this.episodeLabel,
    required this.onBack,
    required this.onDownload,
    required this.episodes,
    required this.episodeIndex,
    required this.onEpisodeChange,
    this.onQueueTap,
    this.onShowQueue,
    this.onOptionsTap,
    required this.subtitleTracks,
    this.failedSubtitleUrls = const <String>{},
    required this.selectedSubtitle,
    required this.onSubtitleSelect,
    required this.audioTracks,
    required this.selectedAudio,
    required this.onAudioSelect,
    required this.locked,
    required this.onLockChanged,
    required this.onAspectRatioTap,
    required this.onSubtitleTap,
    this.onSearchOnlineSubtitles,
    this.playerTrackSheet = true,
    this.isLive = false,
    required this.onSkipIntro,
    this.skipIntroSeconds = 0,
    this.onTitleLongPress,
    required this.autoplayNext,
    required this.onAutoplayChanged,
    this.holdSpeed = 2.0,
    this.initialVolume = 100.0,
    this.onVolumeChanged,
  });

  final VideoState videoState;
  final Player player;
  final String title;
  final String? infoLine;
  final String? episodeLabel;
  final VoidCallback onBack;
  final VoidCallback onDownload;
  final List<Episode> episodes;
  final int episodeIndex;
  final ValueChanged<int> onEpisodeChange;
  final VoidCallback? onQueueTap;
  final VoidCallback? onShowQueue;
  final VoidCallback? onOptionsTap;
  final List<SubtitleTrack> subtitleTracks;
  final Set<String> failedSubtitleUrls;
  final int selectedSubtitle;
  final ValueChanged<int> onSubtitleSelect;
  final List<AudioTrack> audioTracks;
  final int selectedAudio;
  final ValueChanged<int> onAudioSelect;
  final bool locked;
  final ValueChanged<bool> onLockChanged;
  final VoidCallback onAspectRatioTap;
  final VoidCallback onSubtitleTap;
  final VoidCallback? onSearchOnlineSubtitles;
  final bool playerTrackSheet;
  final bool isLive;
  final VoidCallback onSkipIntro;

  /// 0 hides the Skip intro button entirely.
  final int skipIntroSeconds;

  /// Long-press on the title opens the playback diagnostics panel.
  final VoidCallback? onTitleLongPress;
  final bool autoplayNext;
  final ValueChanged<bool> onAutoplayChanged;
  final double holdSpeed;
  final double initialVolume;
  final ValueChanged<double>? onVolumeChanged;

  @override
  State<SynthetiqControls> createState() => _SynthetiqControlsState();
}

class _SynthetiqControlsState extends State<SynthetiqControls> {
  bool _visible = true;
  bool _castAvailable = false;
  bool _pipAvailable = !kPlayerPipGuard;
  Timer? _hideTimer;
  bool _locked = false;
  double _speed = 1.0;
  double _prevSpeed = 1.0;
  double _holdBase = 2.0;
  bool _holding = false;
  Timer? _holdTimer;
  Timer? _tapTimer;
  int _doubleTapCount = 0;
  Timer? _doubleTapTimer;
  String? _doubleTapLabel;
  bool _scrubbing = false;
  Duration _scrubPosition = Duration.zero;
  Duration _dragBasePosition = Duration.zero;
  double _volume = 1.0;
  bool _volumeWarningShown = false;
  double _brightness = 0.5;
  double _dragBaseValue = 0.0;
  bool _volumeBoost = false;
  bool _verticalDragging = false;
  bool _indicatorVisible = false;
  Timer? _indicatorTimer;
  int _axis = 0; // 0 none, 1 horizontal, 2 vertical
  bool _axisLocked = false;
  double _totalDx = 0;
  double _totalDy = 0;
  bool _dragSideLeft = true; // true=brightness(left), false=volume(right)
  bool _sheetOpen = false;
  double _subtitleDelay = 0.0;
  int _subtitleSizeIndex = 1;
  bool _subtitleBg = true;
  int _lastSubtitleIndex = -1;

  @override
  void initState() {
    super.initState();
    // Apply the saved subtitle preferences instead of always starting medium
    // with a background.
    final state = Provider.of<AppState>(context, listen: false);
    _subtitleSizeIndex = switch (state.playerSubtitleSize.toLowerCase()) {
      'small' => 0,
      'large' => 2,
      _ => 1,
    };
    _subtitleBg = state.playerSubtitleBg;
    _locked = widget.locked;
    _volume = (widget.initialVolume / 100.0).clamp(0.0, 2.0);
    _startHideTimer();
    _initLevels();
    Casting.isAvailable().then((v) {
      if (mounted) setState(() => _castAvailable = v);
    });
    if (kPlayerPipGuard) {
      PictureInPicture.isSupported().then((v) {
        if (mounted) setState(() => _pipAvailable = v);
      });
    }
  }

  Future<void> _initLevels() async {
    try {
      _brightness = await ScreenBrightness().application;
    } on Exception catch (error) { debugPrint('player_controls: read application brightness: $error');
      try {
        _brightness = await ScreenBrightness().system;
      } on Exception catch (error) { debugPrint('player_controls: read system brightness: $error');
        _brightness = 0.5;
      }
    }
    if (mounted) setState(() {});
  }

  void _startHideTimer() {
    _hideTimer?.cancel();
    if (_scrubbing || _sheetOpen) return;
    _hideTimer = Timer(PlayerGestureConfig.controlsAutoHide, () {
      if (mounted && !_scrubbing && !_sheetOpen) setState(() => _visible = false);
    });
  }

  void _showControls() {
    if (_locked) return;
    setState(() => _visible = true);
    _startHideTimer();
  }

  void _toggleControls() {
    if (_locked) return;
    setState(() => _visible = !_visible);
    if (_visible) _startHideTimer();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _holdTimer?.cancel();
    _doubleTapTimer?.cancel();
      super.dispose();
  }

  void _onTapDown(TapDownDetails d) {
    if (_locked) return;
    _tapTimer?.cancel();
    _tapTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _toggleControls();
    });
  }

  void _onDoubleTap(TapDownDetails details, Size size) {
    _tapTimer?.cancel();
    if (_locked) return;
    if (widget.isLive) {
      // Live channels cannot seek: only toggle play/pause.
      if (widget.player.state.playing) {
        widget.player.pause();
      } else {
        widget.player.play();
      }
      setState(() {});
      return;
    }
    final x = details.localPosition.dx;
    final leftZone = size.width * PlayerGestureConfig.doubleTapZoneLeft;
    final rightStart = size.width * (1 - PlayerGestureConfig.doubleTapZoneRight);
    if (x < leftZone) {
      _stackedSeek(-PlayerGestureConfig.seekSeconds);
    } else if (x > rightStart) {
      _stackedSeek(PlayerGestureConfig.seekSeconds);
    } else {
      if (widget.player.state.playing) {
        widget.player.pause();
      } else {
        widget.player.play();
      }
      setState(() {});
    }
  }

  void _stackedSeek(int delta) {
    if (widget.isLive) return;
    _doubleTapCount++;
    final total = delta * _doubleTapCount;
    setState(() => _doubleTapLabel = '${total >= 0 ? '+' : ''}${total}s');
    _doubleTapTimer?.cancel();
    _doubleTapTimer = Timer(PlayerGestureConfig.doubleTapWindow, () {
      final pos = widget.player.state.position + Duration(seconds: total);
      widget.player.seek(pos);
      if (mounted) setState(() => _doubleTapLabel = null);
      _doubleTapCount = 0;
    });
  }

  void _onLongPressStart(LongPressStartDetails d) {
    if (_locked || !widget.player.state.playing) return;
    _holdTimer?.cancel();
    _holdTimer = Timer(PlayerGestureConfig.holdToSpeedDelay, () {
      if (!mounted) return;
      _prevSpeed = _speed;
      _holdBase = widget.holdSpeed;
      _holding = true;
      _speed = _holdBase;
      widget.player.setRate(_speed);
      if (mounted) setState(() {});
    });
  }

  void _onLongPressMove(LongPressMoveUpdateDetails d) {
    if (!_holding) return;
    final delta = (d.offsetFromOrigin.dx - d.offsetFromOrigin.dy) / 200.0;
    var newSpeed = (_holdBase + delta).clamp(PlayerGestureConfig.minSpeed, PlayerGestureConfig.maxSpeed);
    newSpeed = (newSpeed / 0.25).round() * 0.25;
    if ((newSpeed - _speed).abs() > 0.001) {
      _speed = newSpeed;
      widget.player.setRate(_speed);
      HapticFeedback.lightImpact();
      if (mounted) setState(() {});
    }
  }

  void _onLongPressCancel() {
    _holdTimer?.cancel();
    if (_holding) {
      _holding = false;
      _speed = _prevSpeed;
      widget.player.setRate(_speed);
      if (mounted) setState(() {});
    }
  }

  void _onLongPressEnd(LongPressEndDetails d) {
    _holdTimer?.cancel();
    if (_holding) {
      _holding = false;
      _speed = _prevSpeed;
      widget.player.setRate(_speed);
      if (mounted) setState(() {});
    }
  }

  void _onPanStart(DragStartDetails d, Size size) {
    if (_locked) return;
    if (d.localPosition.dy < 56 || d.localPosition.dy > size.height - 72) {
      _axis = -1; // ignore zone
      return;
    }
    _axis = 0;
    _axisLocked = false;
    _totalDx = 0;
    _totalDy = 0;
    _dragSideLeft = d.localPosition.dx < size.width / 2;
    _dragBasePosition = widget.player.state.position;
    _dragBaseValue = _dragSideLeft ? _brightness : _volume;
    // read real current value
    if (_dragSideLeft) {
      unawaited(ScreenBrightness().application.then((v) {
        if (mounted) {
          _brightness = v;
          _dragBaseValue = v;
        }
      }).catchError((_) {}));
    }
  }

  void _onPanUpdate(DragUpdateDetails d, Size size) {
    if (_locked || _axis == -1) return;
    _totalDx += d.delta.dx;
    _totalDy += d.delta.dy;
    if (!_axisLocked) {
      if (_totalDx.abs() > 12 || _totalDy.abs() > 12) {
        _axisLocked = true;
        _axis = _totalDx.abs() > _totalDy.abs() ? 1 : 2;
      } else {
        return;
      }
    }
    if (_axis == 1) {
      // Live channels cannot seek: ignore horizontal scrub.
      if (widget.isLive) return;
      // horizontal seek
      if (!_scrubbing) {
        _scrubbing = true;
        _scrubPosition = _dragBasePosition;
      }
      final deltaSeconds = (_totalDx / size.width * 120).round();
      setState(() => _scrubPosition = _dragBasePosition + Duration(seconds: deltaSeconds));
    } else {
      if (!_verticalDragging) {
        _verticalDragging = true;
        _indicatorVisible = true;
        _indicatorTimer?.cancel();
      }
      if (_totalDy.abs() < 8) return;
      final change = -_totalDy / size.height;
      if (_dragSideLeft) {
        final newVal = (_dragBaseValue + change).clamp(0.0, 1.0);
        if ((newVal - _brightness).abs() > 0.001) {
          _brightness = newVal;
          unawaited(ScreenBrightness().setApplicationScreenBrightness(_brightness).catchError((_) {}));
          if (_brightness <= 0.001 || _brightness >= 0.999) {
            HapticFeedback.lightImpact();
          }
        }
      } else {
        final newVol = (_dragBaseValue + change).clamp(0.0, 2.0);
        _volume = newVol;
        _volumeBoost = _volume > 1.0;
        widget.player.setVolume(_volume * 100.0);
        if (_volume <= 0.001 || _volume >= 1.999) {
          HapticFeedback.lightImpact();
        }
        if (_volume > 1.0 && !_volumeWarningShown) {
          _volumeWarningShown = true;
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Above 100% is boosted. Sound may distort on small speakers.',
                ),
              ),
            );
          }
        }
      }
      setState(() {});
    }
  }

  void _onPanEnd(DragEndDetails d) {
    if (_locked || _axis == -1) {
      _axis = 0;
      return;
    }
    if (_axis == 1) {
      final diff = (_scrubPosition - widget.player.state.position).inSeconds.abs();
      if (diff >= 1) {
        widget.player.seek(_scrubPosition);
      }
      setState(() => _scrubbing = false);
      _startHideTimer();
    } else if (_axis == 2) {
      _indicatorTimer?.cancel();
      _indicatorTimer = Timer(const Duration(milliseconds: 800), () {
        if (mounted) setState(() => _indicatorVisible = false);
      });
      if (!_dragSideLeft) {
        widget.onVolumeChanged?.call(_volume * 100.0);
      }
    }
    _verticalDragging = false;
    _axis = 0;
    _axisLocked = false;
    _totalDx = 0;
    _totalDy = 0;
  }

  Future<void> _openSpeedSheet() async {
    _sheetOpen = true;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => _SpeedSheet(
        current: _speed,
        onPick: (v) {
          _speed = v;
          _prevSpeed = v;
          widget.player.setRate(v);
          setState(() {});
        },
      ),
    );
    _sheetOpen = false;
    _startHideTimer();
  }

  Future<void> _openAudioSheet() async {
    _sheetOpen = true;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1A1B22),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Audio tracks',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            for (var i = 0; i < widget.audioTracks.length; i++)
              ListTile(
                title: Text(
                  _audioLabel(i),
                  style: const TextStyle(color: Colors.white),
                ),
                trailing: widget.selectedAudio == i
                    ? const Icon(Icons.check, color: Color(0xFF4C8DFF))
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  widget.onAudioSelect(i);
                },
              ),
            if (widget.audioTracks.isEmpty)
              const ListTile(
                title: Text(
                  'No audio tracks',
                  style: TextStyle(color: Colors.white70),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    _sheetOpen = false;
    _startHideTimer();
  }

  /// Show the track language first, then its title. Embedded tracks often have
  /// no title, and "Track 1" tells the user nothing.
  static const Set<String> _codecWords = <String>{
    'aac', 'mp3', 'ac3', 'eac3', 'opus', 'dts', 'pcm', 'dd', 'dd+',
  };

  bool _isCodecWord(String? value) =>
      value != null && _codecWords.contains(value.trim().toLowerCase());

  String _audioLabel(int index) {
    final t = widget.audioTracks[index];
    final language = t.language?.trim() ?? '';
    final title = t.title?.trim() ?? '';
    String? langCode;
    if (language.isNotEmpty && !_isCodecWord(language)) {
      langCode = language;
    } else if (title.isNotEmpty &&
        !_isCodecWord(title) &&
        _isLanguageLike(title)) {
      langCode = title;
    }
    if (langCode != null) {
      final name = _isoLanguageName(langCode);
      if (!_isCodecWord(name)) {
        if (title.isNotEmpty &&
            title.toLowerCase() != langCode.toLowerCase() &&
            title.toLowerCase() != name.toLowerCase() &&
            !_isCodecWord(title)) {
          return '$name ($title)';
        }
        return name;
      }
    }
    return 'Audio ${index + 1} (language not given)';
  }

  bool _isLanguageLike(String value) {
    final v = value.trim().toLowerCase();
    if (v.isEmpty) return false;
    return _isoLanguageName(v) != v ||
        const <String>{
          'english', 'japanese', 'spanish', 'french', 'german', 'italian',
          'portuguese', 'russian', 'korean', 'chinese', 'arabic', 'hindi',
          'turkish', 'polish', 'dutch', 'swedish', 'danish', 'norwegian',
          'finnish', 'czech', 'hungarian', 'romanian', 'thai', 'vietnamese',
          'indonesian', 'malay', 'hebrew', 'greek', 'ukrainian',
        }.contains(v);
  }

  Future<void> _openTrackSheet() async {
    _applySubtitleProps();
    final isLandscape =
        MediaQuery.of(context).size.width > MediaQuery.of(context).size.height;
    if (isLandscape) {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'tracks',
        barrierColor: Colors.black38,
        transitionDuration: const Duration(milliseconds: 200),
        transitionBuilder: (ctx, anim, sec, child) => SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(anim),
          child: child,
        ),
        pageBuilder: (ctx, anim, sec) => Material(
          type: MaterialType.transparency,
          child: Align(
            alignment: Alignment.centerRight,
                          child: FractionallySizedBox(
              widthFactor: 0.45,
              child: StreamBuilder<Tracks>(
                stream: widget.player.stream.tracks,
                builder: (ctx2, _) {
                  final labels = _subtitleLabels();
                  final failedIndices = <int>{};
                  for (var i = 0; i < widget.subtitleTracks.length; i++) {
                    if (widget.failedSubtitleUrls.contains(widget.subtitleTracks[i].id)) {
                      failedIndices.add(i);
                    }
                  }
                  final audioLabels = <String>[];
                  for (var i = 0; i < widget.audioTracks.length; i++) {
                    audioLabels.add(_audioLabel(i));
                  }
                  return _TrackSheet(
                  subtitleLabels: labels,
              failedSubtitleUrls: widget.failedSubtitleUrls,
              failedSubtitleIndices: failedIndices,
              audioLabels: audioLabels,
              selectedSubtitle: widget.selectedSubtitle,
              selectedAudio: widget.selectedAudio,
              hasSubtitles: widget.subtitleTracks.isNotEmpty,
              initialDelay: _subtitleDelay,
              initialSizeIndex: _subtitleSizeIndex,
              initialBg: _subtitleBg,
              onSubtitleSelect: (i) {
                widget.onSubtitleSelect(i);
                if (i != -1) _lastSubtitleIndex = i;
                setState(() {});
              },
              onAudioSelect: (i) {
                widget.onAudioSelect(i);
                setState(() {});
              },
              onDelayChanged: (v) {
                _subtitleDelay = v;
                _applySubtitleProps();
                setState(() {});
              },
              onSizeChanged: (i) {
                _subtitleSizeIndex = i;
                _applySubtitleProps();
                setState(() {});
              },
              onBgChanged: (v) {
                _subtitleBg = v;
                _applySubtitleProps();
                setState(() {});
              },
                onAddSubtitleFile: _addSubtitleFile,
                onSearchOnlineSubtitles: widget.onSearchOnlineSubtitles,
                onClose: () => Navigator.of(context).pop(),
              );
                },
              ),
            ),
          ),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => Material(
          type: MaterialType.transparency,
                        child: FractionallySizedBox(
            heightFactor: 0.8,
            child: StreamBuilder<Tracks>(
              stream: widget.player.stream.tracks,
              builder: (ctx2, _) {
                final labels = _subtitleLabels();
                final failedIndices = <int>{};
                for (var i = 0; i < widget.subtitleTracks.length; i++) {
                  if (widget.failedSubtitleUrls.contains(widget.subtitleTracks[i].id)) {
                    failedIndices.add(i);
                  }
                }
                final audioLabels = <String>[];
                for (var i = 0; i < widget.audioTracks.length; i++) {
                  audioLabels.add(_audioLabel(i));
                }
                return _TrackSheet(
            subtitleLabels: labels,
            audioLabels: audioLabels,
            selectedSubtitle: widget.selectedSubtitle,
            selectedAudio: widget.selectedAudio,
            hasSubtitles: widget.subtitleTracks.isNotEmpty,
            initialDelay: _subtitleDelay,
            initialSizeIndex: _subtitleSizeIndex,
            initialBg: _subtitleBg,
            onSubtitleSelect: (i) {
              widget.onSubtitleSelect(i);
              if (i != -1) _lastSubtitleIndex = i;
              setState(() {});
            },
            onAudioSelect: (i) {
              widget.onAudioSelect(i);
              setState(() {});
            },
            onDelayChanged: (v) {
              _subtitleDelay = v;
              _applySubtitleProps();
              setState(() {});
            },
            onSizeChanged: (i) {
              _subtitleSizeIndex = i;
              _applySubtitleProps();
              setState(() {});
            },
            onBgChanged: (v) {
              _subtitleBg = v;
              _applySubtitleProps();
              setState(() {});
            },
              onAddSubtitleFile: _addSubtitleFile,
              onSearchOnlineSubtitles: widget.onSearchOnlineSubtitles,
              onClose: () => Navigator.of(ctx).pop(),
            );
              },
            ),
          ),
        ),
      );
    }
  }

  void _applySubtitleProps() {
    try {
      (widget.player.platform as dynamic)?.setProperty('sub-delay', _subtitleDelay.toString());
    } on Exception catch (error) { debugPrint('player_controls: set sub-delay: $error'); }
    final scales = [0.8, 1.0, 1.3];
    try {
      (widget.player.platform as dynamic)
          ?.setProperty('sub-scale', (scales[_subtitleSizeIndex.clamp(0, 2)]).toString());
    } on Exception catch (error) { debugPrint('player_controls: set sub-scale: $error'); }
    try {
      (widget.player.platform as dynamic)?.setProperty(
        'sub-back-color',
        _subtitleBg ? '#80000000' : '#00000000',
      );
    } on Exception catch (error) { debugPrint('player_controls: set sub-back-color: $error'); }
  }

  Future<void> _addSubtitleFile() async {
    final result = await FilePicker.pickFiles();
    if (result.isEmpty || result.single.path == null) return;
    final path = result.single.path!;
    final track = SubtitleTrack.uri(path, title: path.split('/').last);
    widget.subtitleTracks.add(track);
    final idx = widget.subtitleTracks.length - 1;
    widget.onSubtitleSelect(idx);
    _lastSubtitleIndex = idx;
    setState(() {});
  }

  List<String> _subtitleLabels() {
    final labels = <String>[];
    final counts = <String, int>{};
    for (var i = 0; i < widget.subtitleTracks.length; i++) {
      final t = widget.subtitleTracks[i];
      var label = _labelForSubtitle(t, i);
      if (counts.containsKey(label)) {
        counts[label] = counts[label]! + 1;
        label = '$label (${counts[label]})';
      } else {
        counts[label] = 1;
      }
      labels.add(label);
    }
    return labels;
  }

  String _labelForSubtitle(SubtitleTrack t, int index) {
    final lang = t.language?.trim() ?? '';
    final title = t.title?.trim() ?? '';
    String? langCode;
    if (lang.isNotEmpty && !_isCodecWord(lang)) {
      langCode = lang;
    } else if (title.isNotEmpty &&
        !_isCodecWord(title) &&
        _isLanguageLike(title)) {
      langCode = title;
    }
    if (langCode != null) {
      final name = _isoLanguageName(langCode);
      if (!_isCodecWord(name)) {
        if (title.isNotEmpty &&
            title.toLowerCase() != langCode.toLowerCase() &&
            title.toLowerCase() != name.toLowerCase() &&
            !_isCodecWord(title)) {
          return '$name ($title)';
        }
        return name;
      }
    }
    if (title.isNotEmpty && !_isCodecWord(title)) {
      return title;
    }
    return 'Subtitle ${index + 1}';
  }

  String _isoLanguageName(String code) {
    const map = {
      'en': 'English',
      'eng': 'English',
      'ja': 'Japanese',
      'jpn': 'Japanese',
      'es': 'Spanish',
      'spa': 'Spanish',
      'fr': 'French',
      'fra': 'French',
      'de': 'German',
      'deu': 'German',
      'it': 'Italian',
      'ita': 'Italian',
      'pt': 'Portuguese',
      'por': 'Portuguese',
      'ru': 'Russian',
      'rus': 'Russian',
      'ko': 'Korean',
      'kor': 'Korean',
      'zh': 'Chinese',
      'chi': 'Chinese',
      'zho': 'Chinese',
      'ar': 'Arabic',
      'ara': 'Arabic',
      'hi': 'Hindi',
      'hin': 'Hindi',
      'tr': 'Turkish',
      'tur': 'Turkish',
      'pl': 'Polish',
      'pol': 'Polish',
      'nl': 'Dutch',
      'nld': 'Dutch',
      'sv': 'Swedish',
      'swe': 'Swedish',
      'da': 'Danish',
      'dan': 'Danish',
      'no': 'Norwegian',
      'nor': 'Norwegian',
      'fi': 'Finnish',
      'fin': 'Finnish',
      'cs': 'Czech',
      'ces': 'Czech',
      'hu': 'Hungarian',
      'hun': 'Hungarian',
      'ro': 'Romanian',
      'ron': 'Romanian',
      'th': 'Thai',
      'tha': 'Thai',
      'vi': 'Vietnamese',
      'vie': 'Vietnamese',
      'id': 'Indonesian',
      'ind': 'Indonesian',
      'ms': 'Malay',
      'msa': 'Malay',
      'he': 'Hebrew',
      'heb': 'Hebrew',
      'el': 'Greek',
      'ell': 'Greek',
      'uk': 'Ukrainian',
      'ukr': 'Ukrainian',
    };
    return map[code.toLowerCase()] ?? code.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapDown: _onTapDown,
      onDoubleTapDown: (d) => _onDoubleTap(d, size),
      onLongPressStart: _onLongPressStart,
      onLongPressMoveUpdate: _onLongPressMove,
      onLongPressEnd: _onLongPressEnd,
      onLongPressCancel: _onLongPressCancel,
      onPanStart: (d) => _onPanStart(d, size),
      onPanUpdate: (d) => _onPanUpdate(d, size),
      onPanEnd: _onPanEnd,
      child: Stack(
        children: [
          // video rendered by Video widget behind; this overlay on top
          if (_doubleTapLabel != null)
            Center(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  _doubleTapLabel!,
                  style: const TextStyle(color: Colors.white, fontSize: 18),
                ),
              ),
            ),
          if (_indicatorVisible && _dragSideLeft)
            Positioned(
              left: 24,
              top: (size.height - 140) / 2,
              child: AnimatedOpacity(
                opacity: _verticalDragging ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 800),
                child: _VerticalIndicator(
                  value: _brightness,
                  icon: _brightnessIcon(_brightness),
                  boost: false,
                ),
              ),
            ),
          if (_indicatorVisible && !_dragSideLeft)
            Positioned(
              right: 24,
              top: (size.height - 140) / 2,
              child: AnimatedOpacity(
                opacity: _verticalDragging ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 800),
                child: _VerticalIndicator(
                  value: _volume,
                  icon: _volumeIcon(_volume),
                  boost: _volumeBoost,
                  label: 'App volume',
                ),
              ),
            ),
          if (_scrubbing)
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${_format(_scrubPosition)}  [${_signed(_scrubPosition.inSeconds - widget.player.state.position.inSeconds)}]',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
          if (_holding)
            Positioned(
              top: 24,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${_speed.toStringAsFixed(2)}x >>',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ),
          if (_visible && !_locked)
            _buildControls(context),
          if (_locked)
            Positioned(
              left: 12,
              top: size.height / 2 - 24,
              child: IconButton(
                icon: const Icon(Icons.lock, color: Colors.white),
                onPressed: () {
                  widget.onLockChanged(false);
                  setState(() => _locked = false);
                  _showControls();
                },
              ),
            ),
        ],
      ),
    );
  }

  IconData _brightnessIcon(double v) {
    if (v < 0.34) return Icons.brightness_low;
    if (v < 0.67) return Icons.brightness_medium;
    return Icons.brightness_high;
  }

  IconData _volumeIcon(double v) {
    final pct = (v * 100).round();
    if (pct <= 0) return Icons.volume_off;
    if (pct < 50) return Icons.volume_down;
    return Icons.volume_up;
  }

  Widget _buildControls(BuildContext context) {
    return Column(
      children: [
        // top bar
        Container(
          color: Colors.black38,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              IconButton(icon: const Icon(Icons.arrow_back, color: Colors.white), onPressed: widget.onBack),
              Expanded(
                child: GestureDetector(
                  onLongPress: widget.onTitleLongPress,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.episodeLabel == null
                            ? widget.title
                            : '${widget.title} · ${widget.episodeLabel}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                      if (widget.infoLine != null && widget.infoLine!.trim().isNotEmpty)
                        Text(
                          widget.infoLine!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white54, fontSize: 10.5),
                        ),
                    ],
                  ),
                ),
              ),
              IconButton(icon: const Icon(Icons.download_outlined, color: Colors.white), onPressed: widget.onDownload),
              if (_pipAvailable)
                IconButton(
                  icon: const Icon(
                    Icons.picture_in_picture_alt,
                    color: Colors.white,
                  ),
                  tooltip: 'Picture in Picture',
                  onPressed: () => PictureInPicture.enter(),
                ),
              if (_castAvailable)
                IconButton(
                  icon: const Icon(Icons.cast, color: Colors.white),
                  tooltip: 'Cast',
                  onPressed: () => Casting.showCastDialog(),
                ),
              IconButton(
                icon: Icon(
                  widget.autoplayNext ? Icons.playlist_play : Icons.playlist_remove,
                  color: Colors.white,
                ),
                tooltip: widget.autoplayNext
                    ? 'Autoplay next: on'
                    : 'Autoplay next: off',
                onPressed: () => widget.onAutoplayChanged(!widget.autoplayNext),
              ),
              IconButton(
                icon: const Icon(Icons.lock_outline, color: Colors.white),
                onPressed: () {
                  widget.onLockChanged(true);
                  setState(() => _locked = true);
                  setState(() => _visible = false);
                },
              ),
            ],
          ),
        ),
        const Spacer(),
        // center
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (widget.episodes.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.skip_previous, color: Colors.white, size: 36),
                onPressed: widget.episodeIndex > 0
                    ? () => widget.onEpisodeChange(widget.episodeIndex - 1)
                    : null,
              ),
            StreamBuilder<bool>(
              stream: widget.player.stream.playing,
              initialData: widget.player.state.playing,
              builder: (context, snap) {
                final playing = snap.data ?? widget.player.state.playing;
                return IconButton(
                  tooltip: playing ? 'Pause' : 'Play',
                  iconSize: 48,
                  icon: Icon(
                    playing ? Icons.pause : Icons.play_arrow,
                    color: Colors.white,
                    size: 48,
                  ),
                  onPressed: () {
                    if (playing) {
                      widget.player.pause();
                    } else {
                      widget.player.play();
                    }
                  },
                );
              },
            ),
            if (widget.episodes.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.skip_next, color: Colors.white, size: 36),
                onPressed: widget.episodeIndex + 1 < widget.episodes.length
                    ? () => widget.onEpisodeChange(widget.episodeIndex + 1)
                    : null,
              ),
            if ((widget.episodes.isNotEmpty || widget.isLive) &&
                kPlayerQueueSheet)
              IconButton(
                icon: const Icon(Icons.queue_music, color: Colors.white, size: 30),
                tooltip: widget.isLive ? 'Channels' : 'Queue',
                onPressed: widget.onQueueTap ?? widget.onShowQueue,
              ),
          ],
        ),
        const Spacer(),
        // bottom
        Container(
          color: Colors.black38,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!widget.isLive)
                StreamBuilder<Duration>(
                  stream: widget.player.stream.position,
                  builder: (_, snap) {
                    final pos = snap.data ?? widget.player.state.position;
                    final dur = widget.player.state.duration;
                    final v = dur.inMilliseconds <= 0
                        ? 0.0
                        : (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0);
                    return Slider(
                    value: v,
                    activeColor: _accent,
                    onChanged: (nv) {
                      setState(() => _scrubbing = true);
                      _scrubPosition = Duration(milliseconds: (nv * dur.inMilliseconds).round());
                    },
                    onChangeEnd: (nv) {
                      widget.player.seek(Duration(milliseconds: (nv * dur.inMilliseconds).round()));
                      setState(() => _scrubbing = false);
                      _startHideTimer();
                    },
                  );
                },
              ),
              if (!widget.isLive)
                Row(
                  children: [
                    StreamBuilder<Duration>(
                      stream: widget.player.stream.position,
                      builder: (_, snap) => Text(
                        _format(snap.data ?? widget.player.state.position),
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  ),
                  const Text(' / ', style: TextStyle(color: Colors.white38, fontSize: 11)),
                  Text(
                    _format(widget.player.state.duration),
                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                  const Spacer(),
                  if (widget.skipIntroSeconds > 0)
                    IconButton(
                      icon: const Icon(
                        Icons.fast_forward,
                        color: Colors.white,
                        size: 20,
                      ),
                      tooltip: 'Skip intro (${widget.skipIntroSeconds}s)',
                      onPressed: widget.onSkipIntro,
                    ),
                  IconButton(
                    icon: const Icon(Icons.speed, color: Colors.white, size: 20),
                    onPressed: () {
                      _sheetOpen = true;
                      _openSpeedSheet().then((_) => _sheetOpen = false);
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.aspect_ratio, color: Colors.white, size: 20),
                    onPressed: widget.onAspectRatioTap,
                  ),
                  GestureDetector(
                    onLongPress: () {
                      if (widget.selectedSubtitle != -1) {
                        _lastSubtitleIndex = widget.selectedSubtitle;
                        widget.onSubtitleSelect(-1);
                      } else if (_lastSubtitleIndex >= 0 &&
                          _lastSubtitleIndex < widget.subtitleTracks.length) {
                        widget.onSubtitleSelect(_lastSubtitleIndex);
                      }
                      setState(() {});
                    },
                    child: IconButton(
                      tooltip: 'Subtitles',
                      icon: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Icon(
                            widget.selectedSubtitle == -1
                                ? Icons.subtitles_outlined
                                : Icons.subtitles,
                            color: Colors.white,
                            size: 20,
                          ),
                          if (widget.subtitleTracks.isNotEmpty)
                            Positioned(
                              right: -2,
                              top: -2,
                              child: Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: widget.selectedSubtitle == -1
                                      ? Colors.white54
                                      : const Color(0xFF4C8DFF),
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                        ],
                      ),
                      onPressed: () {
                        if (!widget.playerTrackSheet) {
                          _sheetOpen = true;
                          final labels = _subtitleLabels();
                          showModalBottomSheet<void>(
                            context: context,
                            builder: (ctx) => SafeArea(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ListTile(
                                    title: const Text('Off'),
                                    trailing: widget.selectedSubtitle == -1 ? const Icon(Icons.check) : null,
                                    onTap: () {
                                      Navigator.pop(ctx);
                                      widget.onSubtitleSelect(-1);
                                    },
                                  ),
                                  for (var i = 0; i < widget.subtitleTracks.length; i++)
                                    ListTile(
                                      title: Text(labels[i]),
                                      trailing: widget.selectedSubtitle == i ? const Icon(Icons.check) : null,
                                      onTap: () {
                                        Navigator.pop(ctx);
                                        widget.onSubtitleSelect(i);
                                      },
                                    ),
                                ],
                              ),
                            ),
                          ).then((_) {
                            _sheetOpen = false;
                            _startHideTimer();
                          });
                          return;
                        }
                        _sheetOpen = true;
                        _hideTimer?.cancel();
                        _openTrackSheet().then((_) {
                          _sheetOpen = false;
                          _startHideTimer();
                        });
                      },
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.audiotrack, color: Colors.white, size: 20),
                    onPressed: () => _openAudioSheet(),
                  ),
                  if (widget.onOptionsTap != null)
                    IconButton(
                      icon: const Icon(Icons.more_vert, color: Colors.white, size: 20),
                      tooltip: 'Options',
                      onPressed: widget.onOptionsTap,
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _format(Duration v) {
    final h = v.inHours;
    final m = v.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = v.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  String _signed(int s) {
    if (s >= 0) return '+$s';
    return '$s';
  }
}

class _VerticalIndicator extends StatelessWidget {
  const _VerticalIndicator({
    required this.value,
    required this.icon,
    required this.boost,
    this.label,
  });

  final double value;
  final IconData icon;
  final bool boost;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final pct = (value * 100).round().clamp(0, 150);
    final color = boost ? Colors.orangeAccent : Colors.white;
    return Container(
      width: 44,
      height: 140,
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          if (label != null)
            Text(
              label!,
              style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w600),
              textAlign: TextAlign.center,
            ),
          Icon(icon, color: color, size: 20),
          Expanded(
            child: Center(
              child: Container(
                width: 6,
                height: 90,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(3),
                ),
                alignment: Alignment.bottomCenter,
                child: FractionallySizedBox(
                  heightFactor: (pct / 200.0).clamp(0.0, 1.0),
                  child: Container(
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Text(
            '$pct%',
            style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _SpeedSheet extends StatelessWidget {
  const _SpeedSheet({required this.current, required this.onPick});
  final double current;
  final ValueChanged<double> onPick;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Speed', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0].map((v) {
                return ChoiceChip(
                  label: Text('${v}x'),
                  selected: (v - current).abs() < 0.01,
                  onSelected: (_) {
                    onPick(v);
                    Navigator.pop(context);
                  },
                );
              }).toList(),
            ),
            Slider(
              value: current.clamp(0.1, 4.0),
              min: 0.1,
              max: 4.0,
              divisions: 39,
              label: '${current.toStringAsFixed(2)}x',
              onChanged: (v) => onPick(v),
            ),
          ],
        ),
      ),
    );
  }
}

class _TrackSheet extends StatefulWidget {
  const _TrackSheet({
    required this.subtitleLabels,
    this.failedSubtitleUrls = const <String>{},
    this.failedSubtitleIndices = const <int>{},
    required this.audioLabels,
    required this.selectedSubtitle,
    required this.selectedAudio,
    required this.hasSubtitles,
    required this.initialDelay,
    required this.initialSizeIndex,
    required this.initialBg,
    required this.onSubtitleSelect,
    required this.onAudioSelect,
    required this.onDelayChanged,
    required this.onSizeChanged,
    required this.onBgChanged,
    required this.onAddSubtitleFile,
    this.onSearchOnlineSubtitles,
    required this.onClose,
  });

  final List<String> subtitleLabels;
  final Set<String> failedSubtitleUrls;
  final Set<int> failedSubtitleIndices;
  final List<String> audioLabels;
  final int selectedSubtitle;
  final int selectedAudio;
  final bool hasSubtitles;
  final double initialDelay;
  final int initialSizeIndex;
  final bool initialBg;
  final ValueChanged<int> onSubtitleSelect;
  final ValueChanged<int> onAudioSelect;
  final ValueChanged<double> onDelayChanged;
  final ValueChanged<int> onSizeChanged;
  final ValueChanged<bool> onBgChanged;
  final Future<void> Function() onAddSubtitleFile;
  final VoidCallback? onSearchOnlineSubtitles;
  final VoidCallback onClose;

  @override
  State<_TrackSheet> createState() => _TrackSheetState();
}

class _TrackSheetState extends State<_TrackSheet> {
  late int _selectedSubtitle = widget.selectedSubtitle;
  late int _selectedAudio = widget.selectedAudio;
  late double _delay = widget.initialDelay;
  late int _sizeIndex = widget.initialSizeIndex;
  late bool _bg = widget.initialBg;
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF1A1B22),
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(16),
          bottomLeft: Radius.circular(16),
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Audio & subtitles',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: widget.onClose,
                  ),
                ],
              ),
            ),
            Expanded(
              child: Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                child: ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  children: [
                    _section('Subtitles'),
                    ListTile(
                      title: const Text('Off', style: TextStyle(color: Colors.white)),
                      trailing: _selectedSubtitle == -1
                          ? const Icon(Icons.check, color: Color(0xFF4C8DFF))
                          : null,
                      onTap: () {
                        setState(() => _selectedSubtitle = -1);
                        widget.onSubtitleSelect(-1);
                      },
                    ),
                    if (widget.subtitleLabels.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'No subtitles from this server. The video may have '
                              'built-in subtitles.',
                              style: TextStyle(color: Colors.white70),
                            ),
                            const SizedBox(height: 8),
                            FilledButton.icon(
                              onPressed: () async {
                                await widget.onAddSubtitleFile();
                              },
                              icon: const Icon(Icons.add),
                              label: const Text('Add subtitle file…'),
                            ),
                            const SizedBox(height: 8),
                            if (widget.onSearchOnlineSubtitles != null)
                              FilledButton.icon(
                                onPressed: () {
                                  widget.onClose();
                                  widget.onSearchOnlineSubtitles!();
                                },
                                icon: const Icon(Icons.search),
                                label: const Text('Search online subtitles'),
                              ),
                          ],
                        ),
                      )
                    else
                      for (var i = 0; i < widget.subtitleLabels.length; i++)
                        ListTile(
                          title: Text(
                            widget.subtitleLabels[i],
                            style: const TextStyle(color: Colors.white),
                          ),
                          subtitle: widget.failedSubtitleIndices.contains(i)
                              ? const Text(
                                  'Subtitle unavailable · Try another',
                                  style: TextStyle(
                                    color: Colors.amber,
                                    fontSize: 11,
                                  ),
                                )
                              : null,
                          trailing: _selectedSubtitle == i
                              ? const Icon(Icons.check, color: Color(0xFF4C8DFF))
                              : null,
                          onTap: () {
                            setState(() => _selectedSubtitle = i);
                            widget.onSubtitleSelect(i);
                          },
                        ),
                    if (widget.subtitleLabels.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            await widget.onAddSubtitleFile();
                          },
                          icon: const Icon(Icons.add, color: Colors.white),
                          label: const Text(
                            'Add subtitle file…',
                            style: TextStyle(color: Colors.white),
                          ),
                        ),
                      ),
                      if (widget.onSearchOnlineSubtitles != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                          child: OutlinedButton.icon(
                            onPressed: () {
                              widget.onClose();
                              widget.onSearchOnlineSubtitles!();
                            },
                            icon: const Icon(Icons.search, color: Colors.white),
                            label: const Text(
                              'Search online subtitles',
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                    _section('Audio'),
                    if (widget.audioLabels.isEmpty)
                      const ListTile(
                        title: Text('No audio tracks', style: TextStyle(color: Colors.white70)),
                      )
                    else
                      for (var i = 0; i < widget.audioLabels.length; i++)
                        ListTile(
                          title: Text(
                            widget.audioLabels[i],
                            style: const TextStyle(color: Colors.white),
                          ),
                          trailing: _selectedAudio == i
                              ? const Icon(Icons.check, color: Color(0xFF4C8DFF))
                              : null,
                          onTap: () {
                            setState(() => _selectedAudio = i);
                            widget.onAudioSelect(i);
                          },
                        ),
                    const SizedBox(height: 8),
                    _section('Subtitle controls'),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      child: Row(
                        children: [
                          const Text('Delay', style: TextStyle(color: Colors.white)),
                          const Spacer(),
                          IconButton(
                            icon: const Icon(Icons.remove, color: Colors.white),
                            onPressed: () {
                              _delay = (_delay - 0.1);
                              widget.onDelayChanged(_delay);
                              setState(() {});
                            },
                          ),
                          Text(
                            '${_delay.toStringAsFixed(1)}s',
                            style: const TextStyle(color: Colors.white),
                          ),
                          IconButton(
                            icon: const Icon(Icons.add, color: Colors.white),
                            onPressed: () {
                              _delay = (_delay + 0.1);
                              widget.onDelayChanged(_delay);
                              setState(() {});
                            },
                          ),
                          TextButton(
                            onPressed: () {
                              _delay = 0.0;
                              widget.onDelayChanged(_delay);
                              setState(() {});
                            },
                            child: const Text('Reset'),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      child: Row(
                        children: [
                          const Text('Size', style: TextStyle(color: Colors.white)),
                          const Spacer(),
                          for (var i = 0; i < 3; i++)
                            Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: ChoiceChip(
                                label: Text(['S', 'M', 'L'][i]),
                                selected: _sizeIndex == i,
                                onSelected: (_) {
                                  _sizeIndex = i;
                                  widget.onSizeChanged(i);
                                  setState(() {});
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      child: SwitchListTile(
                        title: const Text('Background', style: TextStyle(color: Colors.white)),
                        value: _bg,
                        onChanged: (v) {
                          _bg = v;
                          widget.onBgChanged(v);
                          setState(() {});
                        },
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        title,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
