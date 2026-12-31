import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../app_state.dart';
import '../db/app_database.dart';
import '../models.dart';
import '../plugin/stremio_runtime.dart';
import 'package:ffmpeg_kit_flutter_new_min/ffmpeg_kit.dart';

class CrossModuleAudioResult {
  const CrossModuleAudioResult({
    required this.path,
    required this.moduleName,
  });

  final String path;
  final String moduleName;
}

class CrossModuleAudioService {
  const CrossModuleAudioService(this.state);

  final AppState state;

  Future<StreamSource?> findSource({
    required InstalledModule currentModule,
    required MediaItem item,
    required Episode? episode,
    required StreamSource currentSource,
    required String targetLanguage,
  }) async {
    if (targetLanguage.trim().isEmpty) return null;
    final lang = targetLanguage.trim().toLowerCase();
    final currentLang = (currentSource.language ?? '').trim().toLowerCase();
    if (currentLang == lang || (lang == 'en' && currentSource.isDub)) {
      return null;
    }
    for (final module in state.installed) {
      if (module.moduleId == currentModule.moduleId) continue;
      final runtime = await state.runtimeFor(module);
      List<StreamSource> sources;
      try {
        sources = await runtime.sources(item, episode: episode).timeout(
              const Duration(seconds: 8),
            );
      } catch (_) {
        continue;
      }
      for (final source in sources) {
        final sourceLang = (source.language ?? '').trim().toLowerCase();
        final isMatch = sourceLang == lang ||
            (lang == 'en' && source.isDub) ||
            source.audio.toLowerCase() == lang;
        if (!isMatch) continue;
        if (item.title.trim().isEmpty) continue;
        return source;
      }
    }
  }

  Future<CrossModuleAudioResult?> findAndMux({
    required InstalledModule currentModule,
    required MediaItem item,
    required Episode? episode,
    required StreamSource currentSource,
    required String targetLanguage,
    required String currentVideoPath,
  }) async {
    if (targetLanguage.trim().isEmpty) return null;
    final lang = targetLanguage.trim().toLowerCase();
    // Do not replace audio when the current source already carries it.
    final currentLang = (currentSource.language ?? '').trim().toLowerCase();
    if (currentLang == lang || (lang == 'en' && currentSource.isDub)) {
      return null;
    }

    final source = await findSource(
      currentModule: currentModule,
      item: item,
      episode: episode,
      currentSource: currentSource,
      targetLanguage: targetLanguage,
    );
    if (source == null) return null;
    final module = state.installed.firstWhere(
      (m) => m.moduleId != currentModule.moduleId,
      orElse: () => currentModule,
    );
    try {
          final dir = await getTemporaryDirectory();
          final out = File(p.join(
            dir.path,
            'vesper_dual_${currentModule.moduleId}_${module.moduleId}.mp4',
          ));
          final cmd =
              '-y -i "$currentVideoPath" -i "${source.url}" -map 0:v:0 -map 1:a:0 -c:v copy -c:a aac -shortest "${out.path}"';
          final session = await FFmpegKit.execute(cmd);
          final rc = await session.getReturnCode();
          if (rc != null && rc.isValueSuccess() && await out.exists()) {
            return CrossModuleAudioResult(
              path: out.path,
              moduleName: module.name,
            );
          }
        } catch (_) {
        }
      return null;
  }
}
