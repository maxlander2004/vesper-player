import 'dart:io';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../format.dart';

/// Top-level task handler required by flutter_foreground_task. It does no work
/// itself; the main isolate drives progress via [FlutterForegroundTask.updateService].
@pragma('vm:entry-point')
void downloadTaskCallback() {
  FlutterForegroundTask.setTaskHandler(_DownloadTaskHandler());
}

class _DownloadTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp) async {}

  @override
  void onReceiveData(Object data) {}

  @override
  void onNotificationButtonPressed(String id) {}

  @override
  void onNotificationPressed() {}

  @override
  void onNotificationDismissed() {}
}

/// Shows and updates a single foreground notification describing the active
/// download queue: current item, byte progress and queue position.
class DownloadNotificationManager {
  DownloadNotificationManager._();
  static final DownloadNotificationManager instance =
      DownloadNotificationManager._();

  bool _initialized = false;
  bool _running = false;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'vesper_downloads',
        channelName: 'Downloads',
        channelDescription: 'Shows download progress for Vesper.',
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
  }

  Future<void> start() async {
    await init();
    if (_running) return;
    if (Platform.isAndroid) {
      final perm = await FlutterForegroundTask.checkNotificationPermission();
      if (perm != NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
    }
    if (await FlutterForegroundTask.isRunningService) {
      _running = true;
      return;
    }
    await FlutterForegroundTask.startService(
      serviceId: 9001,
      notificationTitle: 'Vesper downloads',
      notificationText: 'Starting…',
      callback: downloadTaskCallback,
    );
    _running = true;
  }

  Future<void> update({
    required String title,
    required int doneBytes,
    required int totalBytes,
    required int current,
    required int queued,
  }) async {
    if (!_running) await start();
    final progress = totalBytes > 0
        ? '${formatBytes(doneBytes)} of ${formatBytes(totalBytes)}'
        : (doneBytes > 0
            ? '${formatBytes(doneBytes)} · estimating size…'
            : 'estimating size…');
    final queue = queued > 0 ? ' · $current of $queued' : '';
    try {
      await FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: '$progress$queue',
      );
    } catch (_) {}
  }

  Future<void> stop() async {
    if (!_running) return;
    try {
      await FlutterForegroundTask.stopService();
    } catch (_) {}
    _running = false;
  }
}