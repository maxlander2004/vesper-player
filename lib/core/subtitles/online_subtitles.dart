import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Search request for online subtitles.
class OnlineSubtitleQuery {
  const OnlineSubtitleQuery({
    required this.title,
    this.year,
    this.season,
    this.episode,
    this.language = 'en',
    this.imdbId,
    this.tmdbId,
  });

  final String title;
  final int? year;
  final int? season;
  final int? episode;
  final String language;
  final String? imdbId;
  final String? tmdbId;
}

/// One subtitle found online.
class OnlineSubtitleResult {
  const OnlineSubtitleResult({
    required this.source,
    required this.language,
    required this.name,
    required this.format,
    required this.downloadUrl,
    this.downloads,
    this.rating,
  });

  final String source;
  final String language;
  final String name;
  final String format;
  final String downloadUrl;
  final int? downloads;
  final double? rating;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'source': source,
        'language': language,
        'name': name,
        'format': format,
        'downloadUrl': downloadUrl,
        if (downloads != null) 'downloads': downloads,
        if (rating != null) 'rating': rating,
      };

  factory OnlineSubtitleResult.fromJson(Map<String, dynamic> json) {
    return OnlineSubtitleResult(
      source: (json['source'] ?? '').toString(),
      language: (json['language'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      format: (json['format'] ?? '').toString(),
      downloadUrl: (json['downloadUrl'] ?? '').toString(),
      downloads: (json['downloads'] as num?)?.toInt(),
      rating: (json['rating'] as num?)?.toDouble(),
    );
  }
}

/// A subtitle saved on the phone.
class DownloadedSubtitle {
  const DownloadedSubtitle({
    required this.path,
    required this.language,
    required this.label,
  });

  final String path;
  final String language;
  final String label;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'path': path,
        'language': language,
        'label': label,
      };

  factory DownloadedSubtitle.fromJson(Map<String, dynamic> json) {
    return DownloadedSubtitle(
      path: (json['path'] ?? '').toString(),
      language: (json['language'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
    );
  }
}

/// Online subtitle search and download helpers.
class OnlineSubtitleService {
  OnlineSubtitleService({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  static const Set<String> supportedFormats = <String>{
    'srt',
    'ass',
    'vtt',
    'sub',
  };

  /// Default language: phone language, then [fallback], then English.
  static String defaultLanguageCode({String? appLanguage, String? phoneLanguage}) {
    final phone = _cleanLanguage(phoneLanguage);
    if (phone != null) return phone;
    final app = _cleanLanguage(appLanguage);
    if (app != null) return app;
    return 'en';
  }

  static String? _cleanLanguage(String? value) {
    if (value == null) return null;
    final v = value.trim().toLowerCase();
    if (v.isEmpty) return null;
    // Accept "en", "en-US", "en_US".
    final code = v.split(RegExp(r'[-_]')).first;
    if (code.length != 2) return null;
    return code;
  }

  /// Search all available sources. A failure in one source does not stop the
  /// others.
  Future<List<OnlineSubtitleResult>> search(OnlineSubtitleQuery query) async {
    final out = <OnlineSubtitleResult>[];
    // MySubs: no key needed.
    try {
      out.addAll(await _searchMySubs(query));
    } catch (_) {
      // Ignore: try the other sources.
    }
    // LibreSubs: no key needed, but it wants an IMDb/TMDB id.
    final id = query.imdbId ?? query.tmdbId;
    if (id != null && id.trim().isNotEmpty) {
      try {
        out.addAll(await _searchLibreSubs(query, id.trim()));
      } catch (_) {
        // Ignore: MySubs may still have results.
      }
    }
    return out;
  }

  Future<List<OnlineSubtitleResult>> _searchMySubs(
    OnlineSubtitleQuery query,
  ) async {
    final titleUri = buildMySubsTitleSearchUri(query.title);
    final titleResp = await _dio.getUri(
      titleUri,
      options: Options(
        headers: const <String, String>{
          'Accept': 'application/json',
          'User-Agent': 'Vesper Player',
        },
      ),
    );
    final titleBody = _bodyToString(titleResp.data);
    final titles = parseMySubsTitleSearch(titleBody);
    final best = pickMySubsTitle(titles, query.title, query.year);
    if (best == null) return const <OnlineSubtitleResult>[];
    final slug = (best['slug'] ?? best['id'] ?? '').toString();
    if (slug.isEmpty) return const <OnlineSubtitleResult>[];
    final subsUri = buildMySubsSubtitlesUri(
      slug: slug,
      language: query.language,
      season: query.season,
      episode: query.episode,
    );
    final subsResp = await _dio.getUri(
      subsUri,
      options: Options(
        headers: const <String, String>{
          'Accept': 'application/json',
          'User-Agent': 'Vesper Player',
        },
      ),
    );
    final subsBody = _bodyToString(subsResp.data);
    return parseMySubsSubtitles(subsBody);
  }

  Future<List<OnlineSubtitleResult>> _searchLibreSubs(
    OnlineSubtitleQuery query,
    String id,
  ) async {
    final uri = buildLibreSubsSearchUri(
      id: id,
      language: query.language,
      season: query.season,
      episode: query.episode,
    );
    final resp = await _dio.getUri(
      uri,
      options: Options(
        headers: const <String, String>{
          'Accept': 'application/json',
          'User-Agent': 'Vesper Player',
        },
      ),
    );
    final body = _bodyToString(resp.data);
    return parseLibreSubs(body);
  }

  static String _bodyToString(dynamic data) {
    if (data is String) return data;
    return jsonEncode(data);
  }

  // ---------------- MySubs ----------------

  static Uri buildMySubsTitleSearchUri(String title) {
    return Uri.https('mysubs.org', '/api/v1/search', <String, String>{
      'q': title,
    });
  }

  static List<Map<String, dynamic>> parseMySubsTitleSearch(String body) {
    final json = jsonDecode(body);
    final data = (json is Map<String, dynamic>) ? json['data'] : null;
    if (data is! List) return const <Map<String, dynamic>>[];
    return data
        .whereType<Map<String, dynamic>>()
        .toList(growable: false);
  }

  static Map<String, dynamic>? pickMySubsTitle(
    List<Map<String, dynamic>> titles,
    String title,
    int? year,
  ) {
    if (titles.isEmpty) return null;
    final wanted = _normalizeTitle(title);
    // Exact title match first.
    for (final t in titles) {
      if (_normalizeTitle((t['name'] ?? '').toString()) == wanted) {
        if (year == null || (t['year'] as num?)?.toInt() == year) {
          return t;
        }
      }
    }
    // Title match without year.
    for (final t in titles) {
      if (_normalizeTitle((t['name'] ?? '').toString()) == wanted) {
        return t;
      }
    }
    // Contains match.
    for (final t in titles) {
      final name = _normalizeTitle((t['name'] ?? '').toString());
      if (name.contains(wanted) || wanted.contains(name)) {
        if (year == null || (t['year'] as num?)?.toInt() == year) {
          return t;
        }
      }
    }
    return titles.first;
  }

  static Uri buildMySubsSubtitlesUri({
    required String slug,
    String? language,
    int? season,
    int? episode,
  }) {
    final params = <String, String>{};
    if (language != null && language.trim().isNotEmpty) {
      params['lang'] = language.trim();
    }
    if (season != null && season > 0) {
      params['season'] = season.toString();
    }
    if (episode != null && episode > 0) {
      params['episode'] = episode.toString();
    }
    return Uri.https('mysubs.org', '/api/v1/titles/$slug/subtitles', params);
  }

  static List<OnlineSubtitleResult> parseMySubsSubtitles(String body) {
    final json = jsonDecode(body);
    final data = (json is Map<String, dynamic>) ? json['data'] : null;
    if (data is! List) return const <OnlineSubtitleResult>[];
    final out = <OnlineSubtitleResult>[];
    for (final raw in data) {
      if (raw is! Map<String, dynamic>) continue;
      final language = (raw['language'] is Map<String, dynamic>)
          ? (raw['language'] as Map<String, dynamic>)['code']?.toString() ?? ''
          : (raw['language'] ?? '').toString();
      final file = raw['file'] is Map<String, dynamic>
          ? raw['file'] as Map<String, dynamic>
          : const <String, dynamic>{};
      final urls = raw['urls'] is Map<String, dynamic>
          ? raw['urls'] as Map<String, dynamic>
          : const <String, dynamic>{};
      final format = (file['format'] ?? '').toString().toLowerCase();
      final downloadUrl = (urls['srt'] ??
              urls['vtt'] ??
              urls['download'] ??
              '')
          .toString();
      if (downloadUrl.isEmpty) continue;
      final votes = raw['votes'] is Map<String, dynamic>
          ? raw['votes'] as Map<String, dynamic>
          : const <String, dynamic>{};
      final up = (votes['up'] as num?)?.toInt();
      final down = (votes['down'] as num?)?.toInt();
      out.add(OnlineSubtitleResult(
        source: 'MySubs',
        language: language.isEmpty ? 'und' : language,
        name: (raw['uploader'] ?? file['name'] ?? 'Subtitle').toString(),
        format: format.isEmpty ? _formatFromUrl(downloadUrl) : format,
        downloads: (raw['download_count'] as num?)?.toInt(),
        rating: (up != null) ? (up - (down ?? 0)).toDouble() : null,
        downloadUrl: downloadUrl,
      ));
    }
    return out;
  }

  // ---------------- LibreSubs ----------------

  static Uri buildLibreSubsSearchUri({
    required String id,
    String? language,
    int? season,
    int? episode,
  }) {
    final params = <String, String>{'id': id};
    if (language != null && language.trim().isNotEmpty) {
      params['language'] = language.trim();
    }
    if (season != null && season > 0) {
      params['season'] = season.toString();
    }
    if (episode != null && episode > 0) {
      params['episode'] = episode.toString();
    }
    return Uri.https('subs.afterstream.org', '/search', params);
  }

  static List<OnlineSubtitleResult> parseLibreSubs(String body) {
    final json = jsonDecode(body);
    if (json is! List) return const <OnlineSubtitleResult>[];
    final out = <OnlineSubtitleResult>[];
    for (final raw in json) {
      if (raw is! Map<String, dynamic>) continue;
      final url = (raw['url'] ?? '').toString();
      if (url.isEmpty) continue;
      out.add(OnlineSubtitleResult(
        source: 'LibreSubs',
        language: (raw['language'] ?? 'und').toString(),
        name: (raw['media'] ?? raw['source'] ?? 'Subtitle').toString(),
        format: (raw['format'] ?? _formatFromUrl(url)).toString().toLowerCase(),
        downloads: null,
        rating: null,
        downloadUrl: url,
      ));
    }
    return out;
  }

  // ---------------- download + cleanup ----------------

  /// Download one subtitle, unpack gzip/zip, and save it as a supported file.
  Future<File> download(OnlineSubtitleResult result, String storageKey) async {
    final resp = await _dio.get<List<int>>(
      result.downloadUrl,
      options: Options(
        responseType: ResponseType.bytes,
        headers: const <String, String>{'User-Agent': 'Vesper Player'},
      ),
    );
    var bytes = Uint8List.fromList(resp.data ?? const <int>[]);
    // gzip
    if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
      bytes = Uint8List.fromList(gzip.decode(bytes));
    }
    // zip
    String? innerName;
    if (bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4b) {
      final archive = ZipDecoder().decodeBytes(bytes);
      ArchiveFile? chosen;
      for (final f in archive.files) {
        if (!f.isFile) continue;
        if (_isSubtitleFileName(f.name)) {
          chosen = f;
          break;
        }
      }
      chosen ??= archive.files.where((f) => f.isFile).cast<ArchiveFile?>().firstWhere(
            (f) => f != null,
            orElse: () => null,
          );
      if (chosen == null) {
        throw StateError('zip has no file');
      }
      innerName = chosen.name;
      bytes = Uint8List.fromList(chosen.content as List<int>);
    }

    var format = result.format.toLowerCase();
    if (!supportedFormats.contains(format)) {
      format = _formatFromUrl(innerName ?? result.downloadUrl);
    }
    if (!supportedFormats.contains(format)) {
      format = 'srt';
    }

    final dir = await _subtitleDirectory(storageKey);
    await dir.create(recursive: true);
    cleanupSubtitleDirectory(dir);
    final file = File(
      p.join(dir.path, 'online_${DateTime.now().millisecondsSinceEpoch}.$format'),
    );
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  static Future<Directory> _subtitleDirectory(String storageKey) async {
    final base = await getApplicationDocumentsDirectory();
    final safe = storageKey.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return Directory(p.join(base.path, 'subtitles', safe));
  }

  /// Remove empty files and files with an unsupported extension. Keep the
  /// directory small by removing the oldest files when there are more than 20.
  static void cleanupSubtitleDirectory(Directory dir) {
    if (!dir.existsSync()) return;
    final files = dir
        .listSync()
        .whereType<File>()
        .toList(growable: false);
    for (final f in files) {
      final ext = p.extension(f.path).replaceFirst('.', '').toLowerCase();
      bool remove = false;
      try {
        if (f.lengthSync() == 0) remove = true;
      } catch (_) {
        remove = true;
      }
      if (!supportedFormats.contains(ext)) remove = true;
      if (remove) {
        try {
          f.deleteSync();
        } catch (_) {}
      }
    }
    final remaining = dir
        .listSync()
        .whereType<File>()
        .toList(growable: false);
    if (remaining.length <= 20) return;
    remaining.sort((a, b) {
      final am = a.statSync().modified;
      final bm = b.statSync().modified;
      return am.compareTo(bm);
    });
    final toDelete = remaining.length - 20;
    for (var i = 0; i < toDelete; i++) {
      try {
        remaining[i].deleteSync();
      } catch (_) {}
    }
  }

  // ---------------- helpers ----------------

  static String _normalizeTitle(String value) {
    return value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  static bool _isSubtitleFileName(String name) {
    final ext = p.extension(name).replaceFirst('.', '').toLowerCase();
    return supportedFormats.contains(ext);
  }

  static String _formatFromUrl(String url) {
    final ext = p.extension(url.split('?').first).replaceFirst('.', '').toLowerCase();
    if (supportedFormats.contains(ext)) return ext;
    return 'srt';
  }

}
