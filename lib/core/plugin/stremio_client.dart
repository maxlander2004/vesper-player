import 'dart:convert';

import 'package:dio/dio.dart';

import '../cloudflare_clearance.dart';
import 'stremio_addon.dart';

class StremioException implements Exception {
  StremioException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Lightweight Stremio HTTP/JSON add-on client.
///
/// It never opens a WebView: manifests, catalogs, meta and streams are plain
/// JSON over HTTPS/HTTP and have their own short timeouts so one dead add-on
/// cannot stall Home.
class StremioAddonClient {
  StremioAddonClient({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              sendTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 8),
              followRedirects: true,
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
              },
            ));

  final Dio _dio;

  static const Duration defaultTimeout = Duration(seconds: 8);

  /// Hosts that answered with a Cloudflare challenge, with the blocked URL so
  /// the user can be shown that page. Cleared once the host answers normally.
  static final Map<String, String> challenged = <String, String>{};

  /// Headers of a pass the user earned earlier: the cookie only works with the
  /// same User-Agent that solved the check.
  Future<Map<String, String>> _passHeaders(String host) async {
    try {
      final pass = await CloudflareClearanceManager.shared.load(host);
      if (pass == null || pass.isExpired()) return const <String, String>{};
      return <String, String>{
        'Cookie': pass.cookieHeader,
        if (pass.userAgent.isNotEmpty) 'User-Agent': pass.userAgent,
      };
    } on Object {
      return const <String, String>{};
    }
  }

  static bool _isChallenge(Response<dynamic> response) {
    final status = response.statusCode ?? 0;
    if (status != 403 && status != 503) return false;
    final mitigated = response.headers.value('cf-mitigated') ?? '';
    final body = response.data?.toString().toLowerCase() ?? '';
    return mitigated.toLowerCase().contains('challenge') ||
        body.contains('just a moment') ||
        body.contains('challenge-platform') ||
        body.contains('cf_chl_opt');
  }

  Future<StremioManifest> fetchManifest(String urlOrBase) async {
    final base = normalizeAddonBaseUrl(urlOrBase);
    final json = await _getJson('$base/manifest.json');
    if (json == null) throw StremioException('Empty manifest from $base');
    final manifest = StremioManifest.fromJson(json);
    if (manifest.id.isEmpty && manifest.name.isEmpty) {
      throw StremioException('Not a Stremio manifest: $base');
    }
    return manifest;
  }

  Future<List<Map<String, dynamic>>> fetchCatalog({
    required String baseUrl,
    required String type,
    required String catalogId,
    Map<String, String> extra = const <String, String>{},
  }) async {
    final base = normalizeAddonBaseUrl(baseUrl);
    final path = 'catalog/${_seg(type)}/${_seg(catalogId)}';
    final extraSegment = _extraSegment(extra);
    final url =
        '$base/$path${extraSegment.isEmpty ? '' : '/$extraSegment'}.json';
    final json = await _getJson(url);
    if (json == null) return const <Map<String, dynamic>>[];
    final metas = json['metas'];
    if (metas is! List) return const <Map<String, dynamic>>[];
    return metas
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .where((m) => (m['id'] ?? '').toString().trim().isNotEmpty)
        .toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> searchCatalog({
    required String baseUrl,
    required String type,
    required String catalogId,
    required String query,
    Map<String, String> extra = const <String, String>{},
  }) =>
      fetchCatalog(
        baseUrl: baseUrl,
        type: type,
        catalogId: catalogId,
        extra: <String, String>{...extra, 'search': query},
      );

  Future<Map<String, dynamic>?> fetchMeta({
    required String baseUrl,
    required String type,
    required String id,
  }) async {
    final base = normalizeAddonBaseUrl(baseUrl);
    final url = '$base/meta/${_seg(type)}/${_seg(id)}.json';
    final json = await _getJson(url);
    final meta = json?['meta'];
    if (meta is Map) return Map<String, dynamic>.from(meta);
    if (json != null && (json['id'] ?? '').toString().isNotEmpty) return json;
    return null;
  }

  Future<List<Map<String, dynamic>>> fetchStreams({
    required String baseUrl,
    required String type,
    required String id,
  }) async {
    final base = normalizeAddonBaseUrl(baseUrl);
    final url = '$base/stream/${_seg(type)}/${_seg(id)}.json';
    final json = await _getJson(url);
    if (json == null) return const <Map<String, dynamic>>[];
    final streams = json['streams'];
    if (streams is! List) return const <Map<String, dynamic>>[];
    return streams
        .whereType<Map>()
        .map((s) => Map<String, dynamic>.from(s))
        .toList(growable: false);
  }

  String _seg(String value) =>
      Uri.encodeComponent(value.trim()).replaceAll('%3A', ':');

  String _extraSegment(Map<String, String> extra) {
    if (extra.isEmpty) return '';
    final parts = <String>[];
    extra.forEach((key, value) {
      if (key.trim().isEmpty) return;
      parts.add('${Uri.encodeComponent(key).replaceAll('%3A', ':')}'
          '=${Uri.encodeComponent(value)}');
    });
    return parts.join('&');
  }

  Future<Map<String, dynamic>?> _getJson(String url) async {
    late Response<dynamic> response;
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    final pass = await _passHeaders(host);
    try {
      response = await _dio.get<dynamic>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          connectTimeout: defaultTimeout,
          sendTimeout: defaultTimeout,
          receiveTimeout: defaultTimeout,
          headers: pass,
          validateStatus: (status) => status != null,
        ),
      );
    } on DioException catch (error) {
      final type = error.type;
      if (type == DioExceptionType.connectionTimeout ||
          type == DioExceptionType.sendTimeout ||
          type == DioExceptionType.receiveTimeout) {
        throw StremioException('Add-on timed out');
      }
      throw StremioException('Add-on unreachable');
    }
    final status = response.statusCode ?? 0;
    if (_isChallenge(response)) {
      challenged[host] = url;
      throw StremioException('Blocked by Cloudflare');
    }
    if (status < 200 || status >= 300) {
      if (status == 429) throw StremioException('Add-on rate limited (429)');
      throw StremioException('Add-on answered HTTP $status');
    }
    challenged.remove(host);
    final data = response.data;
    if (data == null) return null;
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String) {
      if (data.trim().isEmpty) return null;
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
        throw StremioException('Add-on returned JSON that is not an object');
      } on FormatException {
        throw StremioException('Add-on returned invalid JSON');
      }
    }
    throw StremioException('Add-on returned an unexpected answer');
  }
}
