import 'package:material_ui/material_ui.dart';

import '../models.dart';

/// A single piece of content shown on the Home screen.
///
/// Richer than [MediaItem]: carries the fields the Netflix-style Home needs
/// (backdrop, genres, rating, year) so a plugin can return fully populated
/// rows without the UI having to dig into payload maps.
class ContentItem {
  const ContentItem({
    required this.id,
    required this.title,
    this.type = 'movie',
    this.poster,
    this.backdrop,
    this.genres = const <String>[],
    this.rating,
    this.year,
    this.subtitle,
    this.isLive = false,
  });

  final String id;
  final String title;

  /// "movie" | "series" | "anime".
  final String type;
  final String? poster;
  final String? backdrop;
  final List<String> genres;
  final double? rating;
  final int? year;
  final String? subtitle;

  /// True for a live TV channel. Tapping it starts playback directly instead
  /// of opening a detail page.
  final bool isLive;

  bool get isSeries => type == 'series' || type == 'anime';
}

/// Maps a flat [MediaItem] (what Contract V4 produces) into a [ContentItem].
ContentItem contentFromMedia(MediaItem item) {
  final payload = item.payload;
  final type = (payload['type'] ?? payload['contentType'] ?? 'movie')
      .toString()
      .toLowerCase();
  final genres = payload['genres'] is List
      ? (payload['genres'] as List).map((e) => e.toString()).toList()
      : (payload['genre'] is String
          ? (payload['genre'] as String).split(',').map((e) => e.trim()).toList()
          : const <String>[]);
  final rating = (payload['rating'] ?? payload['score']) is num
      ? (payload['rating'] ?? payload['score']) as num
      : num.tryParse('${payload['rating'] ?? payload['score'] ?? ''}');
  final year = payload['year'] is num
      ? (payload['year'] as num).toInt()
      : int.tryParse('${payload['year'] ?? item.subtitle ?? ''}');
  return ContentItem(
    id: item.id,
    title: item.title,
    type: type.isEmpty ? 'movie' : type,
    poster: item.poster,
    backdrop: (payload['backdrop'] ?? payload['image'])?.toString(),
    genres: genres,
    rating: rating?.toDouble(),
    year: year,
    subtitle: item.subtitle,
    isLive: item.isLive ||
        payload['isLive'] == true ||
        payload['live'] == true,
  );
}

/// One horizontally scrolling row on Home.
class HomeSection {
  const HomeSection({
    required this.title,
    required this.items,
    this.error,
    this.url,
    this.status,
  });

  final String title;
  final List<ContentItem> items;

  /// Short real reason when this one row failed while other rows worked.
  final String? error;

  /// The request URL and HTTP status (or null) for the Home debug line.
  final String? url;
  final int? status;

  bool get failed => error != null && items.isEmpty;
}

/// A content source. The Home screen only ever talks to this interface, so
/// adding a new source never requires editing the Home UI.
abstract class Plugin {
  String get id;
  String get name;
  IconData get icon;

  /// Content types this plugin can return from search, e.g. 'movie', 'series',
  /// 'anime'. Safe default keeps existing plugins working.
  Set<String> get supportedTypes => const {'movie', 'series'};

  /// Preferred language code for search/suggestions.
  String get lang => 'en';

  /// Whether the plugin can answer a quick (single-page) search.
  bool get hasQuickSearch => true;

  /// Returns the sections this plugin wants on Home. May be slow (network);
  /// callers show skeleton loaders while it resolves.
  Future<List<HomeSection>> getHomeSections();

  /// Search this plugin. Default delegates to nothing (empty) so plugins that
  /// only implement the runtime keep working; ModulePlugin overrides this.
  Future<List<MediaItem>> search(String query, {int page = 1}) async => const <MediaItem>[];
}
