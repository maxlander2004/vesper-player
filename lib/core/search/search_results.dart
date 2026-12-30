/// Pure helpers for Search: relevance ranking, addon filtering, cover lookup
/// and short error text. Kept separate from the widget so every rule can be
/// tested with fake items and no network.
library;

import '../models.dart';
import '../search/search_text.dart';

/// Normalised title with a trailing "(YYYY)" removed.
String searchBaseTitle(String title) {
  return normalizeSearchText(
    title.replaceAll(RegExp(r'\s*\(\s*(19|20)\d{2}\s*\)\s*$'), ''),
  );
}

String? searchItemYear(MediaItem item) {
  final payload = item.payload;
  for (final key in const [
    'year',
    'releaseDate',
    'release_date',
    'firstAirDate',
    'first_air_date',
  ]) {
    final match = RegExp(r'(19|20)\d{2}').firstMatch('${payload[key] ?? ''}');
    if (match != null) return match.group(0);
  }
  final inTitle = RegExp(r'\(((?:19|20)\d{2})\)\s*$').firstMatch(item.title);
  if (inTitle != null) return inTitle.group(1);
  final inSubtitle =
      RegExp(r'(19|20)\d{2}').firstMatch(item.subtitle ?? '');
  return inSubtitle?.group(0);
}

/// `movie` or `series`, or empty when the item does not say.
String searchItemType(MediaItem item) {
  final payload = item.payload;
  final raw = (payload['type'] ??
          payload['contentType'] ??
          payload['mediaType'] ??
          payload['media_type'] ??
          '')
      .toString()
      .trim()
      .toLowerCase();
  if (raw == 'movie' || raw == 'film') return 'movie';
  if (raw == 'series' ||
      raw == 'tv' ||
      raw == 'show' ||
      raw == 'tvshow' ||
      raw == 'anime') {
    return 'series';
  }
  if (payload['isMovie'] == true) return 'movie';
  if (payload['isSeries'] == true || payload['isTV'] == true) return 'series';
  return '';
}

/// Query year, if the user typed one.
String? queryYearOf(String query) {
  final match = RegExp(r'\b((?:19|20)\d{2})\b').firstMatch(query);
  return match?.group(1);
}

/// Query without a year token, normalised.
String searchQueryText(String query) {
  final withoutYear =
      query.replaceAll(RegExp(r'\b(?:19|20)\d{2}\b'), ' ').trim();
  final base = withoutYear.isEmpty ? query : withoutYear;
  return normalizeSearchText(base);
}

/// 0 exact, 1 starts with, 2 contains, 3 no title match.
int titleMatchRank(MediaItem item, String query) {
  final q = searchQueryText(query);
  if (q.isEmpty) return 0;
  final names = <String>{
    searchBaseTitle(item.title),
    if ((item.payload['alternativeTitles'] as Object?) is List)
      for (final alt in item.payload['alternativeTitles'] as List)
        searchBaseTitle(alt.toString()),
    if ((item.payload['original_title'] ?? item.payload['original_name'])
        is Object)
      searchBaseTitle(
        '${item.payload['original_title'] ?? item.payload['original_name'] ?? ''}',
      ),
  }..removeWhere((name) => name.isEmpty);
  if (names.isEmpty) return 3;
  if (names.contains(q)) return 0;
  if (names.any((name) => name.startsWith(q))) return 1;
  if (names.any((name) => name.contains(q))) return 2;
  return 3;
}

/// Negative when [a] should be shown before [b].
int compareSearchItems(
  MediaItem a,
  MediaItem b,
  String query, {
  String preferredType = '',
}) {
  final aRank = titleMatchRank(a, query);
  final bRank = titleMatchRank(b, query);
  if (aRank != bRank) return aRank - bRank;

  // Type tie-breaker: when the user filtered by type, matching items first.
  final wantedType = _normalizeType(preferredType);
  if (wantedType.isNotEmpty) {
    final aType = searchItemType(a);
    final bType = searchItemType(b);
    final aMatch = aType == wantedType ? 0 : 1;
    final bMatch = bType == wantedType ? 0 : 1;
    if (aMatch != bMatch) return aMatch - bMatch;
  }

  // Year tie-breaker: a query year wins, otherwise a known year beats none.
  final qYear = queryYearOf(query);
  final aYear = int.tryParse(searchItemYear(a) ?? '');
  final bYear = int.tryParse(searchItemYear(b) ?? '');
  if (qYear != null) {
    final wanted = int.tryParse(qYear);
    final aMatch = aYear != null && wanted != null && aYear == wanted ? 0 : 1;
    final bMatch = bYear != null && wanted != null && bYear == wanted ? 0 : 1;
    if (aMatch != bMatch) return aMatch - bMatch;
  } else {
    final aKnown = aYear != null ? 0 : 1;
    final bKnown = bYear != null ? 0 : 1;
    if (aKnown != bKnown) return aKnown - bKnown;
  }

  // For an exact title match with a known year on both sides, the newer
  // title is the more likely one.
  if (aRank == 0 && aYear != null && bYear != null && aYear != bYear) {
    return bYear.compareTo(aYear);
  }

  // Keep the module's original order when everything else is equal.
  final aIndex = (a.payload['_searchIndex'] as num?)?.toInt() ?? 0;
  final bIndex = (b.payload['_searchIndex'] as num?)?.toInt() ?? 0;
  if (aIndex != bIndex) return aIndex - bIndex;
  final byTitle = normalizeSearchText(a.title).compareTo(
    normalizeSearchText(b.title),
  );
  if (byTitle != 0) return byTitle;
  return a.id.compareTo(b.id);
}

String _normalizeType(String type) {
  final t = type.trim().toLowerCase();
  if (t == 'movie') return 'movie';
  if (t == 'series' || t == 'tv' || t == 'anime') return 'series';
  return '';
}

/// Addon results are kept only when the title contains every word the user
/// typed. Type and year also filter when they are known on both sides.
List<MediaItem> filterAddonItems(
  List<MediaItem> items,
  String query, {
  String preferredType = '',
  int? year,
}) {
  final q = searchQueryText(query).split(' ').where((w) => w.isNotEmpty);
  if (q.isEmpty) return List<MediaItem>.from(items);
  final qYear = year ?? int.tryParse(queryYearOf(query) ?? '');
  final wantedType = _normalizeType(preferredType);
  final out = <MediaItem>[];
  for (final item in items) {
    final title = searchBaseTitle(item.title);
    if (title.isEmpty) continue;
    final titleWords = title.split(' ');
    final allWords = q.every(
      (word) => titleWords.any((w) => w == word || w.startsWith(word)),
    );
    if (!allWords) continue;
    final itemType = searchItemType(item);
    if (wantedType.isNotEmpty &&
        itemType.isNotEmpty &&
        itemType != wantedType) {
      continue;
    }
    final itemYear = int.tryParse(searchItemYear(item) ?? '');
    if (qYear != null &&
        itemYear != null &&
        (itemYear - qYear).abs() > 1) {
      continue;
    }
    out.add(item);
  }
  out.sort((a, b) => compareSearchItems(
        a,
        b,
        query,
        preferredType: preferredType,
      ));
  return out;
}

/// Short, fixed error text for a Search row.
String shortSearchReason(Object? error, {int? status}) {
  final raw = error?.toString() ?? '';
  final lower = raw.toLowerCase();
  final code = status ?? _statusCode(lower);
  if (code == 401 ||
      code == 403 ||
      code == 429 ||
      code == 451 ||
      lower.contains('forbidden') ||
      lower.contains('blocked') ||
      lower.contains('rate limit') ||
      lower.contains('too many requests') ||
      lower.contains('cloudflare') ||
      lower.contains('just a moment') ||
      lower.contains('busy') ||
      lower.contains('unauthorized')) {
    return 'Provider is busy, try again.';
  }
  if (lower.contains('timeout') ||
      lower.contains('timed out') ||
      code == 408 ||
      code == 504) {
    return 'Timed out';
  }
  if (lower.contains('http 0') ||
      lower.contains('cannot reach') ||
      lower.contains('unreachable') ||
      lower.contains('host lookup') ||
      lower.contains('connection') ||
      lower.contains('socket') ||
      lower.contains('network') ||
      lower.contains('failed host lookup') ||
      lower.contains('transport')) {
    return 'Cannot reach the server';
  }
  if (lower.contains('no stream') || lower.contains('no sources')) {
    return 'No results';
  }
  if (raw.isEmpty) return 'No results';
  return raw.length > 120 ? '${raw.substring(0, 120)}…' : raw;
}

int? _statusCode(String lower) {
  final match =
      RegExp(r'(?:http|status)\s*[: ]?\s*(\d{3})\b').firstMatch(lower);
  if (match == null) return null;
  final value = int.tryParse(match.group(1) ?? '');
  return value == null || value == 0 ? null : value;
}

/// One selected module as shown on the debug line.
class SearchDebugModule {
  const SearchDebugModule({
    required this.name,
    required this.count,
    this.error,
    this.loading = false,
  });

  final String name;
  final int count;
  final String? error;
  final bool loading;
}

/// Every selected module is listed, so a hidden or failed module can never be
/// silent again. Example:
/// `debug: MovieDB 20 · Movy 0 (Timed out) · XStream 20 · first result 52 ms`
String formatSearchDebugLine(
  List<SearchDebugModule> modules, {
  int firstResultMs = -1,
}) {
  final parts = <String>[];
  for (final module in modules) {
    final label = module.name.trim().isEmpty ? 'Module' : module.name.trim();
    if (module.loading) {
      parts.add('$label searching');
    } else if (module.error != null && module.error!.trim().isNotEmpty) {
      parts.add('$label ${module.count} (${module.error!.trim()})');
    } else if (module.count == 0) {
      parts.add('$label 0 (No results)');
    } else {
      parts.add('$label ${module.count}');
    }
  }
  final timing = firstResultMs >= 0 ? 'first result $firstResultMs ms' : '';
  final body = parts.join(' · ');
  if (body.isEmpty) return timing.isEmpty ? 'debug: no modules selected' : 'debug: $timing';
  if (timing.isEmpty) return 'debug: $body';
  return 'debug: $body · $timing';
}

/// `MediaItem` with a filled poster and its original fields intact.
MediaItem withPoster(MediaItem item, String poster) {
  return MediaItem(
    id: item.id,
    title: item.title,
    subtitle: item.subtitle,
    poster: poster,
    payload: item.payload,
    isLive: item.isLive,
  );
}
