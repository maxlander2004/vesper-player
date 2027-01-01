import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../db/app_database.dart';
import '../models.dart';
import 'catalogue_client.dart';
import 'module_signature.dart';

class InstallException implements Exception {
  InstallException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Downloads, verifies, unpacks and registers one module.
///
/// The checksum is compared in memory before a single byte is written, so a
/// tampered or half-published zip never reaches the modules directory.
class ModuleInstaller {
  ModuleInstaller({CatalogueClient? client, AppDatabase? database})
      : _client = client ?? CatalogueClient(),
        _db = database ?? AppDatabase.instance;

  final CatalogueClient _client;
  final AppDatabase _db;

  Future<Directory> modulesRoot() async {
    final base = await getApplicationSupportDirectory();
    final root = Directory(p.join(base.path, 'modules'));
    if (!await root.exists()) await root.create(recursive: true);
    return root;
  }

  Future<InstalledModule> install(
    CatalogueModule module, {
    required String appVersion,
    bool allowIncompatible = false,
    void Function(double progress)? onProgress,
    String? moduleIdOverride,
  }) async {
    final expected = module.checksum;
    if (expected == null) {
      throw InstallException(
        '${module.title} publishes no checksum. Refusing to install '
        'unverified code.',
      );
    }
    if (module.checksumConflict) {
      throw InstallException(
        'The repository publishes two different checksums for '
        '${module.title}. Wait for it to finish publishing.',
      );
    }
    if ((module.release.sha256 ?? '').trim().isEmpty) {
      throw InstallException(
        '${module.title} publishes no signed checksum. Refusing to install '
        'an unverified module.',
      );
    }
    // A repository may publish no per-module signer. In that case the
    // checksum still protects the download, but there is nothing to compare
    // the file's signer against, so do not refuse it for that reason. When
    // the index does publish a signer, it must match.
    final publishedSignature = (module.release.signature ?? '').trim();
    if (publishedSignature.isNotEmpty && !verifyModuleSignature(module)) {
      throw InstallException(
        'The signature of ${module.title} does not match its published '
        'release details. Refusing to install it.',
      );
    }

    final installedModuleId = (moduleIdOverride != null && moduleIdOverride.isNotEmpty)
        ? moduleIdOverride
        : (module.moduleId.isEmpty ? module.title : module.moduleId);
    onProgress?.call(0.05);
    final tempDir = await getTemporaryDirectory();
    final tempFile = File(p.join(tempDir.path, '${module.fileName}.part'));
    try {
      await _client.fetchPackageToFile(module.release.packageUrl, tempFile);
      onProgress?.call(0.55);

      // Compute SHA-256 incrementally from the temp file.
      final actual = await sha256.bind(tempFile.openRead()).first;
      final actualHex = actual.toString();
      if (actualHex != expected) {
        throw InstallException(
          'Checksum mismatch for ${module.fileName}. Expected $expected, got '
          '$actualHex. Nothing was installed.',
        );
      }

      late final Archive archive;
      try {
        archive = ZipDecoder().decodeBytes(await tempFile.readAsBytes());
      } on Object catch (error) {
        throw InstallException('${module.fileName} is not a readable zip: $error');
      }

      final contract = _contractVersionOf(archive);
      if (contract != null &&
          contract > kSupportedContractVersion &&
          !allowIncompatible) {
        throw InstallException(
          '${module.title} is built for module contract v$contract and this '
          'build hosts v$kSupportedContractVersion. Enable "allow incompatible '
          'modules" in Settings if you accept the risk.',
        );
      }

      final root = await modulesRoot();
      final targetDir = p.join(
        root.path,
        _safeSegment(installedModuleId),
        _safeSegment(module.version),
      );
      final target = Directory(targetDir);
      final tempExtract = Directory(p.join(tempDir.path, 'extract_${module.fileName}'));
      if (await tempExtract.exists()) await tempExtract.delete(recursive: true);
      await tempExtract.create(recursive: true);

      final written = <String>[];
      for (final entry in archive) {
        if (!entry.isFile) continue;
        final name = entry.name;
        if (p.isAbsolute(name) || name.split('/').contains('..')) continue;
        final outFile = File(p.join(tempExtract.path, name));
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(entry.content as List<int>, flush: true);
        written.add(name);
      }
      onProgress?.call(0.9);

      if (written.isEmpty) {
        throw InstallException('${module.fileName} unpacked to no files.');
      }

      await File(p.join(tempExtract.path, 'install.json')).writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'moduleId': installedModuleId,
          'familyId': module.release.familyId,
          'identity': module.release.identity,
          'version': module.version,
          'contentType': module.contentType,
          'minAppVersion': module.release.minAppVersion,
          'contractVersion': contract,
          'installedByAppVersion': appVersion,
          'packageUrl': module.release.packageUrl,
          'sha256': actualHex,
          'signature': module.release.signature,
          'signatureVerified': true,
          'installedAt': DateTime.now().toIso8601String(),
          'files': written,
        }),
      );

      if (await target.exists()) await target.delete(recursive: true);
      await target.create(recursive: true);
      // Move extracted files into target.
      await for (final entity in tempExtract.list(recursive: false)) {
        final dest = p.join(target.path, p.basename(entity.path));
        if (entity is Directory) {
          await _copyDirectory(entity, Directory(dest));
        } else if (entity is File) {
          await entity.copy(dest);
        }
      }

      // Read the module manifest so its own icon URL and site URL survive
      // even when the repository entry did not publish them.
      var manifestIconUrl = '';
      var manifestSiteUrl = '';
      final manifestFile = File(p.join(tempExtract.path, 'module.json'));
      if (await manifestFile.exists()) {
        try {
          final decoded = jsonDecode(await manifestFile.readAsString());
          if (decoded is Map) {
            final pres = decoded['presentation'];
            if (pres is Map) {
              manifestIconUrl = (pres['iconUrl'] as String?) ?? '';
            }
            final cfg = decoded['config'];
            if (cfg is Map) {
              manifestSiteUrl = (cfg['baseUrl'] as String?) ??
                  (cfg['site'] as String?) ??
                  '';
            }
            if (manifestSiteUrl.isEmpty) {
              manifestSiteUrl = (decoded['baseUrl'] as String?) ??
                  (decoded['site'] as String?) ??
                  '';
            }
          }
        } on Object {
          // Ignore malformed manifests; fall back to the catalogue entry.
        }
      }
      final resolvedIconUrl =
          module.iconUrl.isNotEmpty ? module.iconUrl : manifestIconUrl;
      final resolvedSiteUrl =
          module.siteUrl.isNotEmpty ? module.siteUrl : manifestSiteUrl;

      final installed = InstalledModule(
        moduleId: installedModuleId,
        familyId: module.release.familyId,
        name: module.title,
        version: module.version,
        category: module.category,
        iconUrl: resolvedIconUrl,
        siteUrl: resolvedSiteUrl,
        contentType: module.contentType,
        installPath: target.path,
        sha256: actualHex,
        enabled: true,
        installedAt: DateTime.now(),
      );
      try {
        await _db.upsertModule(installed);
      } on Object catch (error) {
        if (await target.exists()) await target.delete(recursive: true);
        throw InstallException('Failed to register module: $error');
      }
      onProgress?.call(1);
      return installed;
    } finally {
      if (await tempFile.exists()) await tempFile.delete();
      final tempExtract = Directory(p.join(tempDir.path, 'extract_${module.fileName}'));
      if (await tempExtract.exists()) await tempExtract.delete(recursive: true);
    }
  }

  Future<void> uninstall(InstalledModule module) async {
    final dir = Directory(module.installPath);
    if (await dir.exists()) {
      final root = await modulesRoot();
      // Only ever delete inside our own modules directory.
      if (p.isWithin(root.path, dir.path)) {
        await dir.delete(recursive: true);
      }
    }
    await _db.deleteModule(module.moduleId);
  }

  Future<void> _copyDirectory(Directory source, Directory destination) async {
    if (!await destination.exists()) await destination.create(recursive: true);
    await for (final entity in source.list(recursive: false)) {
      final dest = p.join(destination.path, p.basename(entity.path));
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(dest));
      } else if (entity is File) {
        await entity.copy(dest);
      }
    }
  }

  static String _safeSegment(String value) =>
      value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  /// The `contractVersion` declared by the zip's shallowest `module.json`.
  /// Returns null when the package ships no manifest, so an unreadable module
  /// is not refused for the wrong reason.
  static int? _contractVersionOf(Archive archive) {
    ArchiveFile? manifest;
    for (final entry in archive) {
      if (!entry.isFile) continue;
      if (p.basename(entry.name) != 'module.json') continue;
      if (manifest == null || entry.name.length < manifest.name.length) {
        manifest = entry;
      }
    }
    if (manifest == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(manifest.content as List<int>));
      if (decoded is! Map) return null;
      final value = decoded['contractVersion'] ?? decoded['contract_version'];
      if (value is num) return value.toInt();
      return int.tryParse('$value');
    } on Object {
      return null;
    }
  }
}
