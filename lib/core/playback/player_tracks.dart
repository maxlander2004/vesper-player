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

  static const Set<String> _codecWords = <String>{
    'aac',
    'mp3',
    'ac3',
    'eac3',
    'opus',
    'dts',
    'pcm',
    'dd',
    'dd+',
  };

  static bool _isCodecWord(String? value) {
    if (value == null) return false;
    return _codecWords.contains(value.trim().toLowerCase());
  }

  static const Set<String> _languageNames = <String>{
    'english', 'japanese', 'spanish', 'french', 'german', 'italian',
    'portuguese', 'russian', 'korean', 'chinese', 'arabic', 'hindi',
    'turkish', 'polish', 'dutch', 'swedish', 'danish', 'norwegian',
    'finnish', 'czech', 'hungarian', 'romanian', 'thai', 'vietnamese',
    'indonesian', 'malay', 'hebrew', 'greek', 'ukrainian',
  };

  static bool _isLanguageLike(String value) {
    final v = value.trim().toLowerCase();
    if (v.isEmpty) return false;
    if (_languageNames.contains(v)) return true;
    return _languageNameKeys.contains(v);
  }

  static Set<String> get _languageNameKeys => _languageNameMap.keys.toSet();

  static Map<String, String> get _languageNameMap => const <String, String>{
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


  static String? selectedTrackId(List<PlayerTrack> tracks, String? selectedId) {
    for (final t in tracks) {
      if (t.id == selectedId) return selectedId;
    }
    return null;
  }

  static String _languageName(String code) {
    final key = code.trim().toLowerCase();
    final mapped = _languageNameMap[key];
    if (mapped != null) return mapped;
    if (_languageNames.contains(key)) {
      return key[0].toUpperCase() + key.substring(1);
    }
    return code.trim();
  }

  static String _subtitleLabel(PlayerTrack t, int index) {
    final lang = t.language?.trim();
    final title = t.title?.trim();
    String? langCode;
    if (lang != null && lang.isNotEmpty && !_isCodecWord(lang)) {
      langCode = lang;
    } else if (title != null && title.isNotEmpty &&
        !_isCodecWord(title) && _isLanguageLike(title)) {
      langCode = title;
    }
    if (langCode != null) {
      final name = _languageName(langCode);
      if (_isCodecWord(name)) {
        langCode = null;
      } else {
        String? extra;
        if (title != null &&
            title.isNotEmpty &&
            title.toLowerCase() != langCode.toLowerCase() &&
            title.toLowerCase() != name.toLowerCase() &&
            !_isCodecWord(title)) {
          extra = title;
        }
        if (extra != null) return '$name ($extra)';
        return name;
      }
    }
    if (title != null && title.isNotEmpty && !_isCodecWord(title)) {
      // Keep a useful non-codec title, but never a codec word.
      // (Language is still unknown, so this is a last resort.)
    }
    return 'Subtitle ${index + 1}';
  }

  static String _audioLabel(PlayerTrack t, int index) {
    final lang = t.language?.trim();
    final title = t.title?.trim();
    String? langCode;
    if (lang != null && lang.isNotEmpty && !_isCodecWord(lang)) {
      langCode = lang;
    } else if (title != null && title.isNotEmpty &&
        !_isCodecWord(title) && _isLanguageLike(title)) {
      langCode = title;
    }
    if (langCode != null) {
      final name = _languageName(langCode);
      if (!_isCodecWord(name)) {
        String? extra;
        if (title != null &&
            title.isNotEmpty &&
            title.toLowerCase() != langCode.toLowerCase() &&
            title.toLowerCase() != name.toLowerCase() &&
            !_isCodecWord(title)) {
          extra = title;
        }
        if (extra != null) return '$name ($extra)';
        return name;
      }
    }
    return 'Audio ${index + 1} (language not given)';
  }
}

// Aliases for convenience.
typedef TrackListBuilder = PlayerTrackBuilder;
typedef PlayerTracks = PlayerTrackBuilder;
