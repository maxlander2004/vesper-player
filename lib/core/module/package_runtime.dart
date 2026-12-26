import 'dart:io';

import 'package:path/path.dart' as p;

import '../db/app_database.dart';
import '../models.dart';
import '../plugin/plugin.dart';
import 'module_runtime.dart';

/// What an installed package contains, summarised for humans.
class PackageContents {
  PackageContents(this.files);

  final List<String> files;

  Map<String, int> get extensions {
    final counts = <String, int>{};
    for (final file in files) {
      var ext = p.extension(file).toLowerCase();
      if (ext.isEmpty) ext = '(none)';
      counts[ext] = (counts[ext] ?? 0) + 1;
    }
    return counts;
  }

  bool get hasNativeCode => files.any((f) {
        final lower = f.toLowerCase();
        return lower.endsWith('.dex') ||
            lower.endsWith('.so') ||
            lower.endsWith('.jar') ||
            lower.endsWith('.apk');
      });

  bool get hasJavaScript => files.any((f) => f.toLowerCase().endsWith('.js'));

  String get summary =>
      extensions.entries.map((e) => '${e.key} x${e.value}').join(', ');

  /// The honest answer to "can this client run this package?"
  String describe(String moduleName) {
    if (hasNativeCode) {
      return '$moduleName ships native code (${summary.isEmpty ? 'none' : summary}). '
          'This is a DEX/native module: no JavaScript engine can execute it, so '
          'it needs an Android host that loads it as code. See '
          'docs/CONTRACT-V4.md, outcome B.';
    }
    if (hasJavaScript) {
      return '$moduleName contains JavaScript (${summary.isEmpty ? 'none' : summary}), '
          'but this build hosts no JavaScript engine and Contract V4 does not '
          'document an entry point.';
    }
    return '$moduleName contains no JavaScript and no native code '
        '(${summary.isEmpty ? 'none' : summary}). Its contract is unknown, so '
        'this client cannot run it.';
  }
}

/// The runtime for modules this client can install but not execute.
///
/// The catalogue publishes binary-only signed packages built for Synthetiq
/// Player, and Contract V4 is undocumented ([docs/CONTRACT-V4.md]). Nothing
/// here pretends otherwise: [load] inspects the package and throws
/// [ModuleRuntimeException.unimplemented] with the reason, so the UI can show
/// what is on disk instead of a spinner that never ends.
///
/// The previous draft hosted a JavaScript attempt through `flutter_js`. That
/// plugin still applies the Kotlin Gradle Plugin itself, and Flutter 3.50 fails
/// `:flutter_js:compileReleaseKotlin`, which broke every Android build — even
/// the ones that never touched a module. It was removed until an engine that
/// respects the platform toolchain is chosen.
class ModulePackageRuntime implements ModuleRuntime {
  InstalledModule? _module;
  PackageContents? _contents;

  PackageContents? get contents => _contents;

  @override
  String get describe {
    final module = _module;
    if (module == null) return 'not loaded';
    return 'inspection only: ${_contents?.files.length ?? 0} files';
  }

  @override
  Future<void> load(InstalledModule module) async {
    _module = module;
    final dir = Directory(module.installPath);
    if (!await dir.exists()) {
      throw ModuleRuntimeException(
        'The installed files for ${module.name} are missing from disk.',
      );
    }
    final contents = await inspect(module.installPath);
    _contents = contents;
    throw ModuleRuntimeException.unimplemented(contents.describe(module.name));
  }

  @override
  Future<void> dispose() async {
    _module = null;
    _contents = null;
  }

  @override
  Future<List<HomeSection>> homeSections({int page = 1}) async =>
      _notRunnableSections('homeSections');

  @override
  Future<List<MediaItem>> home({int page = 1}) async => _notRunnable('home');

  @override
  Future<List<MediaItem>> search(String query, {int page = 1}) async =>
      _notRunnable('search');

  @override
  Future<List<MediaItem>> liveChannels() async => const <MediaItem>[];

  @override
  Future<List<HomeSection>> liveSections({int page = 1}) async =>
      const <HomeSection>[];

  @override
  Future<MediaDetail> detail(MediaItem item) async => _notRunnable('detail');

  @override
  Future<List<StreamSource>> sources(MediaItem item, {Episode? episode}) async =>
      _notRunnable('sources');

  @override
  Future<List<String>> images(MediaItem item) async => const <String>[];

  Never _notRunnableSections(String call) {
    final module = _module;
    final contents = _contents;
    final reason = contents == null
        ? 'no package has been inspected yet'
        : contents.describe(module?.name ?? 'This module');
    throw ModuleRuntimeException.unimplemented(
      '$call() cannot run: $reason',
    );
  }

  Never _notRunnable(String call) {
    final module = _module;
    final contents = _contents;
    final reason = contents == null
        ? 'no package has been inspected yet'
        : contents.describe(module?.name ?? 'This module');
    throw ModuleRuntimeException.unimplemented(
      '$call() cannot run: $reason',
    );
  }

  /// Lists what an unpacked package contains. Cheap, and no code is executed.
  static Future<PackageContents> inspect(String installPath) async {
    final files = <String>[];
    final dir = Directory(installPath);
    if (await dir.exists()) {
      await for (final entity
          in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          files.add(p.relative(entity.path, from: installPath));
        }
      }
    }
    return PackageContents(files);
  }
}
