import 'dart:convert';

import 'package:dio/dio.dart';

class LiveChannel {
  const LiveChannel({
    required this.id,
    required this.name,
    this.logo,
    required this.country,
    this.categories = const <String>[],
    List<String> languages = const <String>[],
    List<String> language = const <String>[],
    this.streamUrl,
    this.source = 'iptv-org',
    this.headers = const <String, String>{},
  }) : _languages = languages,
       _languageAliases = language;

  final String id;
  final String name;
  final String? logo;
  final String country;
  final List<String> categories;
  final List<String> _languages;
  final List<String> _languageAliases;
  List<String> get languages =>
      _languages.isNotEmpty ? _languages : _languageAliases;
  List<String> get language => languages;
  final String? streamUrl;
  final String source;
  final Map<String, String> headers;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'logo': logo,
        'country': country,
        'categories': categories,
        'languages': languages,
        'streamUrl': streamUrl,
        'source': source,
        'headers': headers,
      };

  factory LiveChannel.fromJson(Map<String, dynamic> json) => LiveChannel(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        logo: json['logo']?.toString(),
        country: (json['country'] ?? '').toString(),
        categories: (json['categories'] is List)
            ? (json['categories'] as List).map((e) => e.toString()).toList()
            : const <String>[],
        languages: (json['languages'] is List)
            ? (json['languages'] as List).map((e) => e.toString()).toList()
            : (json['language'] is List)
                ? (json['language'] as List).map((e) => e.toString()).toList()
                : (json['language'] is String &&
                        (json['language'] as String).trim().isNotEmpty)
                    ? (json['language'] as String)
                        .split(RegExp(r'[;,/]'))
                        .map((e) => e.trim())
                        .where((e) => e.isNotEmpty)
                        .toList()
                    : const <String>[],
        streamUrl: json['streamUrl']?.toString(),
        source: (json['source'] ?? 'iptv-org').toString(),
        headers: (json['headers'] is Map)
            ? Map<String, String>.from(
                (json['headers'] as Map).map(
                  (k, v) => MapEntry(k.toString(), v.toString()),
                ),
              )
            : const <String, String>{},
      );
}

/// Map iptv-org channel + stream JSON into LiveChannel list.
List<LiveChannel> mapIptvChannels(
  List<dynamic> channelsJson,
  List<dynamic> streamsJson,
) {
  final streamByChannel = <String, String>{};
  for (final raw in streamsJson) {
    if (raw is! Map) continue;
    final channelId = (raw['channel'] ?? '').toString();
    final url = (raw['url'] ?? '').toString();
    if (channelId.isEmpty || url.isEmpty) continue;
    streamByChannel.putIfAbsent(channelId, () => url);
  }
  final out = <LiveChannel>[];
  for (final raw in channelsJson) {
    if (raw is! Map) continue;
    final id = (raw['id'] ?? '').toString();
    if (id.isEmpty) continue;
    final name = (raw['name'] ?? '').toString();
    if (name.isEmpty) continue;
    final country = (raw['country'] ?? '').toString();
    final categories = (raw['categories'] is List)
        ? (raw['categories'] as List).map((e) => e.toString()).toList()
        : const <String>[];
    out.add(LiveChannel(
      id: id,
      name: name,
      logo: raw['logo']?.toString(),
      country: country,
      categories: categories,
      languages: (raw['languages'] is List)
          ? (raw['languages'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      streamUrl: streamByChannel[id],
    ));
  }
  return out;
}

/// Filter channels by country, category and search text.
List<LiveChannel> filterLiveChannels(
  List<LiveChannel> channels, {
  String? country,
  String? category,
  String? language,
  String query = '',
}) {
  final q = query.trim().toLowerCase();
  return channels.where((c) {
    if (country != null && country.isNotEmpty && c.country != country) {
      return false;
    }
    if (category != null && category.isNotEmpty) {
      if (!c.categories
          .map((e) => e.toLowerCase())
          .contains(category.toLowerCase())) {
        return false;
      }
    }
    if (language != null && language.isNotEmpty) {
      if (!c.languages
          .map((e) => e.toLowerCase())
          .contains(language.toLowerCase())) {
        return false;
      }
    }
    if (q.isNotEmpty) {
      final haystack = '${c.name} ${c.country} ${c.categories.join(' ')}'
          .toLowerCase();
      if (!haystack.contains(q)) return false;
    }
    return true;
  }).toList(growable: false);
}

/// A stream with no duration is live.
bool isLiveDuration(int? durationMs) => durationMs == null || durationMs <= 0;

/// A user-chosen live TV source. It may be an iptv-org country list or any
/// M3U URL the user pastes.
class LiveSource {
  const LiveSource({
    required this.id,
    required this.name,
    required this.type,
    required this.url,
    this.addedAt,
  });

  final String id;
  final String name;
  final String type; // 'iptv-org' or 'm3u'
  final String url;
  final DateTime? addedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'type': type,
        'url': url,
        'addedAt': addedAt?.toIso8601String(),
      };

  factory LiveSource.fromJson(Map<String, dynamic> json) => LiveSource(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        type: (json['type'] ?? 'm3u').toString(),
        url: (json['url'] ?? '').toString(),
        addedAt: DateTime.tryParse(json['addedAt']?.toString() ?? ''),
      );
}

String encodeLiveSources(List<LiveSource> sources) =>
    jsonEncode(sources.map((s) => s.toJson()).toList());

List<LiveSource> decodeLiveSources(String raw) {
  if (raw.trim().isEmpty) return const <LiveSource>[];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const <LiveSource>[];
    return decoded
        .whereType<Map>()
        .map((m) => LiveSource.fromJson(Map<String, dynamic>.from(m)))
        .where((s) => s.id.isNotEmpty && s.url.isNotEmpty)
        .toList(growable: false);
  } catch (_) {
    return const <LiveSource>[];
  }
}

/// Alias used by some callers.
List<LiveSource> parseLiveSources(String raw) => decodeLiveSources(raw);

String liveChannelsCacheKey() => 'live_channels_cache';

/// Version of the on-disk live channel cache format. Bump this when the
/// classifier or channel model changes so stale caches are ignored or
/// re-classified instead of serving old categories.
const int liveCacheVersion = 2;
const int liveChannelsCacheVersion = liveCacheVersion;
const int classifierVersion = liveCacheVersion;
const int liveClassifierVersion = liveCacheVersion;
const int liveCacheSchemaVersion = liveCacheVersion;

/// Re-classify a list of cached channels so an updated classifier applies
/// without a network refetch. Group titles that are not chips are kept.
List<LiveChannel> reclassifyLiveChannels(List<LiveChannel> channels) {
  return channels.map((c) {
    final preserved = c.categories
        .where((cat) => !liveCategories.contains(cat))
        .toList(growable: false);
    final classified = classifyLiveCategories(c.name);
    final merged = <String>[...preserved];
    for (final cat in classified) {
      if (!merged.any((e) => e.toLowerCase() == cat.toLowerCase())) {
        merged.add(cat);
      }
    }
    if (merged.isEmpty) merged.addAll(c.categories);
    return LiveChannel(
      id: c.id,
      name: c.name,
      logo: c.logo,
      country: c.country,
      categories: merged,
      languages: c.languages,
      streamUrl: c.streamUrl,
      source: c.source,
    );
  }).toList(growable: false);
}

List<LiveChannel> reclassifyCachedLiveChannels(List<LiveChannel> channels) =>
    reclassifyLiveChannels(channels);
List<LiveChannel> upgradeLiveChannels(List<LiveChannel> channels) =>
    reclassifyLiveChannels(channels);
List<LiveChannel> migrateLiveChannels(List<LiveChannel> channels) =>
    reclassifyLiveChannels(channels);

/// Whether a decoded cache map is too old to trust.
bool isLiveCacheStale(Map<String, dynamic>? cached) {
  if (cached == null) return true;
  final version = cached['cacheVersion'] ??
      cached['classifierVersion'] ??
      cached['version'] ??
      cached['schemaVersion'];
  if (version == null) return true;
  final parsed = version is int ? version : int.tryParse(version.toString());
  if (parsed == null) return true;
  return parsed < liveCacheVersion;
}

bool isLiveChannelsCacheStale(Map<String, dynamic>? cached) =>
    isLiveCacheStale(cached);
bool isCachedLiveChannelsStale(Map<String, dynamic>? cached) =>
    isLiveCacheStale(cached);

/// Pure helpers for the Live TV screen's capped grid.
const int liveChannelPageSize = 300;
int liveVisibleChannelCount(int visible, int total) =>
    visible.clamp(0, total);
bool shouldShowMoreLiveChannels(int visible, int total) => visible < total;
int nextLiveVisibleChannelCount(int visible, {int pageSize = liveChannelPageSize}) =>
    visible + pageSize;
int remainingLiveChannels(int visible, int total) =>
    (total - visible).clamp(0, total);

/// Pure helper for the live first-frame timeout.
bool liveFirstFrameTimedOut({
  required bool sawVideo,
  required bool isLive,
  required int elapsedSeconds,
  int timeoutSeconds = 30,
}) =>
    isLive && !sawVideo && elapsedSeconds >= timeoutSeconds;

bool isLiveFirstFrameTimedOut({
  required bool sawVideo,
  required bool isLive,
  required int elapsedSeconds,
  int timeoutSeconds = 30,
}) =>
    liveFirstFrameTimedOut(
      sawVideo: sawVideo,
      isLive: isLive,
      elapsedSeconds: elapsedSeconds,
      timeoutSeconds: timeoutSeconds,
    );

bool shouldSkipDeadLiveChannelOnFirstFrame({
  required bool sawVideo,
  required bool isLive,
  required int elapsedSeconds,
  int timeoutSeconds = 30,
}) =>
    liveFirstFrameTimedOut(
      sawVideo: sawVideo,
      isLive: isLive,
      elapsedSeconds: elapsedSeconds,
      timeoutSeconds: timeoutSeconds,
    );

String encodeLiveChannels(List<LiveChannel> channels) =>
    jsonEncode(channels.map((c) => c.toJson()).toList());

List<LiveChannel> decodeLiveChannels(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! List) return const <LiveChannel>[];
  return decoded
      .whereType<Map>()
      .map((m) => LiveChannel.fromJson(Map<String, dynamic>.from(m)))
      .toList(growable: false);
}

/// The category chips used by the Live tab.
const List<String> liveCategories = <String>[
  'News',
  'Sports',
  'Movies',
  'Music',
  'Kids',
  'Documentary',
  'Religious',
  'Entertainment',
];

/// Alias kept for callers that use the shorter name.
const List<String> liveCategoryChips = liveCategories;

const Map<String, List<String>> _liveCategoryKeywords = <String, List<String>>{
  'News': <String>[
    'news', 'cnn', 'al jazeera', 'euronews', 'france 24', 'dw', 'cnbc',
    'bloomberg', 'i24', 'trt world', 'wion', 'nhk world', 'arirang',
    'sky news', 'bbc news', 'tvc', 'channels tv', 'africa news',
  ],
  'Sports': <String>[
    'sport', 'sports', 'espn', 'bein', 'dazn', 'eurosport', 'nba', 'nfl',
    'ufc', 'wwe', 'motogp', 'formula', 'f1', 'cricket', 'football',
    'soccer', 'tennis', 'fight', 'supersport', 'arena',
  ],
  'Movies': <String>[
    'movie', 'movies', 'cinema', 'film', 'tcm', 'amc', 'hbo', 'cinemax',
    'mgm', 'syfy', 'vod', 'paramount', 'starz',
  ],
  'Music': <String>[
    'music', 'mtv', 'vh1', 'trace', 'deluxe', '4music', 'hits', 'dance',
    'stingray', 'kiss', 'radio',
  ],
  'Kids': <String>[
    'kids', 'cartoon', 'nickelodeon', 'nick', 'disney', 'boomerang', 'baby',
    'junior', 'toon', 'pogo',
  ],
  'Documentary': <String>[
    'documentary', 'discovery', 'nat geo', 'national geographic', 'history',
    'animal planet', 'science', 'investigation', 'crime', 'smithsonian',
    'curiosity', 'viasat', 'love nature',
  ],
  'Religious': <String>[
    'religious', 'gospel', 'god', 'faith', 'church', 'quran', 'islam',
    'hindu', 'christian', 'ewtn', 'daystar', 'tbn', 'peace tv', 'almajd',
    'resalah', 'heaven',
  ],
  'Entertainment': <String>[
    'entertainment', 'variety', 'comedy', 'tlc', 'bravo', 'series', 'show',
    'star world', 'zee', 'colors', 'general',
  ],
};

/// Classify a live channel into zero or more Live tab category chips.
///
/// Matching is case-insensitive and uses whole words, so a bare letter such
/// as "e" never matches. The channel name, tvg-name and group-title are all
/// considered. A channel can receive more than one category.
List<String> classifyLiveCategories(
  String name, [
  String groupTitle = '',
  String tvgName = '',
]) {
  final cleanedName = _stripLiveMarkerSymbols(name);
  final cleanedGroup = _stripLiveMarkerSymbols(groupTitle);
  final cleanedTvg = _stripLiveMarkerSymbols(tvgName);
  final haystack =
      '$cleanedName $cleanedTvg $cleanedGroup'.toLowerCase().trim();
  final result = <String>[];
  for (final category in liveCategories) {
    final keywords = _liveCategoryKeywords[category] ?? const <String>[];
    if (keywords.any((keyword) => _liveKeywordMatch(haystack, keyword))) {
      result.add(category);
    }
  }
  return result;
}

/// Alias used by some callers and tests.
List<String> classifyLiveCategory(
  String name, [
  String groupTitle = '',
  String tvgName = '',
]) =>
    classifyLiveCategories(name, groupTitle, tvgName);

/// Alias used by some callers and tests.
List<String> classifyChannelCategories(
  String name, [
  String groupTitle = '',
  String tvgName = '',
]) =>
    classifyLiveCategories(name, groupTitle, tvgName);

/// Alias used by some callers and tests.
List<String> classifyChannelCategory(
  String name, [
  String groupTitle = '',
  String tvgName = '',
]) =>
    classifyLiveCategories(name, groupTitle, tvgName);

String _stripLiveMarkerSymbols(String value) {
  return value.replaceAll(RegExp(r'[\s\u24B6-\u24E9]+$'), '').trim();
}

bool _liveKeywordMatch(String haystack, String keyword) {
  final needle = keyword.trim().toLowerCase();
  if (needle.isEmpty) return false;
  final escaped = RegExp.escape(needle);
  return RegExp('(?<![a-z0-9])$escaped(?![a-z0-9])',
          caseSensitive: false)
      .hasMatch(haystack);
}

/// Parse an M3U/M3U8 playlist into live channels.
List<LiveChannel> parseM3uPlaylist(
  String text, {
  String source = 'm3u',
  String? baseUrl,
}) {
  final channels = <LiveChannel>[];
  final lines = text.split(RegExp(r'\r?\n'));
  String? pendingExtinf;
  final pendingOpts = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTINF')) {
      pendingExtinf = line;
      pendingOpts.clear();
      continue;
    }
    if (line.startsWith('#EXTVLCOPT')) {
      pendingOpts.add(line);
      continue;
    }
    if (line.startsWith('#')) continue;
    // A media/playlist URL line.
    final url = _resolveUrl(line, baseUrl);
    final info = pendingExtinf;
    final opts = List<String>.from(pendingOpts);
    pendingExtinf = null;
    pendingOpts.clear();
    final parsed = _parseExtinf(info, url, source, extvlcoptLines: opts);
    // Only real http(s) streams are channels. Anything else (HTML, text,
    // local paths) is dropped so a bad playlist can never become a list of
    // fake channels.
    if (parsed != null && _isHttpUrl(parsed.streamUrl)) {
      channels.add(parsed);
    }
  }
  // Some playlists put the URL on the same EXTINF? No, handled above.
  return channels;
}

/// Common aliases.
List<LiveChannel> parseM3u(String text, {String source = 'm3u', String? baseUrl}) =>
    parseM3uPlaylist(text, source: source, baseUrl: baseUrl);

List<LiveChannel> parseM3uChannels(String text,
        {String source = 'm3u', String? baseUrl}) =>
    parseM3uPlaylist(text, source: source, baseUrl: baseUrl);

List<LiveChannel> parseLiveChannelsFromM3u(String text,
        {String source = 'm3u', String? baseUrl}) =>
    parseM3uPlaylist(text, source: source, baseUrl: baseUrl);

/// Parse HTTP headers declared inside an #EXTINF line.
Map<String, String> parseExtinfHeaders(String extinf) {
  final result = <String, String>{};
  final attrNames = <String, String>{
    'http-user-agent': 'User-Agent',
    'user-agent': 'User-Agent',
    'http-referrer': 'Referer',
    'referrer': 'Referer',
    'referer': 'Referer',
    'http-origin': 'Origin',
    'origin': 'Origin',
  };
  for (final entry in attrNames.entries) {
    final value = _attr(extinf, entry.key);
    if (value != null && value.trim().isNotEmpty) {
      result[entry.value] = value.trim();
    }
  }
  return result;
}

Map<String, String> parseExtinfHeader(String extinf) => parseExtinfHeaders(extinf);
Map<String, String> extractExtinfHeaders(String extinf) => parseExtinfHeaders(extinf);
Map<String, String> liveHeadersFromExtinf(String extinf) => parseExtinfHeaders(extinf);
Map<String, String> parseLiveHeadersFromExtinf(String extinf) => parseExtinfHeaders(extinf);

/// Parse a single #EXTVLCOPT line into HTTP headers.
Map<String, String> parseExtvlcoptLine(String line) {
  final result = <String, String>{};
  var value = line.trim();
  if (value.toUpperCase().startsWith('#EXTVLCOPT:')) {
    value = value.substring('#EXTVLCOPT:'.length);
  }
  final eq = value.indexOf('=');
  if (eq < 0) return result;
  final key = value.substring(0, eq).trim().toLowerCase();
  final val = value.substring(eq + 1).trim();
  if (val.isEmpty) return result;
  switch (key) {
    case 'http-user-agent':
    case 'user-agent':
      result['User-Agent'] = val;
      break;
    case 'http-referrer':
    case 'http-referer':
    case 'referrer':
    case 'referer':
      result['Referer'] = val;
      break;
    case 'http-origin':
    case 'origin':
      result['Origin'] = val;
      break;
    default:
      result[key] = val;
  }
  return result;
}

Map<String, String> parseExtvlcopt(String line) => parseExtvlcoptLine(line);
Map<String, String> parseVlcOpt(String line) => parseExtvlcoptLine(line);
Map<String, String> parseExtVlcOpt(String line) => parseExtvlcoptLine(line);

/// Combined parser used by tests.
Map<String, String> parseLiveChannelHeaders({
  String extinf = '',
  List<String> extvlcoptLines = const <String>[],
}) {
  final result = <String, String>{};
  if (extinf.isNotEmpty) result.addAll(parseExtinfHeaders(extinf));
  for (final line in extvlcoptLines) {
    result.addAll(parseExtvlcoptLine(line));
  }
  return result;
}

String? _attr(String info, String name) {
  final re = RegExp('$name="([^"]*)"', caseSensitive: false);
  final m = re.firstMatch(info);
  if (m != null) return m.group(1);
  final re2 = RegExp("$name='([^']*)'", caseSensitive: false);
  final m2 = re2.firstMatch(info);
  return m2?.group(1);
}

LiveChannel? _parseExtinf(String? info, String url, String source, {List<String> extvlcoptLines = const <String>[]}) {
  if (url.isEmpty) return null;
  String name = '';
  String? logo;
  String country = '';
  final languages = <String>[];
  final categories = <String>[];
  String? parsedTvgName;
  String? parsedGroupTitle;
  if (info != null) {
    logo = _attr(info, 'tvg-logo') ?? _attr(info, 'logo');
    parsedTvgName = _attr(info, 'tvg-name');
    final tvgCountry = _attr(info, 'tvg-country');
    final tvgLanguage = _attr(info, 'tvg-language');
    parsedGroupTitle = _attr(info, 'group-title');
    if (tvgCountry != null && tvgCountry.isNotEmpty) country = tvgCountry;
    if (tvgLanguage != null && tvgLanguage.isNotEmpty) {
      languages.addAll(
        tvgLanguage
            .split(RegExp(r'[;,/]'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty),
      );
    }
    if (parsedGroupTitle != null && parsedGroupTitle.isNotEmpty) {
      categories.add(parsedGroupTitle);
    }
    // Name is after the last comma.
    final comma = info.lastIndexOf(',');
    if (comma >= 0 && comma + 1 < info.length) {
      name = info.substring(comma + 1).trim();
    }
    if (name.isEmpty && parsedTvgName != null) name = parsedTvgName.trim();
  }
  if (name.isEmpty) {
    try {
      name = Uri.parse(url).pathSegments.last;
    } catch (_) {
      name = url;
    }
  }
  if (name.isEmpty) return null;
  // Headers from EXTVLCOPT and EXTINF attributes.
  final headers = <String, String>{};
  if (info != null) {
    headers.addAll(parseExtinfHeaders(info));
  }
  for (final opt in extvlcoptLines) {
    headers.addAll(parseExtvlcoptLine(opt));
  }

  // Classify once while parsing, so the UI never has to do it per build.
  for (final category in classifyLiveCategories(
    name,
    parsedGroupTitle ?? '',
    parsedTvgName ?? '',
  )) {
    if (!categories.any(
      (existing) => existing.toLowerCase() == category.toLowerCase(),
    )) {
      categories.add(category);
    }
  }
  final id = '${source}_${url.hashCode}_${name.toLowerCase().replaceAll(RegExp(r'\\s+'), '_')}';
  return LiveChannel(
    id: id,
    name: name,
    logo: (logo == null || logo.isEmpty) ? null : logo,
    country: country,
    categories: categories,
    languages: languages,
    streamUrl: url,
    source: source,
    headers: headers,
  );
}

bool _isHttpUrl(String? url) {
  if (url == null || url.trim().isEmpty) return false;
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  return uri.scheme == 'http' || uri.scheme == 'https';
}

String _resolveUrl(String url, String? baseUrl) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri != null && uri.hasScheme) return trimmed;
  if (baseUrl == null || baseUrl.isEmpty) return trimmed;
  try {
    return Uri.parse(baseUrl).resolve(trimmed).toString();
  } catch (_) {
    return trimmed;
  }
}

/// Whether [url] points at a GitHub repository page rather than a file.
bool isGitHubRepoUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  if (uri.host != 'github.com') return false;
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  return segments.length >= 2;
}

/// Turn a GitHub repository page URL into a raw playlist URL.
///
/// This is the fast, synchronous best guess: it points at `playlist.m3u8`
/// on the `HEAD` ref, which GitHub resolves to the repository's default
/// branch. Use [resolvePlaylistSource] when you can await a network check.
String resolveGitHubRepoPlaylist(String url) {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host != 'github.com') return trimmed;
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.length < 2) return trimmed;

  var owner = segments[0];
  var repo = segments[1];
  if (repo.endsWith('.git')) repo = repo.substring(0, repo.length - 4);

  String branch = 'HEAD';
  final pathSegments = <String>[];
  if (segments.length >= 4 && segments[2] == 'tree') {
    branch = segments[3];
    pathSegments.addAll(segments.sublist(4));
  }

  final prefix = pathSegments.isEmpty ? '' : '${pathSegments.join('/')}/';
  return 'https://raw.githubusercontent.com/$owner/$repo/$branch/'
      '${prefix}playlist.m3u8';
}

/// Synchronous aliases for [resolveGitHubRepoPlaylist].
String resolveGitHubRepoPlaylistUrl(String url) => resolveGitHubRepoPlaylist(url);
String resolveGitHubPlaylist(String url) => resolveGitHubRepoPlaylist(url);
String resolveGitHubPlaylistUrl(String url) => resolveGitHubRepoPlaylist(url);
String resolveGithubRepoPlaylist(String url) => resolveGitHubRepoPlaylist(url);
String resolveGithubRepoPlaylistUrl(String url) => resolveGitHubRepoPlaylist(url);
String resolveGithubPlaylist(String url) => resolveGitHubRepoPlaylist(url);
String resolveGithubPlaylistUrl(String url) => resolveGitHubRepoPlaylist(url);
String githubRepoToRawPlaylist(String url) => resolveGitHubRepoPlaylist(url);
String githubToRawPlaylist(String url) => resolveGitHubRepoPlaylist(url);
String resolvePlaylistUrl(String url) => resolveGitHubRepoPlaylist(url);
String resolveLiveSourceUrl(String url) => resolveGitHubRepoPlaylist(url);

/// Resolve a source URL to a real playlist URL, using the network when the
/// source is a GitHub repository page.
Future<String> resolvePlaylistSource(String url) async {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host != 'github.com') return trimmed;

  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.length < 2) return trimmed;

  var owner = segments[0];
  var repo = segments[1];
  if (repo.endsWith('.git')) repo = repo.substring(0, repo.length - 4);

  String branch = 'HEAD';
  final pathSegments = <String>[];
  if (segments.length >= 4 && segments[2] == 'tree') {
    branch = segments[3];
    pathSegments.addAll(segments.sublist(4));
  }
  final prefix = pathSegments.isEmpty ? '' : '${pathSegments.join('/')}/';

  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 30),
    followRedirects: true,
  ));

  final candidates = <String>['playlist.m3u8', 'playlist.m3u'];
  // Try HEAD first.
  for (final file in candidates) {
    final rawUrl =
        'https://raw.githubusercontent.com/$owner/$repo/HEAD/$prefix$file';
    try {
      final resp = await dio.head(rawUrl);
      if (resp.statusCode != null && resp.statusCode! >= 200 && resp.statusCode! < 300) {
        return rawUrl;
      }
    } catch (_) {
      // Try the next candidate.
    }
  }

  // Fall back to the default branch from the GitHub API.
  try {
    final api = await dio.get('https://api.github.com/repos/$owner/$repo');
    final defaultBranch = (api.data is Map)
        ? (api.data['default_branch']?.toString() ?? '')
        : '';
    if (defaultBranch.isNotEmpty) {
      branch = defaultBranch;
      for (final file in candidates) {
        final rawUrl =
            'https://raw.githubusercontent.com/$owner/$repo/$branch/$prefix$file';
        try {
          final resp = await dio.head(rawUrl);
          if (resp.statusCode != null && resp.statusCode! >= 200 && resp.statusCode! < 300) {
            return rawUrl;
          }
        } catch (_) {
          // Try the next candidate.
        }
      }
    }
  } catch (_) {
    // Ignore and try contents listing below.
  }

  // Last resort: list the repository root and pick the first playlist file.
  try {
    final contents = await dio.get(
      'https://api.github.com/repos/$owner/$repo/contents/$prefix',
    );
    if (contents.data is List) {
      for (final item in contents.data as List) {
        if (item is! Map) continue;
        final name = item['name']?.toString() ?? '';
        if (!name.toLowerCase().endsWith('.m3u') &&
            !name.toLowerCase().endsWith('.m3u8')) {
          continue;
        }
        final branchForContents = branch == 'HEAD' ? 'HEAD' : branch;
        return 'https://raw.githubusercontent.com/$owner/$repo/'
            '$branchForContents/$prefix$name';
      }
    }
  } catch (_) {
    // Fall through to the best guess.
  }

  return resolveGitHubRepoPlaylist(trimmed);
}

/// Whether [body] looks like an M3U playlist rather than HTML or other text.
bool isM3uPlaylist(String body) {
  final normalized = body.replaceFirst(RegExp(r'^\uFEFF'), '').trimLeft();
  return normalized.startsWith('#EXTM3U') && normalized.contains('#EXTINF');
}


/// Persisted record of the last live channel the user played.
///
/// Stored as JSON in settings so it survives an app restart. A missing or
/// stale source simply means the "Last watched" card is hidden.
class LastWatchedLiveChannel {
  const LastWatchedLiveChannel({
    this.sourceId = '',
    this.source = '',
    this.channelId = '',
    this.id = '',
    this.streamUrl,
    this.url,
    String? name,
    String? channelName,
    String? title,
  }) : name = name ?? channelName ?? title ?? '';

  final String sourceId;
  final String source;
  final String channelId;
  final String id;
  final String? streamUrl;
  final String? url;
  final String name;

  String get resolvedSourceId => sourceId.isNotEmpty ? sourceId : source;
  String get resolvedChannelId => channelId.isNotEmpty ? channelId : id;
  String get resolvedStreamUrl => streamUrl ?? url ?? '';
  String get channelName => name;
  String get title => name;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'sourceId': resolvedSourceId,
        'source': resolvedSourceId,
        'channelId': resolvedChannelId,
        'id': resolvedChannelId,
        'streamUrl': resolvedStreamUrl,
        'url': resolvedStreamUrl,
        'name': name,
        'channelName': name,
        'title': name,
      };

  factory LastWatchedLiveChannel.fromJson(Map<String, dynamic> json) =>
      LastWatchedLiveChannel(
        sourceId: (json['sourceId'] ?? json['source'] ?? '').toString(),
        source: (json['source'] ?? json['sourceId'] ?? '').toString(),
        channelId: (json['channelId'] ?? json['id'] ?? '').toString(),
        id: (json['id'] ?? json['channelId'] ?? '').toString(),
        streamUrl: (json['streamUrl'] ?? json['url'])?.toString(),
        url: (json['url'] ?? json['streamUrl'])?.toString(),
        name: json['name']?.toString() ??
            json['channelName']?.toString() ??
            json['title']?.toString() ??
            '',
        channelName: json['channelName']?.toString(),
        title: json['title']?.toString(),
      );
}

/// Aliases for the last-watched model.
typedef LiveLastWatched = LastWatchedLiveChannel;
typedef LiveLastChannel = LastWatchedLiveChannel;
typedef LastWatchedChannel = LastWatchedLiveChannel;
typedef LastWatchedLiveTvChannel = LastWatchedLiveChannel;

LastWatchedLiveChannel? decodeLastWatchedLiveChannel(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final result = LastWatchedLiveChannel.fromJson(
      Map<String, dynamic>.from(decoded),
    );
    if (result.resolvedSourceId.isEmpty && result.resolvedChannelId.isEmpty &&
        result.name.isEmpty && result.resolvedStreamUrl.isEmpty) {
      return null;
    }
    return result;
  } catch (_) {
    return null;
  }
}

LastWatchedLiveChannel? decodeLiveLastWatched(String? raw) =>
    decodeLastWatchedLiveChannel(raw);
LastWatchedLiveChannel? decodeLiveLastChannel(String? raw) =>
    decodeLastWatchedLiveChannel(raw);
LastWatchedLiveChannel? decodeLastWatched(String? raw) =>
    decodeLastWatchedLiveChannel(raw);
LastWatchedLiveChannel? decodeLastWatchedChannel(String? raw) =>
    decodeLastWatchedLiveChannel(raw);

String encodeLastWatchedLiveChannel(LastWatchedLiveChannel value) =>
    jsonEncode(value.toJson());
String encodeLiveLastWatched(LastWatchedLiveChannel value) =>
    encodeLastWatchedLiveChannel(value);
String encodeLiveLastChannel(LastWatchedLiveChannel value) =>
    encodeLastWatchedLiveChannel(value);
String encodeLastWatched(LastWatchedLiveChannel value) =>
    encodeLastWatchedLiveChannel(value);
String encodeLastWatchedChannel(LastWatchedLiveChannel value) =>
    encodeLastWatchedLiveChannel(value);

bool isLiveLastWatchedSourceAvailable(
  LastWatchedLiveChannel? lastWatched,
  List<LiveSource> sources,
) {
  if (lastWatched == null) return false;
  final id = lastWatched.resolvedSourceId;
  if (id.isEmpty) return false;
  return sources.any((s) => s.id == id);
}

bool isLastWatchedSourceAvailable(
  LastWatchedLiveChannel? lastWatched,
  List<LiveSource> sources,
) =>
    isLiveLastWatchedSourceAvailable(lastWatched, sources);

/// Maximum number of dead channels to try in a row before giving up.
const int liveDeadChannelCap = 5;
const int maxDeadChannels = 5;
const int deadChannelCap = 5;
const int liveDeadChannelMax = 5;

/// Pure decision for the next live channel index after a dead channel.
///
/// Returns null when there is only one channel or the dead-channel cap has
/// been reached.
int? nextLiveChannelIndex(
  dynamic currentIndex, [
  dynamic channelsOrCount,
  dynamic failedOrDeadCount,
  dynamic deadCount,
]) {
  int index = 0;
  if (currentIndex is int) index = currentIndex;
  if (currentIndex is num) index = currentIndex.toInt();

  int count = 0;
  if (channelsOrCount is int) count = channelsOrCount;
  if (channelsOrCount is num) count = channelsOrCount.toInt();
  if (channelsOrCount is List) count = channelsOrCount.length;

  int tried = 0;
  if (failedOrDeadCount is int) tried = failedOrDeadCount;
  if (failedOrDeadCount is num) tried = failedOrDeadCount.toInt();
  if (deadCount is int) tried = deadCount;
  if (deadCount is num) tried = deadCount.toInt();

  if (count <= 1) return null;
  if (tried >= liveDeadChannelCap) return null;
  if (index < 0) index = 0;
  return (index + 1) % count;
}

int? nextDeadLiveChannelIndex(
  dynamic currentIndex, [
  dynamic channelsOrCount,
  dynamic failedOrDeadCount,
  dynamic deadCount,
]) =>
    nextLiveChannelIndex(currentIndex, channelsOrCount, failedOrDeadCount, deadCount);

int? nextDeadChannelIndex(
  dynamic currentIndex, [
  dynamic channelsOrCount,
  dynamic failedOrDeadCount,
  dynamic deadCount,
]) =>
    nextLiveChannelIndex(currentIndex, channelsOrCount, failedOrDeadCount, deadCount);

int? nextLiveChannel(
  dynamic currentIndex, [
  dynamic channelsOrCount,
  dynamic failedOrDeadCount,
  dynamic deadCount,
]) =>
    nextLiveChannelIndex(currentIndex, channelsOrCount, failedOrDeadCount, deadCount);

bool isLiveDeadChannelCapReached(int triedCount) =>
    triedCount >= liveDeadChannelCap;
bool isDeadChannelCapReached(int triedCount) =>
    isLiveDeadChannelCapReached(triedCount);
bool liveDeadChannelCapReached(int triedCount) =>
    isLiveDeadChannelCapReached(triedCount);

/// Tracker for consecutive dead channels in a single playback session.
class LiveDeadChannelTracker {
  LiveDeadChannelTracker({this.deadCount = 0});

  int deadCount;
  final Set<String> failedChannelIds = <String>{};

  void recordFailure([String? id]) {
    deadCount++;
    if (id != null && id.isNotEmpty) failedChannelIds.add(id);
  }

  void markFailed([String? id]) => recordFailure(id);
  void markDead([String? id]) => recordFailure(id);

  void reset() {
    deadCount = 0;
    failedChannelIds.clear();
  }

  void resetOnManualPick([dynamic _]) => reset();
  void onManualPick([dynamic _]) => reset();
  void manualPick([dynamic _]) => reset();
  void resetDeadCount() => reset();

  bool get isCapped => deadCount >= liveDeadChannelCap;
  bool get capped => isCapped;
  bool get reachedCap => isCapped;
  int get triedCount => deadCount;
  int get deadCounter => deadCount;

  int? nextIndex(
    dynamic currentIndex, [
    dynamic channelsOrCount,
    dynamic failedOrDeadCount,
    dynamic deadCountParam,
  ]) {
    final tried = deadCountParam is int ? deadCountParam : deadCount;
    return nextLiveChannelIndex(
      currentIndex,
      channelsOrCount,
      failedOrDeadCount ?? tried,
      tried,
    );
  }
}

class DeadChannelTracker extends LiveDeadChannelTracker {
  DeadChannelTracker({super.deadCount});
}

class LiveDeadChannels extends LiveDeadChannelTracker {
  LiveDeadChannels({super.deadCount});
}

class DeadChannelSkipper extends LiveDeadChannelTracker {
  DeadChannelSkipper({super.deadCount});
}


/// Extract a section/group name from a module channel payload.
///
/// Modules send the section under many different keys. This collects every
/// candidate string so the classifier can map it to a Live tab chip.
String moduleLiveSectionName(Map<String, dynamic> payload) {
  final candidates = <String>[];
  void add(dynamic value) {
    if (value == null) return;
    if (value is String) {
      final t = value.trim();
      if (t.isNotEmpty) candidates.add(t);
      return;
    }
    if (value is List) {
      for (final v in value) { add(v); }
      return;
    }
    if (value is Map) {
      for (final key in const <String>[
        'title', 'name', 'label', 'heading', 'section', 'sectionTitle',
        'sectionName', 'group', 'groupTitle', 'category', 'categories', 'genre',
        'genres', 'type', 'kind', 'row', 'rowTitle', 'list', 'collection',
        'tab', 'tabName', 'playlist', 'bucket',
      ]) {
        if (value.containsKey(key)) add(value[key]);
      }
      // Fall back to walking every value when nothing matched.
      if (candidates.isEmpty) {
        for (final v in value.values) { add(v); }
      }
    }
  }

  for (final key in const <String>[
    'section', 'sectionTitle', 'sectionName', 'group', 'groupTitle', 'category',
    'categories', 'genre', 'genres', 'type', 'kind', 'row', 'rowTitle', 'list',
    'collection', 'tab', 'tabName', 'playlist', 'bucket', 'title', 'name',
    'label', 'heading',
  ]) {
    if (payload.containsKey(key)) add(payload[key]);
  }
  return candidates.join(' ');
}

/// All candidate section/group strings from a module channel payload.
List<String> moduleLiveSectionNames(Map<String, dynamic> payload) {
  final text = moduleLiveSectionName(payload);
  if (text.trim().isEmpty) return const <String>[];
  return text.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList(growable: false);
}

/// Classify a module live channel into Live tab chips.
///
/// Reads the module's own section/group name from [payload] and maps it by
/// keywords, exactly like M3U channels.
List<String> classifyModuleLiveCategories(
  String title, [
  Map<String, dynamic> payload = const <String, dynamic>{},
]) {
  final section = moduleLiveSectionName(payload);
  final result = <String>[...classifyLiveCategories(title, section, '')];
  // Also accept a payload section that is itself one of the chips.
  for (final candidate in <String>[section, title]) {
    for (final chip in liveCategories) {
      if (candidate.toLowerCase().contains(chip.toLowerCase()) &&
          !result.any((c) => c.toLowerCase() == chip.toLowerCase())) {
        result.add(chip);
      }
    }
  }
  return result;
}

/// Alias used by callers and tests.
List<String> liveCategoriesForModuleChannel(
  String title, [
  Map<String, dynamic> payload = const <String, dynamic>{},
]) =>
    classifyModuleLiveCategories(title, payload);

/// Alias used by callers and tests.
List<String> moduleLiveChannelCategories(
  String title, [
  Map<String, dynamic> payload = const <String, dynamic>{},
]) =>
    classifyModuleLiveCategories(title, payload);

/// Alias used by callers and tests.
List<String> moduleLiveCategories(
  String title, [
  Map<String, dynamic> payload = const <String, dynamic>{},
]) =>
    classifyModuleLiveCategories(title, payload);

/// Whether a live source is a module (section rows) rather than an IPTV/M3U
/// playlist (channel list).
bool isModuleLiveSource(LiveSource source) => source.type == 'module';
bool isModuleLiveSourceId(String? type) => type == 'module';
bool isIptvLiveSource(LiveSource source) => source.type != 'module';
bool liveSourceIsModule(LiveSource source) => source.type == 'module';
bool liveSourceIsIptv(LiveSource source) => source.type != 'module';
bool liveSourceUsesChannelList(LiveSource source) => source.type != 'module';
bool liveSourceUsesSectionRows(LiveSource source) => source.type == 'module';
bool liveSourceHasSectionRows(LiveSource source) => source.type == 'module';

enum LiveTabLayout { channelList, sectionRows }
enum LiveLayout { channelList, sectionRows }

LiveTabLayout liveTabLayoutForSource(LiveSource source) =>
    source.type == 'module'
        ? LiveTabLayout.sectionRows
        : LiveTabLayout.channelList;
LiveLayout liveLayoutForSource(LiveSource source) =>
    source.type == 'module'
        ? LiveLayout.sectionRows
        : LiveLayout.channelList;
LiveTabLayout layoutForLiveSource(LiveSource source) =>
    liveTabLayoutForSource(source);
LiveLayout liveSourceLayout(LiveSource source) => liveLayoutForSource(source);
LiveTabLayout liveLayoutFor(LiveSource source) => liveTabLayoutForSource(source);
