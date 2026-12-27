/// Track-list helpers for the player, kept as pure functions so they can be
/// tested without a device or any Android code.
library;

enum PlayerTrackKind { audio, subtitle }

class PlayerTrack {
  const PlayerTrack({
    required this.id,
    this.kind = PlayerTrackKind.subtitle,
    this.language,
    this.title,
    this.channels,
    this.codec,
  });

  final String id;
  final PlayerTrackKind kind;
  final String? language;
  final String? title;
  final String? channels;
  final String? codec;
}

class PlayerTrackRow {
  const PlayerTrackRow({
    required this.id,
    required this.label,
    this.selected = false,
  });

  final String id;
  final String label;
  final bool selected;
}

class PlayerTrackLists {
  const PlayerTrackLists({
    this.subtitles = const <PlayerTrackRow>[],
    this.audio = const <PlayerTrackRow>[],
  });

  final List<PlayerTrackRow> subtitles;
  final List<PlayerTrackRow> audio;
}

class PlayerTrackBuilder {
  const PlayerTrackBuilder._();

  static const Set<String> _hiddenIds = <String>{'auto', 'no'};

  static PlayerTrackLists build(
    List<PlayerTrack> tracks, {
    String? selectedSubtitleId,
    String? selectedAudioId,
  }) {
    return PlayerTrackLists(
      subtitles: subtitleRows(tracks, selectedId: selectedSubtitleId),
      audio: audioRows(tracks, selectedId: selectedAudioId),
    );
  }

  static List<PlayerTrackRow> subtitleRows(
    List<PlayerTrack> tracks, {
    String? selectedId,
  }) {
    final out = <PlayerTrackRow>[];
    var index = 0;
    for (final t in tracks) {
      if (t.kind != PlayerTrackKind.subtitle) continue;
      if (_hiddenIds.contains(t.id)) continue;
      final label = _subtitleLabel(t, index);
      out.add(PlayerTrackRow(
        id: t.id,
        label: label,
        selected: selectedId != null && selectedId == t.id,
      ));
      index++;
    }
    return out;
  }

  static List<PlayerTrackRow> audioRows(
    List<PlayerTrack> tracks, {
    String? selectedId,
  }) {
    final out = <PlayerTrackRow>[];
    var index = 0;
    for (final t in tracks) {
      if (t.kind != PlayerTrackKind.audio) continue;
      if (_hiddenIds.contains(t.id)) continue;
      final label = _audioLabel(t, index);
      out.add(PlayerTrackRow(
        id: t.id,
        label: label,
        selected: selectedId != null && selectedId == t.id,
      ));
      index++;
    }
    return out;
  }

  static String _languageName(String code) {
    const map = <String, String>{
      'en': 'English',
      'eng': 'English',
      'ja': 'Japanese',
      'jpn': 'Japanese',
      'es': 'Spanish',
      'spa': 'Spanish',
      'fr': 'French',
      'fra': 'French',
      'fre': 'French',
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
    return map[code.toLowerCase()] ?? code;
  }

  static String? selectedTrackId(List<PlayerTrack> tracks, String? selectedId) {
    for (final t in tracks) {
      if (t.id == selectedId) return selectedId;
    }
    return null;
  }

  static String _subtitleLabel(PlayerTrack t, int index) {
    final lang = t.language?.trim();
    final title = t.title?.trim();
    final codec = t.codec?.trim();
    String base;
    if (lang != null && lang.isNotEmpty) {
      base = _languageName(lang);
      if (title != null && title.isNotEmpty &&
          title.toLowerCase() != base.toLowerCase()) {
        base = '$base ($title)';
      }
    } else if (title != null && title.isNotEmpty) {
      base = title;
    } else if (codec != null && codec.isNotEmpty) {
      base = codec;
    } else {
      base = 'Subtitle ${index + 1}';
    }
    return base;
  }

  static String _audioLabel(PlayerTrack t, int index) {
    final lang = t.language?.trim();
    final title = t.title?.trim();
    final codec = t.codec?.trim();
    String base;
    if (lang != null && lang.isNotEmpty) {
      base = _languageName(lang);
      if (title != null && title.isNotEmpty &&
          title.toLowerCase() != base.toLowerCase()) {
        base = '$base ($title)';
      }
    } else if (title != null && title.isNotEmpty) {
      base = title;
    } else if (codec != null && codec.isNotEmpty) {
      base = codec;
    } else {
      base = 'Audio ${index + 1}';
    }
    return base;
  }
}

// Aliases for convenience.
typedef TrackListBuilder = PlayerTrackBuilder;
typedef PlayerTracks = PlayerTrackBuilder;
