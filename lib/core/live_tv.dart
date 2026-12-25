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
