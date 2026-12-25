import 'dart:convert';

class LiveChannel {
  const LiveChannel({
    required this.id,
    required this.name,
    this.logo,
    required this.country,
    this.categories = const <String>[],
    this.language,
    this.streamUrl,
    this.source = 'iptv-org',
  });

  final String id;
  final String name;
  final String? logo;
  final String country;
  final List<String> categories;
  final String? language;
  final String? streamUrl;
  final String source;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'logo': logo,
        'country': country,
        'categories': categories,
        'language': language,
        'streamUrl': streamUrl,
        'source': source,
      };

  factory LiveChannel.fromJson(Map<String, dynamic> json) => LiveChannel(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        logo: json['logo']?.toString(),
        country: (json['country'] ?? '').toString(),
        categories: (json['categories'] is List)
            ? (json['categories'] as List).map((e) => e.toString()).toList()
            : const <String>[],
        language: json['language']?.toString(),
        streamUrl: json['streamUrl']?.toString(),
        source: (json['source'] ?? 'iptv-org').toString(),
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
      language: raw['languages'] is List && (raw['languages'] as List).isNotEmpty
          ? (raw['languages'] as List).first.toString()
          : null,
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

/// Parse an M3U/M3U8 playlist into live channels.
List<LiveChannel> parseM3uPlaylist(
  String text, {
  String source = 'm3u',
  String? baseUrl,
}) {
  final channels = <LiveChannel>[];
  final lines = text.split(RegExp(r'\r?\n'));
  String? pendingExtinf;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTINF')) {
      pendingExtinf = line;
      continue;
    }
    if (line.startsWith('#')) continue;
    // A media/playlist URL line.
    final url = _resolveUrl(line, baseUrl);
    final info = pendingExtinf;
    pendingExtinf = null;
    final parsed = _parseExtinf(info, url, source);
    if (parsed != null) channels.add(parsed);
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

String? _attr(String info, String name) {
  final re = RegExp('$name="([^"]*)"', caseSensitive: false);
  final m = re.firstMatch(info);
  if (m != null) return m.group(1);
  final re2 = RegExp("$name='([^']*)'", caseSensitive: false);
  final m2 = re2.firstMatch(info);
  return m2?.group(1);
}

LiveChannel? _parseExtinf(String? info, String url, String source) {
  if (url.isEmpty) return null;
  String name = '';
  String? logo;
  String country = '';
  String? language;
  final categories = <String>[];
  if (info != null) {
    logo = _attr(info, 'tvg-logo') ?? _attr(info, 'logo');
    final tvgName = _attr(info, 'tvg-name');
    final tvgCountry = _attr(info, 'tvg-country');
    final tvgLanguage = _attr(info, 'tvg-language');
    final groupTitle = _attr(info, 'group-title');
    if (tvgCountry != null && tvgCountry.isNotEmpty) country = tvgCountry;
    if (tvgLanguage != null && tvgLanguage.isNotEmpty) language = tvgLanguage;
    if (groupTitle != null && groupTitle.isNotEmpty) {
      categories.add(groupTitle);
    }
    // Name is after the last comma.
    final comma = info.lastIndexOf(',');
    if (comma >= 0 && comma + 1 < info.length) {
      name = info.substring(comma + 1).trim();
    }
    if (name.isEmpty && tvgName != null) name = tvgName.trim();
  }
  if (name.isEmpty) {
    try {
      name = Uri.parse(url).pathSegments.last;
    } catch (_) {
      name = url;
    }
  }
  if (name.isEmpty) return null;
  final id = '${source}_${url.hashCode}_${name.toLowerCase().replaceAll(RegExp(r'\\s+'), '_')}';
  return LiveChannel(
    id: id,
    name: name,
    logo: (logo == null || logo.isEmpty) ? null : logo,
    country: country,
    categories: categories,
    language: language,
    streamUrl: url,
    source: source,
  );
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
