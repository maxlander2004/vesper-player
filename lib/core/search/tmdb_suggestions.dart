import 'dart:async';

import 'package:dio/dio.dart';

/// A single TMDB suggestion, search hit or trending entry.
class TmdbSuggestion {
  const TmdbSuggestion({
    required this.text,
    required this.mediaType,
    this.id,
    this.year,
    this.posterUrl,
  });

  final String text;

  /// `movie` or `tv`.
  final String mediaType;
  final int? id;
  final String? year;
  final String? posterUrl;
}

class TmdbSuggestionService {
  TmdbSuggestionService({required this.apiKey, Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 8),
            ));

  final String apiKey;
  final Dio _dio;

  /// Suggestions are cached for 6 hours; trending for the same window.
  static const Duration cacheWindow = Duration(hours: 6);

  final Map<String, ({List<TmdbSuggestion> items, DateTime time})> _cache =
      <String, ({List<TmdbSuggestion> items, DateTime time})>{};
  ({List<TmdbSuggestion> items, DateTime time})? _trendingCache;

  Timer? _debounce;
  CancelToken? _activeToken;

  bool get hasKey => apiKey.trim().isNotEmpty;

  void cancel() {
    _debounce?.cancel();
    _activeToken?.cancel();
  }

  /// Debounced multi-search used by the suggestions list. [onResult] receives
  /// the final list (empty on failure).
  void schedule(String query, void Function(List<TmdbSuggestion>) onResult) {
    _debounce?.cancel();
    _activeToken?.cancel();
    final q = query.trim();
    if (q.isEmpty || !hasKey) {
      onResult(const <TmdbSuggestion>[]);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      final items = await searchMulti(q);
      if (!(_activeToken?.isCancelled ?? false)) onResult(items);
    });
  }

  /// Open-ended lookup: suggestions want everything TMDB knows, not a page.
  Future<List<TmdbSuggestion>> searchMulti(String query) async {
    final q = query.trim();
    if (q.isEmpty || !hasKey) return const <TmdbSuggestion>[];
    final cached = _cache[q];
    if (cached != null &&
        DateTime.now().difference(cached.time) < cacheWindow) {
      return cached.items;
    }
    final token = CancelToken();
    _activeToken = token;
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        'https://api.themoviedb.org/3/search/multi',
        queryParameters: <String, dynamic>{
          'api_key': apiKey,
          'query': q,
          'include_adult': false,
        },
        cancelToken: token,
        options: Options(validateStatus: (s) => s != null && s < 500),
      );
      if (token.isCancelled) return const <TmdbSuggestion>[];
      final items = _parse(response.data?['results']);
      _cache[q] = (items: items, time: DateTime.now());
      return items;
    } on Object {
      return const <TmdbSuggestion>[];
    }
  }

  /// Daily trending titles, cached for 6 hours. Empty when offline or when the
  /// key is missing, which is how the empty state hides its chips.
  Future<List<TmdbSuggestion>> trending() async {
    final cached = _trendingCache;
    if (cached != null &&
        DateTime.now().difference(cached.time) < cacheWindow) {
      return cached.items;
    }
    if (!hasKey) return const <TmdbSuggestion>[];
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        'https://api.themoviedb.org/3/trending/all/day',
        queryParameters: <String, dynamic>{'api_key': apiKey},
        options: Options(validateStatus: (s) => s != null && s < 500),
      );
      final items = _parse(response.data?['results'])
          .where((e) => e.mediaType == 'movie' || e.mediaType == 'tv')
          .take(12)
          .toList(growable: false);
      _trendingCache = (items: items, time: DateTime.now());
      return items;
    } on Object {
      return const <TmdbSuggestion>[];
    }
  }

  List<TmdbSuggestion> _parse(Object? results) {
    final out = <TmdbSuggestion>[];
    final seen = <String>{};
    if (results is! List) return out;
    for (final raw in results) {
      if (raw is! Map) continue;
      final type = (raw['media_type'] ?? '').toString();
      if (type != 'movie' && type != 'tv') continue;
      final title = (raw['title'] ?? raw['name'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      if (!seen.add(title.toLowerCase())) continue;
      final date = (raw['release_date'] ?? raw['first_air_date'] ?? '').toString();
      final poster = (raw['poster_path'] ?? '').toString();
      out.add(TmdbSuggestion(
        text: title,
        mediaType: type,
        id: (raw['id'] as num?)?.toInt(),
        year: date.length >= 4 ? date.substring(0, 4) : null,
        posterUrl: poster.isEmpty
            ? null
            : 'https://image.tmdb.org/t/p/w185$poster',
      ));
    }
    return out;
  }
}

