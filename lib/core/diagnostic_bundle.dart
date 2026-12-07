import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_state.dart';
import 'crash_log.dart';
import 'downloads/download_service.dart';
import 'downloads/source_diagnostics.dart';
import 'models.dart';

/// Builds one pasteable/shareable bundle covering everything useful for a bug
/// report: app/module state, cached health, source diagnostics, crash log and
/// download diagnostics. Nothing is uploaded; the bundle is written to a local
/// file the user can attach/share manually.
class DiagnosticBundle {
  DiagnosticBundle._();

  static Future<String> build({
    required AppState state,
    SourceDiagnosticsReport? sourceReport,
  }) async {
    final buffer = StringBuffer()
      ..writeln('Vesper diagnostic bundle')
      ..writeln('generated: ${DateTime.now().toIso8601String()}')
      ..writeln('app version: ${state.appVersion}')
      ..writeln();

    buffer.writeln('== Installed modules ==');
    if (state.installed.isEmpty) {
      buffer.writeln('none');
    } else {
      for (final m in state.installed) {
        final health = state.moduleHealth[m.moduleId];
        buffer.writeln(
          '${m.name} (${m.moduleId}) v${m.version} '
          '${m.enabled ? 'enabled' : 'disabled'}'
          '${m.pinnedVersion != null ? ' pinned=v${m.pinnedVersion}' : ''}'
          '${m.rollbackVersion != null ? ' rollback=v${m.rollbackVersion}' : ''}'
          '${health == null ? '' : ' health=${health.error.isNotEmpty ? 'FAIL' : (health.hasFailure ? 'FAIL' : 'OK')}'}',
        );
        if (health != null && health.error.isNotEmpty) {
          buffer.writeln('  health error: ${health.error}');
        }
      }
    }
    buffer.writeln();

    buffer.writeln('== Repository sources ==');
    buffer.writeln(state.repositoryDiagnostics());
    buffer.writeln();

    if (sourceReport != null) {
      buffer.writeln(sourceReport.toText());
    }

    buffer.writeln('== Downloads ==');
    final downloads = await state.db.downloads();
    if (downloads.isEmpty) {
      buffer.writeln('none');
    } else {
      for (final d in downloads) {
        buffer.writeln(
          '${d.title} [${d.status}] ${d.bytesDone}/${d.bytesTotal} '
          'module=${d.moduleId}',
        );
        final log = d.debugLog?.trim();
        if (log != null && log.isNotEmpty) {
          buffer.writeln('  log: $log');
        }
      }
    }
    buffer.writeln();

    buffer.writeln('== Crash log ==');
    final crash = await CrashLog.read();
    if (crash.trim().isEmpty) {
      buffer.writeln('empty');
    } else {
      buffer.writeln(crash);
    }

    return buffer.toString();
  }

  /// Writes [content] to a temp file and returns its path.
  static Future<String> writeToFile(String content) async {
    final dir = await getTemporaryDirectory();
    final file = File(p.join(
      dir.path,
      'vesper-diagnostics-${DateTime.now().millisecondsSinceEpoch}.txt',
    ));
    await file.writeAsString(content, flush: true);
    return file.path;
  }
}
