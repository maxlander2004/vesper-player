import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:dio/dio.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pub_semver/pub_semver.dart';
import '../log.dart';

/// Result of an update check.
sealed class UpdateCheckResult {
  const UpdateCheckResult();
}

class NoUpdate extends UpdateCheckResult {
  const NoUpdate();
}

class UpdateAvailable extends UpdateCheckResult {
  const UpdateAvailable(this.info);
  final UpdateInfo info;
}

class UpdateCheckFailed extends UpdateCheckResult {
  const UpdateCheckFailed(this.error);
  final Object error;
}

/// Release tags in a GitHub releases Atom feed, in the order GitHub lists
/// them (newest first). Pure so the parsing can be tested without a network.
List<String> releaseTagsFromFeed(String atom) {
  final tags = <String>[];
  for (final entry in RegExp(r'<entry>([\s\S]*?)</entry>').allMatches(atom)) {
    final block = entry.group(1) ?? '';
    final title = RegExp(r'<title>\s*([^<]+?)\s*</title>').firstMatch(block);
    if (title == null) continue;
    final tag = title.group(1)!.trim();
    if (tag.isEmpty) continue;
    tags.add(tag);
  }
  return tags;
}

/// A newer build, as published by `check.json` or a GitHub release.
class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.build,
    required this.apkUrl,
    this.sha256,
    this.changelog = const [],
    this.sizeBytes,
  });

  final String version;
  final int build;
  final String apkUrl;
  final String? sha256;
  final List<String> changelog;
  final int? sizeBytes;
}

/// Checks a URL for a newer build. Supports two shapes:
///
/// 1. The Tuneify-shaped `check.json`:
///    `{ "version": "0.2.0", "build": 2, "apkUrl": "https://...", ... }`
/// 2. A GitHub Releases API response for `/repos/{owner}/{repo}/releases/latest`:
///    `{ "tag_name": "v0.2.0", "body": "...", "assets": [ { "name": "app-release.apk", "browser_download_url": "..." } ] }`
///
/// Nothing here installs anything. It returns what is available and the screen
/// asks the user, because an app that can silently replace itself is a
/// supply-chain hole.
class UpdateChecker {
  UpdateChecker({required this.checkUrl, Dio? dio}) : _dio = dio ?? Dio();

  final String checkUrl;
  final Dio _dio;

  static const String repositoryOwner = 'maxlander2004';
  static const String repositoryName = 'vesper-player';
  static const String repositoryUrl =
      'https://github.com/$repositoryOwner/$repositoryName';

  /// GitHub's releases API. It is unauthenticated here, so it can be rate
  /// limited; [releasesFeedUrl] is the limit-free fallback.
  static const String defaultCheckUrl =
      'https://api.github.com/repos/$repositoryOwner/$repositoryName/releases/latest';

  /// The public releases Atom feed: no token, no rate limit, and it is not
  /// blocked the way an API call can be.
  static const String releasesFeedUrl =
      'https://github.com/$repositoryOwner/$repositoryName/releases.atom';

  /// Returns a sealed result distinguishing no update, available update, and
  /// failure. When the configured manifest does not report an update (or
  /// cannot be reached), the public release feed is checked as well, so a new
  /// GitHub release is never invisible in the app.
  Future<UpdateCheckResult> check() async {
    final primary = await _checkConfigured();
    if (primary is UpdateAvailable) return primary;
    final fallback = await _checkReleaseFeed();
    if (fallback is UpdateAvailable) return fallback;
    return primary;
  }

  Future<UpdateCheckResult> _checkConfigured() async {
    try {
      final url = checkUrl.trim();
      if (url.isEmpty) return const NoUpdate();

      final response = await _dio.get<dynamic>(
        url,
        options: Options(
          responseType: ResponseType.json,
          headers: const {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'Vesper-Update-Checker',
          },
        ),
      );
      final decoded = response.data;
      if (decoded is! Map) return const NoUpdate();

      final info = await PackageInfo.fromPlatform();
      final localVersion = info.version;
      final localBuild = int.tryParse(info.buildNumber) ?? 0;

      // GitHub Releases shape.
      if (decoded.containsKey('tag_name') && decoded['assets'] is List) {
        return await _fromGitHub(decoded, localVersion, localBuild);
      }

      // check.json shape.
      final build = (decoded['build'] as num?)?.toInt() ?? 0;
      final version = decoded['version']?.toString() ?? '';
      final apkUrl = decoded['apkUrl']?.toString() ?? '';
      if (apkUrl.isEmpty) return const NoUpdate();
      if (build <= localBuild && !_isNewerVersion(version, localVersion)) {
        return const NoUpdate();
      }

      final changelog = decoded['changelog'];
      final sizeBytes = (decoded['sizeBytes'] as num?)?.toInt() ??
          (decoded['size'] as num?)?.toInt();
      return UpdateAvailable(UpdateInfo(
        version: version.isEmpty ? localVersion : version,
        build: build == 0 ? localBuild + 1 : build,
        apkUrl: apkUrl,
        sha256: decoded['sha256']?.toString(),
        changelog: changelog is List
            ? changelog.map((e) => e.toString()).toList(growable: false)
            : const <String>[],
        sizeBytes: sizeBytes,
      ));
    } catch (error, stack) {
      AppLog.caught('read the update manifest', error, stack);
      return UpdateCheckFailed(error);
    }
  }

  /// Reads [releasesFeedUrl] and builds the APK link from the tag. The asset
  /// name is fixed by the release workflow (`app-release.apk`).
  Future<UpdateCheckResult> _checkReleaseFeed() async {
    try {
      final response = await _dio.get<String>(
        releasesFeedUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {
            'Accept': 'application/atom+xml, application/xml, text/xml',
            'User-Agent': 'Vesper-Update-Checker',
          },
          validateStatus: (status) => status != null && status == 200,
        ),
      );
      final text = response.data ?? '';
      final info = await PackageInfo.fromPlatform();
      final localVersion = info.version;
      final localBuild = int.tryParse(info.buildNumber) ?? 0;

      for (final tag in releaseTagsFromFeed(text)) {
        final version = tag.replaceFirst(RegExp(r'^v'), '');
        if (version.isEmpty) continue;
        try {
          Version.parse(version.split('+').first);
        } catch (_) {
          continue;
        }
        if (!_isNewerVersion(version, localVersion)) continue;
        final apkName = 'Vesper-Player-v$version.apk';
        final apkUrl = '$repositoryUrl/releases/download/$tag/$apkName';
        return UpdateAvailable(UpdateInfo(
          version: version,
          build: localBuild + 1,
          apkUrl: apkUrl,
          sha256: await _fetchChecksum(tag, apkName),
        ));
      }
      return const NoUpdate();
    } catch (error, stack) {
      AppLog.caught('read the release feed', error, stack);
      return UpdateCheckFailed(error);
    }
  }

  Future<String?> _fetchChecksum(String tag, String apkName) async {
    try {
      final response = await _dio.get<String>(
        '$repositoryUrl/releases/download/$tag/SHA256SUMS',
        options: Options(responseType: ResponseType.plain),
      );
      for (final line in (response.data ?? '').split('\n')) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length >= 2 && parts.last.replaceFirst('./', '') == apkName) {
          return parts.first;
        }
      }
    } catch (e, s) {
      AppLog.caught('read the published checksum', e, s);
    }
    return null;
  }

  Future<UpdateCheckResult> _fromGitHub(
    Map decoded,
    String localVersion,
    int localBuild,
  ) async {
    final tag = decoded['tag_name']?.toString() ?? '';
    final version = tag.replaceFirst(RegExp(r'^v'), '');
    if (version.isEmpty) return const NoUpdate();
    if (!_isNewerVersion(version, localVersion)) return const NoUpdate();

    final assets = decoded['assets'] as List;
    String? apkUrl;
    String? apkName;
    int? apkSize;
    for (final a in assets) {
      if (a is! Map) continue;
      final name = a['name']?.toString() ?? '';
      if (!name.toLowerCase().endsWith('.apk')) continue;
      // Prefer the universal (non-split) APK.
      if (name == 'app-release.apk' ||
          name == 'Vesper-Player-v$version.apk' ||
          (!name.contains('arm') &&
              !name.contains('x86') &&
              !name.contains('v7a') &&
              !name.contains('v8a'))) {
        apkUrl = a['browser_download_url']?.toString();
        apkName = name;
        apkSize = (a['size'] as num?)?.toInt();
        break;
      }
    }
    if (apkUrl == null || apkUrl.isEmpty) {
      // Fall back to first apk.
      for (final a in assets) {
        if (a is Map &&
            (a['name']?.toString() ?? '').toLowerCase().endsWith('.apk')) {
          apkUrl = a['browser_download_url']?.toString();
          apkName = a['name']?.toString();
          apkSize = (a['size'] as num?)?.toInt();
          break;
        }
      }
    }
    if (apkUrl == null || apkUrl.isEmpty) return const NoUpdate();

    // Try to fetch a SHA256SUMS asset for verification.
    String? sha;
    for (final a in assets) {
      if (a is Map &&
          (a['name']?.toString() ?? '').toUpperCase() == 'SHA256SUMS') {
        try {
          final r = await _dio.get<String>(
            a['browser_download_url']?.toString() ?? '',
            options: Options(responseType: ResponseType.plain),
          );
          final text = r.data ?? '';
          for (final line in text.split('\n')) {
            final parts = line.trim().split(RegExp(r'\s+'));
            // sha256sum writes the name as ./app-release.apk
            if (parts.length >= 2 &&
                parts.last.replaceFirst('./', '') == apkName) {
              sha = parts.first;
            }
          }
        } catch (e, s) {
          AppLog.caught('read the release checksums', e, s);
        }
        break;
      }
    }

    final body = decoded['body']?.toString() ?? '';
    final changelog = body
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.startsWith('-') || e.startsWith('*'))
        .map((e) => e.replaceFirst(RegExp(r'^[-*]\s*'), ''))
        .where((e) => e.isNotEmpty)
        .toList(growable: false);

    return UpdateAvailable(UpdateInfo(
      version: version,
      build: localBuild + 1,
      apkUrl: apkUrl,
      sha256: sha,
      changelog: changelog,
      sizeBytes: apkSize,
    ));
  }

  bool _isNewerVersion(String remote, String local) {
    try {
      final r = Version.parse(remote.split('+').first);
      final l = Version.parse(local.split('+').first);
      return r > l;
    } catch (e, s) {
      AppLog.caught('compare the update versions', e, s);
      return remote != local && remote.compareTo(local) > 0;
    }
  }

  /// Downloads the APK to a cache file and verifies it when a checksum was
  /// published. Returns the file for the system installer.
  Future<File> download(
    UpdateInfo info, {
    void Function(double progress)? onProgress,
  }) async {
    // Save to external storage when possible: the system package installer
    // cannot read files in the app-private cache directory on Android 11+.
    Directory dir;
    try {
      dir =
          await getExternalStorageDirectory() ?? await getTemporaryDirectory();
    } on Object catch (e, s) {
      AppLog.caught('read the update folder', e, s);
      dir = await getTemporaryDirectory();
    }
    var updateDir = Directory(p.join(dir.path, 'updates'));
    try {
      if (!await updateDir.exists()) await updateDir.create(recursive: true);
    } catch (_) {
      updateDir = await getTemporaryDirectory();
    }
    final target = File(p.join(updateDir.path, 'vesper-${info.version}.apk'));

    // Clean up older cached APKs so the phone isn't left with stale files.
    try {
      for (final f in updateDir.listSync()) {
        if (f is File && f.path.endsWith('.apk') && f.path != target.path) {
          await f.delete();
        }
      }
    } catch (e, s) {
      AppLog.caught('delete the mismatched update file', e, s);
    }

    await _dio.download(
      info.apkUrl,
      target.path,
      onReceiveProgress: (received, total) {
        if (total > 0) onProgress?.call((received / total).clamp(0.0, 1.0));
      },
    );

    final expected = info.sha256;
    if (expected == null || expected.isEmpty) {
      await target.delete();
      throw StateError(
        'The release did not publish a checksum. Refusing to install an '
        'unverified update.',
      );
    }
    final digest = await compute(_hashFileSync, target.path);
    if (digest.toLowerCase() != expected.toLowerCase()) {
      await target.delete();
      throw StateError(
        'The downloaded update did not match its published checksum and was '
        'deleted.',
      );
    }
    return target;
  }
}

String _hashFileSync(String path) {
  final bytes = File(path).readAsBytesSync();
  return sha256.convert(bytes).toString();
}
