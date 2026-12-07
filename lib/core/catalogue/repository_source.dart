import 'dart:convert';

/// A configured module repository.
class RepositorySource {
  const RepositorySource({
    required this.url,
    this.enabled = true,
    this.name,
  });

  final String url;
  final bool enabled;
  final String? name;

  String get normalizedUrl => normalizeRepositoryUrl(url);

  RepositorySource copyWith({String? url, bool? enabled, String? name}) =>
      RepositorySource(
        url: url ?? this.url,
        enabled: enabled ?? this.enabled,
        name: name ?? this.name,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'url': url,
        'enabled': enabled,
        if (name != null && name!.isNotEmpty) 'name': name,
      };

  factory RepositorySource.fromJson(Map<String, dynamic> json) =>
      RepositorySource(
        url: (json['url'] as String?) ?? '',
        enabled: (json['enabled'] as bool?) ?? true,
        name: json['name'] as String?,
      );

  @override
  bool operator ==(Object other) =>
      other is RepositorySource &&
      other.normalizedUrl == normalizedUrl &&
      other.enabled == enabled &&
      other.name == name;

  @override
  int get hashCode => Object.hash(normalizedUrl, enabled, name);
}

/// Per-source load result shown in Settings and diagnostics.
class RepositorySourceStatus {
  const RepositorySourceStatus({
    required this.url,
    this.name = '',
    this.repositoryId = '',
    this.publishedAt,
    this.moduleCount = 0,
    this.enabled = true,
    this.error,
    this.loadedAt,
    this.usedCache = false,
  });

  final String url;
  final String name;
  final String repositoryId;
  final DateTime? publishedAt;
  final int moduleCount;
  final bool enabled;
  final String? error;
  final DateTime? loadedAt;
  final bool usedCache;

  bool get ok => error == null;

  RepositorySourceStatus copyWith({
    String? name,
    String? repositoryId,
    DateTime? publishedAt,
    int? moduleCount,
    bool? enabled,
    String? error,
    DateTime? loadedAt,
    bool? usedCache,
  }) =>
      RepositorySourceStatus(
        url: url,
        name: name ?? this.name,
        repositoryId: repositoryId ?? this.repositoryId,
        publishedAt: publishedAt ?? this.publishedAt,
        moduleCount: moduleCount ?? this.moduleCount,
        enabled: enabled ?? this.enabled,
        error: error ?? this.error,
        loadedAt: loadedAt ?? this.loadedAt,
        usedCache: usedCache ?? this.usedCache,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'url': url,
        'name': name,
        'repositoryId': repositoryId,
        'publishedAtMs': publishedAt?.millisecondsSinceEpoch,
        'moduleCount': moduleCount,
        'enabled': enabled,
        'error': error,
        'loadedAtMs': loadedAt?.millisecondsSinceEpoch,
        'usedCache': usedCache,
      };
}

/// Normalizes a repository URL for comparison and storage.
String normalizeRepositoryUrl(String value) {
  var url = value.trim();
  while (url.endsWith('/')) {
    url = url.substring(0, url.length - 1);
  }
  if (url.toLowerCase().endsWith('.git')) {
    url = url.substring(0, url.length - 4);
  }
  return url;
}

/// A repository URL must point at a GitHub repository.
bool isValidRepositoryUrl(String value) {
  final normalized = normalizeRepositoryUrl(value);
  final uri = Uri.tryParse(normalized);
  if (uri == null) return false;
  if (uri.scheme.toLowerCase() != 'https') return false;
  if (uri.host.toLowerCase() != 'github.com') return false;
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  return segments.length >= 2;
}

List<RepositorySource> decodeRepositorySources(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const <RepositorySource>[];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const <RepositorySource>[];
    return decoded
        .whereType<Map>()
        .map((m) => RepositorySource.fromJson(Map<String, dynamic>.from(m)))
        .where((s) => normalizeRepositoryUrl(s.url).isNotEmpty)
        .toList(growable: false);
  } on Object {
    return const <RepositorySource>[];
  }
}

String encodeRepositorySources(List<RepositorySource> sources) =>
    jsonEncode(sources.map((s) => s.toJson()).toList(growable: false));