/// Clamp a subtitle delay to a safe range.
double clampSubtitleDelay(double seconds) {
  if (seconds.isNaN || seconds.isInfinite) return 0;
  return seconds.clamp(-10.0, 10.0);
}

/// Subtitle style choices.
class SubtitleStyle {
  const SubtitleStyle({
    this.sizeIndex = 1,
    this.colorIndex = 0,
    this.background = true,
    this.positionIndex = 0,
  });

  final int sizeIndex; // 0 small, 1 normal, 2 large, 3 extra large
  final int colorIndex; // index into [subtitleColors]
  final bool background;
  final int positionIndex; // 0 bottom, 1 middle, 2 top

  static const List<String> sizeLabels = <String>[
    'Small',
    'Normal',
    'Large',
    'Extra large',
  ];

  static const List<double> sizeScales = <double>[0.75, 1.0, 1.3, 1.7];

  static const List<String> colorLabels = <String>[
    'White',
    'Yellow',
    'Green',
    'Cyan',
  ];

  static const List<String> colors = <String>[
    '#FFFFFF',
    '#FFFF00',
    '#00FF00',
    '#00FFFF',
  ];

  static const List<String> positionLabels = <String>[
    'Bottom',
    'Middle',
    'Top',
  ];

  Map<String, String> toMpvProperties() {
    final scale = sizeScales[sizeIndex.clamp(0, sizeScales.length - 1)];
    final color = colors[colorIndex.clamp(0, colors.length - 1)];
    final pos = positionIndex.clamp(0, positionLabels.length - 1);
    final subPos = pos == 0 ? '100' : (pos == 1 ? '50' : '0');
    return <String, String>{
      'sub-scale': scale.toString(),
      'sub-color': color,
      'sub-back-color': background ? '#80000000' : '#00000000',
      'sub-pos': subPos,
      'sub-align-y': pos == 0 ? 'bottom' : (pos == 1 ? 'center' : 'top'),
    };
  }

  String encode() => '$sizeIndex,$colorIndex,${background ? 1 : 0},$positionIndex';

  static SubtitleStyle decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const SubtitleStyle();
    final parts = raw.split(',');
    int parseInt(String? v, int fallback) {
      final n = int.tryParse(v ?? '');
      return n ?? fallback;
    }

    return SubtitleStyle(
      sizeIndex: parseInt(parts.isNotEmpty ? parts[0] : null, 1),
      colorIndex: parseInt(parts.length > 1 ? parts[1] : null, 0),
      background: (parts.length > 2 ? parts[2] : '1') == '1',
      positionIndex: parseInt(parts.length > 3 ? parts[3] : null, 0),
    );
  }
}

/// Sleep timer helpers.
class SleepTimer {
  SleepTimer._();

  /// Minutes: 0 means "end of this episode".
  static const List<int> options = <int>[15, 30, 45, 60, 0];

  static Duration durationForMinutes(int minutes) {
    if (minutes <= 0) return Duration.zero; // end of episode is handled by caller
    return Duration(minutes: minutes);
  }

  static DateTime wakeAt(DateTime now, Duration duration) {
    return now.add(duration);
  }

  static Duration remaining(DateTime now, DateTime wakeAt) {
    final diff = wakeAt.difference(now);
    if (diff.isNegative) return Duration.zero;
    return diff;
  }

  static String formatRemaining(Duration d) {
    final total = d.inSeconds;
    final m = total ~/ 60;
    final s = total % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}

/// Equalizer helpers.
class EqualizerSettings {
  const EqualizerSettings({
    this.enabled = false,
    this.preset = 'Flat',
    this.bands = const <double>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    this.bassBoost = 0,
  });

  final bool enabled;
  final String preset;
  final List<double> bands; // 10 bands
  final double bassBoost; // 0..10

  static const List<String> presets = <String>[
    'Flat',
    'Bass',
    'Vocal',
    'Rock',
    'Pop',
    'Movie',
    'Night',
  ];

  static const List<double> frequencies = <double>[
    31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000,
  ];

  static const Map<String, List<double>> presetBands =
      <String, List<double>>{
    'Flat': <double>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    'Bass': <double>[6, 5, 3, 1, 0, 0, 0, 0, 0, 0],
    'Vocal': <double>[0, 0, 0, 1, 3, 4, 3, 1, 0, 0],
    'Rock': <double>[4, 3, 1, 0, -1, 0, 2, 3, 4, 4],
    'Pop': <double>[0, 1, 2, 3, 2, 0, -1, -1, -1, -1],
    'Movie': <double>[4, 3, 1, 0, -1, 0, 2, 3, 4, 5],
    'Night': <double>[0, 0, 0, 1, 2, 1, 0, -2, -4, -6],
  };

  String encode() {
    final bandsText = bands.map((b) => b.toStringAsFixed(1)).join(',');
    return '$enabled|$preset|$bandsText|$bassBoost';
  }

  static EqualizerSettings decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const EqualizerSettings();
    }
    final parts = raw.split('|');
    final enabled = parts.isNotEmpty && parts[0] == 'true';
    final preset = parts.length > 1 && parts[1].isNotEmpty ? parts[1] : 'Flat';
    final bands = <double>[];
    if (parts.length > 2 && parts[2].isNotEmpty) {
      for (final v in parts[2].split(',')) {
        bands.add(double.tryParse(v) ?? 0);
      }
    }
    while (bands.length < 10) {
      bands.add(0);
    }
    if (bands.length > 10) {
      bands.removeRange(10, bands.length);
    }
    final bassBoost = parts.length > 3 ? (double.tryParse(parts[3]) ?? 0.0) : 0.0;
    return EqualizerSettings(
      enabled: enabled,
      preset: preset,
      bands: bands,
      bassBoost: bassBoost,
    );
  }

  /// Build the mpv audio filter string.
  ///
  /// mpv's own ten-band `equalizer` filter is used (not the lavfi/ffmpeg one,
  /// which is frequently absent from mobile libmpv builds and fails to
  /// initialise with "Audio filter initialized failed!"). The ten gains are
  /// colon-separated, one per band. An empty string means "no filter".
  String toAudioFilter() {
    if (!enabled || preset == 'Flat') return '';
    final gains = <double>[];
    for (var i = 0; i < 10; i++) {
      final band = i < bands.length ? bands[i] : 0.0;
      gains.add(band + (i < 3 ? bassBoost : 0));
    }
    return 'equalizer=${gains.map((g) => g.toStringAsFixed(1)).join(':')}';
  }
}

/// A-B repeat state.
class ABRepeat {
  const ABRepeat({this.pointA, this.pointB});

  final Duration? pointA;
  final Duration? pointB;

  bool get isActive => pointA != null && pointB != null && pointB! > pointA!;

  ABRepeat clear() => const ABRepeat();
}


/// Picks the next source index, skipping any source already marked failed in
/// this session so dead streams are not retried.
int? nextSourceIndex(
  int currentIndex,
  List<String> sourceKeys,
  Set<String> failedKeys,
) {
  for (var i = 0; i < sourceKeys.length; i++) {
    if (i == currentIndex) continue;
    if (failedKeys.contains(sourceKeys[i])) continue;
    return i;
  }
  return null;
}

/// Alias kept for callers that name the operation differently.
int? nextUnfailedSourceIndex(
  int currentIndex,
  List<String> sourceKeys,
  Set<String> failedKeys,
) =>
    nextSourceIndex(currentIndex, sourceKeys, failedKeys);

int? nextPlayableSourceIndex(
  int currentIndex,
  List<String> sourceKeys,
  Set<String> failedKeys,
) =>
    nextSourceIndex(currentIndex, sourceKeys, failedKeys);
