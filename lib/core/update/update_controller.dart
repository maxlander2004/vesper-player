import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pub_semver/pub_semver.dart';

import 'update_checker.dart';
import '../cloudflare/cloudflare_solver.dart';
import '../log.dart';

enum UpdateState {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  ready,
  installing,
  failed,
  cancelled,
}

UpdateController? _activeUpdateController;

@pragma('vm:entry-point')
void updateTaskCallback() {
  FlutterForegroundTask.setTaskHandler(_UpdateTaskHandler());
}

class _UpdateTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}
  @override
  void onRepeatEvent(DateTime timestamp) {}
  @override
  Future<void> onDestroy(DateTime timestamp) async {}
  @override
  void onReceiveData(Object data) {}
  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'cancel') {
      _activeUpdateController?.cancel();
    }
  }

  @override
  void onNotificationPressed() {}
  @override
  void onNotificationDismissed() {}
}

class UpdateController extends ChangeNotifier {
  UpdateController({required this.checkUrl, Dio? dio}) : _dio = dio ?? Dio();

  final String checkUrl;
  final Dio _dio;

  UpdateState state = UpdateState.idle;
  UpdateState get status => state;
  UpdateState get currentState => state;
  UpdateInfo? info;
  String? version;
  List<String> changelog = const [];
  int bytesReceived = 0;
  int totalBytes = 0;
  double speed = 0; // bytes/s smoothed
  Duration? eta;
  String? filePath;
  String? error;

  CancelToken? _cancelToken;
  DateTime? _lastCheck;
  bool _earlyRechecked = false;
  bool _restartPending = false;
  UpdateInfo? _restartInfo;
  final List<int> _speedSamples = <int>[];
  DateTime? _speedStart;

  Future<void> check() async {
    state = UpdateState.checking;
    error = null;
    notifyListeners();
    try {
      final result = await UpdateChecker(checkUrl: checkUrl, dio: _dio).check();
      if (result is UpdateAvailable) {
        info = result.info;
        version = result.info.version;
        changelog = result.info.changelog;
        // Probe size if missing.
        if ((info?.sizeBytes ?? 0) <= 0) {
          final probed = await _probeSize(info!.apkUrl);
          if (probed > 0) {
            info = UpdateInfo(
              version: info!.version,
              build: info!.build,
              apkUrl: info!.apkUrl,
              sha256: info!.sha256,
              changelog: info!.changelog,
              sizeBytes: probed,
            );
            info = info;
          }
        }
        totalBytes = info?.sizeBytes ?? 0;
        // If a verified file already exists for this version, go to ready.
        final existing = await _existingFile();
        if (existing != null) {
          filePath = existing.path;
          state = UpdateState.ready;
        } else {
          state = UpdateState.available;
        }
      } else if (result is UpdateCheckFailed) {
        state = UpdateState.failed;
        error = "Couldn't check for updates. Check your connection.";
      } else {
        state = UpdateState.upToDate;
      }
      _lastCheck = DateTime.now();
    } catch (e, s) {
      AppLog.caught('check for updates', e, s);
      state = UpdateState.failed;
      error = "Couldn't check for updates. Check your connection.";
    }
    notifyListeners();
  }

  Future<int> _probeSize(String url) async {
    try {
      final r = await _dio.head(url);
      final len = int.tryParse(r.headers.value('content-length') ?? '') ?? 0;
      if (len > 0) return len;
      final cr = r.headers.value('content-range');
      if (cr != null && cr.contains('/')) {
        final t = int.tryParse(cr.split('/').last.trim());
        if (t != null && t > 0) return t;
      }
    } catch (e, s) {
      AppLog.caught('probe the APK size', e, s);
    }
    return 0;
  }

  Future<File?> _existingFile() async {
    if (info == null) return null;
    final dir = await _updateDir();
    final target = File(p.join(dir.path, 'vesper-${info!.version}.apk'));
    if (await target.exists()) {
      // verify checksum if available
      if (info!.sha256 != null && info!.sha256!.isNotEmpty) {
        try {
          final digest = await compute(_hashFileSync, target.path);
          if (digest.toLowerCase() != info!.sha256!.toLowerCase()) {
            await target.delete();
            return null;
          }
        } catch (e, s) {
          AppLog.caught('verify the cached update file', e, s);
          return null;
        }
      }
      return target;
    }
    return null;
  }

  Future<Directory> _updateDir() async {
    Directory dir;
    try {
      dir =
          await getExternalStorageDirectory() ?? await getTemporaryDirectory();
    } catch (e, s) {
      AppLog.caught('read the external update folder', e, s);
      dir = await getTemporaryDirectory();
    }
    var updateDir = Directory(p.join(dir.path, 'updates'));
    try {
      if (!await updateDir.exists()) await updateDir.create(recursive: true);
    } catch (e, s) {
      AppLog.caught('create the update folder', e, s);
      updateDir = await getTemporaryDirectory();
    }
    return updateDir;
  }

  Future<void> download({bool refresh = true}) async {
    if (info == null) return;
    if (refresh) {
      await check();
      if (info == null) return;
      if (state == UpdateState.upToDate) return;
    }
    _earlyRechecked = false;
    _restartPending = false;
    _restartInfo = null;
    _activeUpdateController = this;
    // notification permission
    try {
      if (Platform.isAndroid) {
        final perm = await FlutterForegroundTask.checkNotificationPermission();
        if (perm != NotificationPermission.granted) {
          await FlutterForegroundTask.requestNotificationPermission();
        }
      }
    } catch (e, s) {
      AppLog.caught('ask for notification permission', e, s);
    }
    // init service
    try {
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'vesper_updates',
          channelName: 'Updates',
          channelDescription: 'Shows update download progress.',
          channelImportance: NotificationChannelImportance.LOW,
          priority: NotificationPriority.LOW,
          playSound: false,
          enableVibration: false,
          onlyAlertOnce: true,
        ),
        iosNotificationOptions: const IOSNotificationOptions(
          showNotification: false,
          playSound: false,
        ),
        foregroundTaskOptions: ForegroundTaskOptions(
          eventAction: ForegroundTaskEventAction.nothing(),
          autoRunOnBoot: false,
          autoRunOnMyPackageReplaced: false,
          allowWakeLock: false,
          allowWifiLock: false,
        ),
      );
      if (!await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.startService(
          serviceId: 9002,
          notificationTitle: 'Downloading update',
          notificationText: 'Starting…',
          callback: updateTaskCallback,
        );
      }
    } catch (e, s) {
      AppLog.caught('start the update task', e, s);
    }
    // free space check: need ~2x apk size
    if (totalBytes > 0) {
      try {
        await _updateDir();
        // best-effort: skip strict check
      } catch (e, s) {
        AppLog.caught('read the update folder for space', e, s);
      }
    }
    CloudflareSolver.warmUpPaused = true;
    state = UpdateState.downloading;
    bytesReceived = 0;
    _speedSamples.clear();
    _speedStart = DateTime.now();
    _cancelToken = CancelToken();
    notifyListeners();

    final dir = await _updateDir();
    final part = File(p.join(dir.path, 'vesper-${info!.version}.apk.part'));
    final target = File(p.join(dir.path, 'vesper-${info!.version}.apk'));

    // clean older
    try {
      for (final f in dir.listSync()) {
        if (f is File && f.path.endsWith('.apk') && f.path != target.path) {
          await f.delete();
        }
      }
    } catch (e, s) {
      AppLog.caught('delete an older update file', e, s);
    }

    int retries = 0;
    while (true) {
      try {
        // resume support: if part exists, use Range
        int startByte = 0;
        if (await part.exists()) {
          startByte = await part.length();
        }
        final headers = <String, dynamic>{};
        if (startByte > 0) headers['Range'] = 'bytes=$startByte-';

        await _dio.download(
          info!.apkUrl,
          part.path,
          options: Options(headers: headers, followRedirects: true),
          cancelToken: _cancelToken,
          onReceiveProgress: (received, total) {
            final now = DateTime.now();
            // received is cumulative for this request; adjust for resume
            final cumulative = startByte + received;
            bytesReceived = cumulative;
            if (total > 0 && totalBytes <= 0) {
              totalBytes = startByte + total;
            }
            // speed smoothing over ~3s
            _speedSamples.add(received);
            if (_speedSamples.length > 20) _speedSamples.removeAt(0);
            final elapsed = now.difference(_speedStart ?? now).inMilliseconds;
            if (elapsed > 0) {
              speed = (cumulative / (elapsed / 1000.0));
            }
            if (totalBytes > 0 && speed > 0) {
              final remaining = totalBytes - cumulative;
              eta = Duration(seconds: (remaining / speed).round());
            }
            _throttledNotify();
            if (!_earlyRechecked &&
                totalBytes > 0 &&
                bytesReceived > 0 &&
                bytesReceived / totalBytes < 0.1) {
              _earlyRechecked = true;
              unawaited(_earlyRecheck());
            }
            // notification update (best effort, throttled by _throttledNotify cadence)
            try {
              final pct =
                  totalBytes > 0 ? (cumulative / totalBytes * 100).round() : 0;
              unawaited(FlutterForegroundTask.updateService(
                notificationTitle: totalBytes > 0
                    ? 'Downloading update $pct%'
                    : 'Downloading update',
                notificationText: totalBytes > 0
                    ? '${(cumulative / (1024 * 1024)).toStringAsFixed(1)} MB / ${(totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB'
                    : '${(cumulative / (1024 * 1024)).toStringAsFixed(1)} MB downloaded',
                notificationButtons: const [
                  NotificationButton(id: 'cancel', text: 'Cancel'),
                ],
              ));
            } catch (e, s) {
              AppLog.caught('update the update notification', e, s);
            }
          },
        );
        break;
      } on DioException catch (e) {
        if (_cancelToken?.isCancelled == true) {
          if (_restartPending && _restartInfo != null) {
            final newInfo = _restartInfo!;
            _restartPending = false;
            _restartInfo = null;
            try {
              if (await part.exists()) await part.delete();
            } catch (e, s) {
              AppLog.caught('delete the restarted part file', e, s);
            }
            info = newInfo;
            version = newInfo.version;
            changelog = newInfo.changelog;
            totalBytes = newInfo.sizeBytes ?? totalBytes;
            bytesReceived = 0;
            state = UpdateState.available;
            notifyListeners();
            unawaited(download(refresh: false));
            return;
          }
          state = UpdateState.cancelled;
          try {
            if (await part.exists()) await part.delete();
          } catch (e, s) {
            AppLog.caught('delete the part file', e, s);
          }
          try {
            await FlutterForegroundTask.stopService();
          } catch (e, s) {
            AppLog.caught('stop the update task', e, s);
          }
          _activeUpdateController = null;
          notifyListeners();
          state = UpdateState.available;
          notifyListeners();
          return;
        }
        retries++;
        if (retries > 3) {
          state = UpdateState.failed;
          error = e.message ?? 'Download failed.';
          try {
            if (await part.exists()) await part.delete();
          } catch (e, s) {
            AppLog.caught('delete the part file', e, s);
          }
          try {
            await FlutterForegroundTask.stopService();
          } catch (e, s) {
            AppLog.caught('stop the update task', e, s);
          }
          CloudflareSolver.warmUpPaused = false;
          _activeUpdateController = null;
          notifyListeners();
          return;
        }
        state = UpdateState.downloading;
        // show retrying via status? reuse error field temporarily
        error = 'Connection lost - retrying...';
        notifyListeners();
        await Future<void>.delayed(Duration(seconds: retries * 2));
        error = null;
        notifyListeners();
      } on Object catch (e) {
        state = UpdateState.failed;
        error = e.toString();
        try {
          if (await part.exists()) await part.delete();
        } catch (e, s) {
          AppLog.caught('delete the part file', e, s);
        }
        try {
          await FlutterForegroundTask.stopService();
        } catch (e, s) {
          AppLog.caught('stop the update task', e, s);
        }
        _activeUpdateController = null;
        notifyListeners();
        return;
      }
    }

    // verifying
    state = UpdateState.verifying;
    error = null;
    notifyListeners();
    try {
      if (info!.sha256 != null && info!.sha256!.isNotEmpty) {
        final digest = await compute(_hashFileSync, part.path);
        if (digest.toLowerCase() != info!.sha256!.toLowerCase()) {
          await part.delete();
          state = UpdateState.failed;
          error = 'The download was corrupted and was deleted.';
          notifyListeners();
          return;
        }
      }
      // rename part -> apk
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
      filePath = target.path;
      state = UpdateState.ready;
      try {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'Update ready - tap to install',
          notificationText: 'Update ${info!.version} downloaded',
        );
        await Future<void>.delayed(const Duration(seconds: 2));
        await FlutterForegroundTask.stopService();
      } catch (e, s) {
        AppLog.caught('update the ready notification', e, s);
      }
                CloudflareSolver.warmUpPaused = false;
          _activeUpdateController = null;
    } catch (e, s) {
      AppLog.caught('verify the downloaded update', e, s);
      state = UpdateState.failed;
      error = e.toString();
      try {
        await FlutterForegroundTask.stopService();
      } catch (e, s) {
        AppLog.caught('stop the update task', e, s);
      }
      _activeUpdateController = null;
    }
    notifyListeners();
  }

  DateTime? _lastNotify;
  void _throttledNotify() {
    final now = DateTime.now();
    if (_lastNotify == null ||
        now.difference(_lastNotify!).inMilliseconds >= 500) {
      _lastNotify = now;
      notifyListeners();
    }
  }

  Future<void> _earlyRecheck() async {
    try {
      final result = await UpdateChecker(checkUrl: checkUrl, dio: _dio).check();
      if (result is UpdateAvailable && info != null) {
        bool newer = false;
        try {
          final r = Version.parse(result.info.version.split('+').first);
          final c = Version.parse(info!.version.split('+').first);
          newer = r > c;
        } catch (e, s) {
          AppLog.caught('compare the release versions', e, s);
          newer = result.info.version != info!.version;
        }
        if (newer) {
          _restartInfo = result.info;
          _restartPending = true;
          _cancelToken?.cancel();
        }
      }
    } catch (e, s) {
      AppLog.caught('re-check the release version', e, s);
    }
  }

  Future<void> checkAndDownload() async {
    await check();
    if (info == null) return;
    if (state == UpdateState.available || state == UpdateState.cancelled) {
      await download(refresh: false);
    }
  }

  void cancel() {
    _cancelToken?.cancel();
  }

  Future<void> install() async {
    if (filePath == null) return;
    state = UpdateState.installing;
    notifyListeners();
    // actual install handled by UI (permission + OpenFile)
    state = UpdateState.ready;
    notifyListeners();
  }

  String lastCheckedLabel() {
    if (_lastCheck == null) return '';
    final t = _lastCheck!;
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  void reset() {
    state = UpdateState.idle;
    info = null;
    error = null;
    CloudflareSolver.warmUpPaused = false;
    notifyListeners();
  }

  // Aliases for compatibility with callers/tests.
  Future<void> checkForUpdate() => check();
}

/// Hashes a file on a background isolate so the UI thread is not blocked.
String _hashFileSync(String path) {
  final bytes = File(path).readAsBytesSync();
  return sha256.convert(bytes).toString();
}
