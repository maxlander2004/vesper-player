import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../models.dart';
import 'repository_source.dart';

class CatalogueException implements Exception {
  CatalogueException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Everything one fetch of a repository produced, plus what did not line up.
class CatalogueSnapshot {
  const CatalogueSnapshot({
    required this.repositoryUrl,
    required this.repository,
    this.catalogue,
    this.sums = const {},
    this.modules = const [],
    this.warnings = const [],
    this.sources = const <RepositorySourceStatus>[],
    this.loadedAt,
  });

  final String repositoryUrl;
  final RepositoryIndex repository;
  final CatalogueIndex? catalogue;

  /// Basename to SHA-256, from `SHA256SUMS`.
  final Map<String, String> sums;
  final List<CatalogueModule> modules;
  final List<String> warnings;

  /// Per-repository load status for multi-source catalogues.
  final List<RepositorySourceStatus> sources;
  final DateTime? loadedAt;

  Map<String, String> get defaultModules =>
      catalogue?.defaultModules ?? const <String, String>{};

  int get bundleVersion =>
      repository.bundle?.version ?? catalogue?.bundleVersion ?? 0;
}

/// Reads a Synthetiq module repository over raw.githubusercontent.
///
/// The repository URL is the human one (`https://github.com/owner/repo`); the
/// branch is discovered rather than assumed.
class CatalogueClient {
  CatalogueClient({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 30),
              headers: const {'User-Agent': 'VesperPlayer/0.1'},
            ));

  final Dio _dio;

  static const String defaultRepositoryUrl =
      'https://github.com/kas021/Synthetiq-Modules';

  Future<CatalogueSnapshot> load(
    String repositoryUrl, {
    String sourceUrl = '',
    String sourceName = '',
    bool sourceIsPrimary = false,
  }) async {
    final (owner, repo) = _parseRepository(repositoryUrl);
    final branch = await _resolveBranch(owner, repo);
    final raw = 'https://raw.githubusercontent.com/$owner/$repo/$branch';
    final warnings = <String>[];

    final repository = RepositoryIndex.fromJson(
      await _getJson('$raw/repository.json'),
    );
    if (!repository.enabled) {
      throw CatalogueException('Repository is disabled.');
    }
    if (repository.schemaVersion > 1) {
      throw CatalogueException(
        'Unsupported repository schema version ${repository.schemaVersion} (max 1).',
      );
    }

    CatalogueIndex? catalogue;
    try {
      catalogue =
          CatalogueIndex.fromJson(await _getJson('$raw/catalogue.json'));
    } on Object catch (error) {
      warnings.add('catalogue.json could not be read: $error');
    }
    if (catalogue != null) {
      if (!catalogue.enabled) {
        throw CatalogueException('Catalogue is disabled.');
      }
      if (catalogue.schemaVersion > 1) {
        throw CatalogueException(
          'Unsupported catalogue schema version ${catalogue.schemaVersion} (max 1).',
        );
      }
      if (catalogue.repositoryId.isNotEmpty &&
          repository.repositoryId.isNotEmpty &&
          catalogue.repositoryId != repository.repositoryId) {
        throw CatalogueException(
          'Catalogue repositoryId (${catalogue.repositoryId}) does not match '
          'repository repositoryId (${repository.repositoryId}).',
        );
      }
    }

    var sums = const <String, String>{};
    try {
      sums = _parseSums(await _getText('$raw/SHA256SUMS'));
    } on Object catch (_) {
      warnings.add(
        'SHA256SUMS could not be read; falling back to per-release checksums.',
      );
    }

    final entries = catalogue?.byFileName ?? const <String, CatalogueEntry>{};

    final seenReleaseNames = <String>{};
    for (final release in repository.modules) {
      if (!seenReleaseNames.add(release.fileName)) {
        warnings.add('Duplicate zip basename in repository.json: ${release.fileName}');
      }
    }
    final seenCatalogueNames = <String>{};
    for (final entry in catalogue?.modules ?? const <CatalogueEntry>[]) {
      if (!seenCatalogueNames.add(entry.fileName)) {
        warnings.add('Duplicate zip basename in catalogue.json: ${entry.fileName}');
      }
    }

    String resolveUrl(String value) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return trimmed;
      final uri = Uri.tryParse(trimmed);
      if (uri != null && uri.hasScheme) return trimmed;
      return Uri.parse(raw).resolve(trimmed).toString();
    }

    final resolvedSourceUrl =
        sourceUrl.trim().isEmpty ? repositoryUrl : sourceUrl.trim();
    final resolvedSourceName =
        sourceName.trim().isEmpty ? repository.name : sourceName.trim();

    final modules = <CatalogueModule>[
      for (final release in repository.modules)
        CatalogueModule(
          release: ModuleRelease(
            moduleId: release.moduleId,
            familyId: release.familyId,
            identity: release.identity,
            contentType: release.contentType,
            version: release.version,
            minAppVersion: release.minAppVersion,
            packageUrl: resolveUrl(release.packageUrl),
            // Keep the raw published path: it is part of the signed message,
            // so resolving it would break signature verification.
            packagePath: release.packagePath,
            sha256: release.sha256,
            signature: release.signature,
            moduleFamilyId: release.moduleFamilyId,
            identityNumber: release.identityNumber,
          ),
          entry: entries[release.fileName],
          checksumFromSums: sums[release.fileName],
          sourceUrl: resolvedSourceUrl,
          sourceName: resolvedSourceName,
          sourceIsPrimary: sourceIsPrimary,
          repositoryPublishedAtMs: repository.publishedAtMs,
        ),
    ];

    final releaseNames = repository.byFileName.keys.toSet();
    for (final entry in catalogue?.modules ?? const <CatalogueEntry>[]) {
      if (!releaseNames.contains(entry.fileName)) {
        warnings.add(
          '${entry.fileName}: listed in catalogue.json but missing from '
          'repository.json, so it cannot be installed.',
        );
      }
    }
    for (final module in modules) {
      if (module.entry == null) {
        warnings.add('${module.fileName}: no presentation entry; installable, '
            'but it will not appear in Browse.');
      }
      if (module.checksumConflict) {
        warnings.add('${module.fileName}: SHA256SUMS and release metadata '
            'publish different checksums. The repository is mid-publish, so '
            'installing now is not recommended.');
      }
      if (module.checksum == null) {
        warnings.add('${module.fileName}: no checksum published, so the '
            'download cannot be verified. Install is disabled.');
      }
    }

    modules.sort((a, b) {
      if (a.recommended != b.recommended) return a.recommended ? -1 : 1;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });

    return CatalogueSnapshot(
      repositoryUrl: repositoryUrl,
      repository: repository,
      catalogue: catalogue,
      sums: sums,
      modules: List.unmodifiable(modules),
      warnings: List.unmodifiable(warnings),
      sources: <RepositorySourceStatus>[
        RepositorySourceStatus(
          url: resolvedSourceUrl,
          name: resolvedSourceName,
          repositoryId: repository.repositoryId,
          publishedAt: repository.publishedAt,
          moduleCount: modules.length,
          enabled: true,
          loadedAt: DateTime.now(),
        ),
      ],
      loadedAt: DateTime.now(),
    );
  }

  static CatalogueSnapshot mergeCatalogueSources(
    List<CatalogueSnapshot> loaded,
    List<RepositorySourceStatus> statuses,
  ) {
    if (loaded.isEmpty) {
      throw ArgumentError('loaded must not be empty');
    }
    final primary = loaded.first;
    final seen = <String>{};
    final merged = <CatalogueModule>[];
    final warnings = <String>[];
    final duplicateNotes = <String>[];

    for (final snap in loaded) {
      warnings.addAll(
        snap.warnings.map((w) => '${snap.repository.name}: $w'),
      );
      for (final module in snap.modules) {
        final duplicate = merged
            .where((m) => m.moduleId == module.moduleId)
            .toList(growable: false);
        if (duplicate.isNotEmpty) {
          duplicateNotes.add(
            '${module.title}: available from ${module.sourceLabel} '
            'and ${duplicate.map((m) => m.sourceLabel).join(', ')} '
            '(versions ${[module.version, ...duplicate.map((m) => m.version)].join(', ')})',
          );
        }
        final key = '${module.moduleId}|${module.sourceUrl}|${module.version}';
        if (seen.contains(key)) continue;
        seen.add(key);
        merged.add(module);
      }
    }

    merged.sort((a, b) {
      if (a.recommended != b.recommended) return a.recommended ? -1 : 1;
      final versionCompare = compareVersions(b.version, a.version);
      if (versionCompare != 0) return versionCompare;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });

    if (duplicateNotes.isNotEmpty) {
      warnings.add(
        'Duplicate module ids across sources were retained so the sources '
        'can back each other up: ${duplicateNotes.join('; ')}.',
      );
    }

    return CatalogueSnapshot(
      repositoryUrl: primary.repositoryUrl,
      repository: primary.repository,
      catalogue: primary.catalogue,
      sums: primary.sums,
      modules: List<CatalogueModule>.unmodifiable(merged),
      warnings: List<String>.unmodifiable(warnings),
      sources: List<RepositorySourceStatus>.unmodifiable(statuses),
      loadedAt: DateTime.now(),
    );
  }

  /// Streams a published package to [target] without loading it all into
  /// memory.
  Future<File> fetchPackageToFile(String url, File target) async {
    // GitHub release assets are served from a short-lived signed URL that is
    // handed out via a 302 redirect. dio must follow it and keep the headers
    // that GitHub's edge expects (a real User-Agent and Accept); without them
    // the asset host answers 403. Retry once on a 403 in case the signed URL
    // expired between the catalogue load and the download.
    late Response<ResponseBody> response;
    try {
      response = await _dio.get<ResponseBody>(
        url,
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: true,
          maxRedirects: 5,
          headers: const {
            'User-Agent': 'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
            'Accept': '*/*',
            'Accept-Encoding': 'identity',
          },
          validateStatus: (status) => status != null && status < 500,
        ),
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 403) {
        // Retry once; the signed URL may have rotated.
        response = await _dio.get<ResponseBody>(
          url,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: true,
            maxRedirects: 5,
            headers: const {
              'User-Agent': 'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 '
                  '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
              'Accept': '*/*',
              'Accept-Encoding': 'identity',
            },
          ),
        );
      } else {
        rethrow;
      }
    }
    if (response.statusCode != null &&
        (response.statusCode! < 200 || response.statusCode! >= 300)) {
      throw CatalogueException(
        'Download failed for $url (HTTP ${response.statusCode}).',
      );
    }
    final body = response.data;
    if (body == null) throw CatalogueException('Empty response for $url');
    final sink = target.openWrite();
    await for (final chunk in body.stream) {
      sink.add(chunk);
    }
    await sink.flush();
    await sink.close();
    return target;
  }

  (String, String) _parseRepository(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.host.isEmpty) {
      throw CatalogueException('Not a repository URL: $url');
    }
    if (uri.host.toLowerCase() != 'github.com') {
      throw CatalogueException(
        'Repository host must be github.com, got ${uri.host}',
      );
    }
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length < 2) {
      throw CatalogueException(
        'Expected a GitHub URL like https://github.com/owner/repo, got $url',
      );
    }
    var repo = segments[1];
    if (repo.endsWith('.git')) repo = repo.substring(0, repo.length - 4);
    return (segments[0], repo);
  }

  Future<String> _resolveBranch(String owner, String repo) async {
    // A slow or flaky mobile connection must not be reported as "no
    // repository.json". Try each branch a few times with a generous timeout
    // and surface the real reason when GitHub cannot be reached.
    Object? lastError;
    bool sawNotFound = false;
    for (final branch in const ['main', 'master']) {
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          final response = await _dio.get<String>(
            'https://raw.githubusercontent.com/$owner/$repo/$branch/repository.json',
            options: Options(
              responseType: ResponseType.plain,
              connectTimeout: _branchTimeout,
              sendTimeout: _branchTimeout,
              receiveTimeout: _branchTimeout,
              validateStatus: (status) => status != null && status < 500,
            ),
          );
          if (response.statusCode == 200 && response.data != null) return branch;
          if (response.statusCode == 404) {
            sawNotFound = true;
            lastError = DioException(
              requestOptions: RequestOptions(path: response.realUri.toString()),
              response: response,
              type: DioExceptionType.badResponse,
              error: 'HTTP 404',
            );
            break;
          }
          lastError = DioException(
            requestOptions: RequestOptions(path: response.realUri.toString()),
            response: response,
            type: DioExceptionType.badResponse,
            error: 'HTTP ${response.statusCode}',
          );
        } on DioException catch (error) {
          lastError = error;
          if (attempt < 2) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            continue;
          }
        } on Object catch (error) {
          lastError = error;
          if (attempt < 2) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            continue;
          }
        }
        break;
      }
      if (sawNotFound) break;
    }

    if (lastError is DioException) {
      final type = lastError.type;
      if (type == DioExceptionType.connectionTimeout ||
          type == DioExceptionType.sendTimeout ||
          type == DioExceptionType.receiveTimeout ||
          type == DioExceptionType.connectionError) {
        throw CatalogueException(
          'Could not reach GitHub. Check your internet.',
        );
      }
    } else if (lastError is SocketException) {
      throw CatalogueException('Could not reach GitHub. Check your internet.');
    }
    if (sawNotFound) {
      throw CatalogueException(
        'No repository.json found on main or master for $owner/$repo',
      );
    }
    final reason = lastError?.toString() ?? 'unknown error';
    if (reason.toLowerCase().contains('timeout') ||
        reason.toLowerCase().contains('socket') ||
        reason.toLowerCase().contains('connection')) {
      throw CatalogueException('Could not reach GitHub. Check your internet.');
    }
    throw CatalogueException(
      'No repository.json found on main or master for $owner/$repo',
    );
  }

  static const Duration _branchTimeout = Duration(seconds: 30);
  static const Duration _metadataTimeout = Duration(seconds: 30);

  Future<String> _getText(String url) async {
    final response = await _dio.get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        connectTimeout: _metadataTimeout,
        sendTimeout: _metadataTimeout,
        receiveTimeout: _metadataTimeout,
      ),
    );
    final data = response.data;
    if (data == null) throw CatalogueException('Empty response for $url');
    return data;
  }

  Future<Map<String, dynamic>> _getJson(String url) async {
    final text = await _getText(url);
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw CatalogueException('$url is not a JSON object');
      }
      return decoded;
    } on FormatException catch (error) {
      throw CatalogueException('$url is not valid JSON: ${error.message}');
    }
  }

  /// `SHA256SUMS` lines are `<hash><two spaces><path>`.
  Map<String, String> _parseSums(String text) {
    final result = <String, String>{};
    for (final line in const LineSplitter().convert(text)) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final match = RegExp(r'^([0-9a-fA-F]{64})\s+(.+)$').firstMatch(trimmed);
      if (match == null) continue;
      final hash = match.group(1)!.toLowerCase();
      final path = match.group(2)!.trim();
      result[path.split('/').last] = hash;
    }
    return result;
  }
}
