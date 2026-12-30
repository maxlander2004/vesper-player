import 'dart:convert';

import '../db/app_database.dart';
import 'plugin.dart';

/// Bounded, persisted copy of each plugin's Home rows.
///
/// Memory is the fast path (a switch renders from [peek] in the same frame);
/// the `kv` row is what makes the first visit after a restart instant. Only
/// URLs are stored, never images, and the payload is capped so a plugin with a
/// huge feed cannot bloat the database.
class HomeCache {
  HomeCache._();

  static const int maxRows = 8;
  static const int maxItems = 20;
  static const String keyPrefix = 'home_cache:v2:';

  static final Map<String, List<HomeSection>> _memory =
      <String, List<HomeSection>>{};
  static bool _primed = false;

  /// Rows already known for [moduleId], or null when nothing is stored.
  static List<HomeSection>? peek(String moduleId) => _memory[moduleId];

  /// Loads every persisted row set into memory once, before the first build.
  static Future<void> prime(AppDatabase db) async {
    if (_primed) return;
    _primed = true;
    try {
      final all = await db.allSettings();
      for (final entry in all.entries) {
        if (!entry.key.startsWith(keyPrefix)) continue;
        final decoded = decode(entry.value);
        if (decoded != null) {
          _memory[entry.key.substring(keyPrefix.length)] = decoded;
        }
      }
    } catch (_) {
      // A corrupt cache is simply empty; the network path still runs.
    }
  }

  /// Stores [sections] in memory immediately and persists the bounded copy.
  static Future<void> save(
    AppDatabase db,
    String moduleId,
    List<HomeSection> sections,
  ) async {
    final bounded = bound(sections);
    _memory[moduleId] = bounded;
    try {
      await db.setSetting('$keyPrefix$moduleId', jsonEncode(encode(bounded)));
    } catch (_) {
      // Memory still serves this session even if the write fails.
    }
  }

  static List<HomeSection> bound(List<HomeSection> sections) => sections
      .take(maxRows)
      .map((section) => HomeSection(
            title: section.title,
            items: section.items.take(maxItems).toList(growable: false),
            error: section.error,
            url: section.url,
            status: section.status,
          ))
      .toList(growable: false);

  static List<Map<String, dynamic>> encode(List<HomeSection> sections) => [
        for (final section in sections)
          {
            'title': section.title,
            if (section.error != null) 'error': section.error,
            if (section.url != null) 'url': section.url,
            if (section.status != null) 'status': section.status,
            'items': [
              for (final item in section.items)
                {
                  'id': item.id,
                  'title': item.title,
                  'type': item.type,
                  if (item.poster != null) 'poster': item.poster,
                  if (item.backdrop != null) 'backdrop': item.backdrop,
                  if (item.genres.isNotEmpty) 'genres': item.genres,
                  if (item.rating != null) 'rating': item.rating,
                  if (item.year != null) 'year': item.year,
                  if (item.subtitle != null) 'subtitle': item.subtitle,
                  if (item.isLive) 'isLive': true,
                },
            ],
          },
      ];

  /// Decodes a stored payload, dropping malformed rows instead of throwing.
  static List<HomeSection>? decode(String raw) {
    try {
      final data = jsonDecode(raw);
      if (data is! List) return null;
      final sections = <HomeSection>[];
      for (final row in data) {
        if (row is! Map) continue;
        final title = (row['title'] ?? '').toString();
        final rawItems = row['items'];
        if (title.isEmpty || rawItems is! List) continue;
        final items = <ContentItem>[];
        for (final entry in rawItems) {
          if (entry is! Map) continue;
          final id = (entry['id'] ?? '').toString();
          final name = (entry['title'] ?? '').toString();
          if (id.isEmpty && name.isEmpty) continue;
          final genres = entry['genres'] is List
              ? (entry['genres'] as List).map((e) => e.toString()).toList()
              : const <String>[];
          final rating = entry['rating'];
          final year = entry['year'];
          items.add(ContentItem(
            id: id,
            title: name,
            type: (entry['type'] ?? 'movie').toString(),
            poster: entry['poster']?.toString(),
            backdrop: entry['backdrop']?.toString(),
            genres: genres,
            rating: rating is num ? rating.toDouble() : null,
            year: year is num ? year.toInt() : int.tryParse('$year'),
            subtitle: entry['subtitle']?.toString(),
            isLive: entry['isLive'] == true,
          ));
        }
        final error = row['error']?.toString();
        final url = row['url']?.toString();
        final rawStatus = row['status'];
        final status = rawStatus is num
            ? rawStatus.toInt()
            : int.tryParse('${rawStatus ?? ''}');
        if (items.isNotEmpty || (error != null && error.isNotEmpty)) {
          sections.add(HomeSection(
            title: title,
            items: items,
            error: error,
            url: url,
            status: status,
          ));
        }
      }
      return sections.isEmpty ? null : sections;
    } catch (_) {
      return null;
    }
  }

  /// Test-only reset.
  static void clearForTest() {
    _memory.clear();
    _primed = false;
  }
}
