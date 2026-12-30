/// One title matcher used by search routing, backup sources, play, download
/// and Continue Watching. Unicode letters and numbers are kept on purpose.
library;

import 'models.dart';

class TitleIdentity {
  const TitleIdentity({
    required this.title,
    this.alternativeTitles = const <String>[],
    this.year,
    this.type,
    this.isAnimation,
    this.tmdbId = '',
    this.imdbId = '',
  });

  final String title;
  final List<String> alternativeTitles;
  final int? year;
  final String? type;
  final bool? isAnimation;
  final String tmdbId;
  final String imdbId;

  factory TitleIdentity.fromMediaItem(MediaItem item, {String? type}) {
    final p = item.payload;
    final payloadType = (p['type'] ?? p['contentType'] ?? p['mediaType'] ?? '')
        .toString()
        .trim();
    final year = _yearFrom(p['year'] ??
        p['releaseDate'] ??
        p['release_date'] ??
        p['firstAirDate'] ??
        item.subtitle);
    final alts = <String>[];
    for (final key in const ['alternativeTitles', 'alternative_titles', 'titles']) {
      final raw = p[key];
      if (raw is List) {
        for (final value in raw) {
          final text = value.toString().trim();
          if (text.isNotEmpty) alts.add(text);
        }
      }
    }
    return TitleIdentity(
      title: item.title,
      alternativeTitles: alts,
      year: year,
      type: type ?? (payloadType.isEmpty ? null : normalizeMediaType(payloadType)),
      isAnimation: _boolFrom(p['isAnimation'] ?? p['animation']),
      tmdbId: _idFrom(p, const ['tmdbId', 'tmdb_id']),
      imdbId: _idFrom(p, const ['imdbId', 'imdb_id']),
    );
  }
}

int? _yearFrom(Object? value) {
  final text = value?.toString() ?? '';
  final match = RegExp(r'(19|20)\d{2}').firstMatch(text);
  return match == null ? null : int.tryParse(match.group(0)!);
}

bool? _boolFrom(Object? value) {
  if (value == null) return null;
  if (value is bool) return value;
  final text = value.toString().toLowerCase();
  if (text == 'true' || text == '1' || text == 'yes') return true;
  if (text == 'false' || text == '0' || text == 'no') return false;
  return null;
}

String _idFrom(Map<String, dynamic> payload, List<String> keys) {
  for (final key in keys) {
    final value = payload[key]?.toString().trim() ?? '';
    if (value.isNotEmpty) return value;
  }
  return '';
}

/// `movie` or `series`, or null when the module does not say.
String? normalizeMediaType(String? value) {
  final text = (value ?? '').trim().toLowerCase();
  if (text.isEmpty) return null;
  if (text == 'movie' || text == 'film' || text == 'movies') return 'movie';
  if (text.contains('series') ||
      text == 'tv' ||
      text == 'show' ||
      text == 'tvshow' ||
      text == 'anime' ||
      text == 'ova' ||
      text == 'ona') {
    return 'series';
  }
  if (text == 'video') return null;
  return text;
}

/// Exact normalised title: lower case, punctuation removed, Unicode letters
/// and numbers kept. "Avatar: The Last Airbender" -> "avatar the last airbender".
bool _isLetterOrNumber(int r) {
  if (r >= 0x30 && r <= 0x39) return true; // 0-9
  if (r >= 0x41 && r <= 0x5A) return true; // A-Z
  if (r >= 0x61 && r <= 0x7A) return true; // a-z
  if (r >= 0x00C0 && r <= 0x024F) return true; // Latin extended
  if (r >= 0x0400 && r <= 0x04FF) return true; // Cyrillic
  if (r >= 0x0590 && r <= 0x05FF) return true; // Hebrew
  if (r >= 0x0600 && r <= 0x06FF) return true; // Arabic
  if (r >= 0x0900 && r <= 0x097F) return true; // Devanagari
  if (r >= 0x0E00 && r <= 0x0E7F) return true; // Thai
  if (r >= 0x3040 && r <= 0x30FF) return true; // Hiragana, Katakana
  if (r >= 0x3400 && r <= 0x9FFF) return true; // CJK
  if (r >= 0xAC00 && r <= 0xD7AF) return true; // Hangul
  return false;
}

String normalizeTitle(String value) {
  final lower = value.toLowerCase();
  final buffer = StringBuffer();
  var lastSpace = false;
  for (final rune in lower.runes) {
    if (_isLetterOrNumber(rune)) {
      buffer.write(String.fromCharCode(rune));
      lastSpace = false;
    } else if (!lastSpace && buffer.isNotEmpty) {
      buffer.write(' ');
      lastSpace = true;
    }
  }
  return buffer.toString().trim();
}

/// Base title with a trailing "(YYYY)" removed.
String stripYearFromTitle(String value) {
  return value
      .replaceAll(RegExp(r'\s*\(\s*(19|20)\d{2}\s*\)\s*$'), '')
      .trim();
}

int? yearFromTitle(String value) {
  final match = RegExp(r'\(\s*((?:19|20)\d{2})\s*\)\s*$').firstMatch(value);
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// True only when the two titles have the same identity.
///
/// IDs win when both sides have one. Otherwise the titles must be exactly
/// equal after normalisation (or be a listed alternative title), the media
/// types must agree, the animation status must agree when known, and the years
/// must be within one when both are known.
bool sameTitle(TitleIdentity a, TitleIdentity b) {
  if (a.tmdbId.isNotEmpty && b.tmdbId.isNotEmpty) return a.tmdbId == b.tmdbId;
  if (a.imdbId.isNotEmpty && b.imdbId.isNotEmpty) return a.imdbId == b.imdbId;

  final typeA = normalizeMediaType(a.type);
  final typeB = normalizeMediaType(b.type);
  if (typeA != null && typeB != null && typeA != typeB) return false;

  if (a.isAnimation != null &&
      b.isAnimation != null &&
      a.isAnimation != b.isAnimation) {
    return false;
  }

  if (a.year != null && b.year != null && (a.year! - b.year!).abs() > 1) {
    return false;
  }

  final namesA = <String>{
    normalizeTitle(stripYearFromTitle(a.title)),
    ...a.alternativeTitles.map((t) => normalizeTitle(stripYearFromTitle(t))),
  }..removeWhere((t) => t.isEmpty);
  final namesB = <String>{
    normalizeTitle(stripYearFromTitle(b.title)),
    ...b.alternativeTitles.map((t) => normalizeTitle(stripYearFromTitle(t))),
  }..removeWhere((t) => t.isEmpty);
  if (namesA.isEmpty || namesB.isEmpty) return false;
  return namesA.any(namesB.contains);
}

/// Strict form: title, year and type must all match exactly. Used when
/// offering a source from another module on a title page, so two different
/// titles that merely share a word can never be merged.
bool sameTitleExact(TitleIdentity a, TitleIdentity b) {
  if (a.tmdbId.isNotEmpty && b.tmdbId.isNotEmpty) return a.tmdbId == b.tmdbId;
  if (a.imdbId.isNotEmpty && b.imdbId.isNotEmpty) return a.imdbId == b.imdbId;

  final typeA = normalizeMediaType(a.type);
  final typeB = normalizeMediaType(b.type);
  if (typeA == null || typeB == null || typeA != typeB) return false;
  if (a.year == null || b.year == null || a.year != b.year) return false;

  if (a.isAnimation != null &&
      b.isAnimation != null &&
      a.isAnimation != b.isAnimation) {
    return false;
  }

  final namesA = <String>{
    normalizeTitle(stripYearFromTitle(a.title)),
    ...a.alternativeTitles.map((t) => normalizeTitle(stripYearFromTitle(t))),
  }..removeWhere((t) => t.isEmpty);
  final namesB = <String>{
    normalizeTitle(stripYearFromTitle(b.title)),
    ...b.alternativeTitles.map((t) => normalizeTitle(stripYearFromTitle(t))),
  }..removeWhere((t) => t.isEmpty);
  if (namesA.isEmpty || namesB.isEmpty) return false;
  return namesA.any(namesB.contains);
}

/// Convenience form for plain strings. Year and type are optional; when both
/// years are known they must be within one. Empty titles never match.
bool titlesSame(
  String a,
  String b, {
  int? yearA,
  int? yearB,
  String? typeA,
  String? typeB,
}) {
  return sameTitle(
    TitleIdentity(
      title: a,
      year: yearA ?? yearFromTitle(a),
      type: typeA,
    ),
    TitleIdentity(
      title: b,
      year: yearB ?? yearFromTitle(b),
      type: typeB,
    ),
  );
}

/// True when an episode is the requested season and number. Season 0 is
/// treated as season 1, which some modules use for flat lists.
bool sameEpisode(Episode episode, int season, int number) {
  if (episode.number != number) return false;
  final s = episode.season <= 0 ? 1 : episode.season;
  return s == season;
}
