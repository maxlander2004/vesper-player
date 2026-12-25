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
  });

  final String id;
  final PlayerTrackKind kind;
  final String? language;
  final String? title;
  final String? channels;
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

  static String? selectedTrackId(List<PlayerTrack> tracks, String? selectedId) {
    for (final t in tracks) {
      if (t.id == selectedId) return selectedId;
    }
    return null;
  }

  static String _subtitleLabel(PlayerTrack t, int index) {
    final lang = t.language?.trim();
    final title = t.title?.trim();
    if (lang != null && lang.isNotEmpty && title != null && title.isNotEmpty) {
      return '$lang - $title';
    }
    if (lang != null && lang.isNotEmpty) return lang;
    if (title != null && title.isNotEmpty) return title;
    return 'Subtitle ${index + 1}';
  }

  static String _audioLabel(PlayerTrack t, int index) {
    final lang = t.language?.trim();
    final title = t.title?.trim();
    final channels = t.channels?.trim();
    var base = '';
    if (lang != null && lang.isNotEmpty && title != null && title.isNotEmpty) {
      base = '$lang - $title';
    } else if (lang != null && lang.isNotEmpty) {
      base = lang;
    } else if (title != null && title.isNotEmpty) {
      base = title;
    } else {
      base = 'Audio ${index + 1}';
    }
    if (channels != null && channels.isNotEmpty) {
      base = '$base ($channels)';
    }
    return base;
  }
}

// Aliases for convenience.
typedef TrackListBuilder = PlayerTrackBuilder;
typedef PlayerTracks = PlayerTrackBuilder;
