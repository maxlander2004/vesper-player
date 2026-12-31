import 'package:material_ui/material_ui.dart';
import 'vesper_loading.dart';
import 'package:open_file/open_file.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/app_state.dart';
import '../core/update/update_controller.dart';

class UpdateCheckRow extends StatelessWidget {
  const UpdateCheckRow({
    super.key,
    required this.state,
    required this.update,
    required this.onCheck,
  });

  final AppState state;
  final UpdateController update;
  final VoidCallback onCheck;

  Future<void> _install(BuildContext context) async {
    final c = update;
    final file = c.filePath;
    if (file == null) return;
    final status = await Permission.requestInstallPackages.status;
    if (!status.isGranted) {
      final requested = await Permission.requestInstallPackages.request();
      if (!requested.isGranted) {
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            const SnackBar(
              content: Text('Android needs your permission to install updates from Vesper'),
            ),
          );
        }
        return;
      }
    }
    final result = await OpenFile.open(
      file,
      type: 'application/vnd.android.package-archive',
    );
    if (result.type != ResultType.done && context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Could not open installer: ${result.message}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = update;
    String title;
    Widget? subtitle;
    Widget? trailing;
    Widget? leading;
    double? progress; // null = none, negative = indeterminate
    switch (c.state) {
      case UpdateState.idle:
        title = 'Check for updates';
        subtitle = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('This build: ${state.appVersion}'),
            Text(
              'Last checked: ${c.lastCheckedLabel().isEmpty ? 'never' : c.lastCheckedLabel()}',
            ),
          ],
        );
        trailing = TextButton(onPressed: onCheck, child: const Text('Check'));
        progress = null;
        break;
      case UpdateState.checking:
        title = 'Check for updates';
        subtitle = const Text('Checking…');
        trailing = const SizedBox(
          width: 18,
          height: 18,
          child: const VesperLoading(size: 24),
        );
        progress = null;
        break;
      case UpdateState.upToDate:
        title = "You're on the latest version";
        subtitle = Text('This build: ${state.appVersion}');
        leading = const Icon(Icons.check_circle, color: Colors.green);
        trailing = TextButton(onPressed: onCheck, child: const Text('Check'));
        progress = null;
        break;
      case UpdateState.available:
      case UpdateState.cancelled:
        title = 'Update available - ${c.version ?? ''}';
        final mb = c.totalBytes > 0
            ? '${(c.totalBytes / (1024 * 1024)).toStringAsFixed(0)} MB'
            : '';
        subtitle = Text(mb);
        trailing = FilledButton(
          onPressed: () => c.checkAndDownload(),
          child: const Text('Download'),
        );
        progress = null;
        break;
      case UpdateState.downloading:
        title = 'Downloading update ${c.version ?? ''}';
        final pStr = c.totalBytes > 0
            ? '${(c.bytesReceived / (1024 * 1024)).toStringAsFixed(1)} MB / ${(c.totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB · ${(c.bytesReceived / c.totalBytes * 100).toStringAsFixed(0)}% · ${(c.speed / (1024 * 1024)).toStringAsFixed(1)} MB/s · about ${c.eta?.inSeconds ?? 0} s left'
            : '${(c.bytesReceived / (1024 * 1024)).toStringAsFixed(1)} MB downloaded';
        subtitle = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(pStr),
            if (c.error != null)
              Text(c.error!, style: const TextStyle(color: Colors.orange)),
          ],
        );
        trailing = IconButton(
          tooltip: 'Cancel',
          icon: const Icon(Icons.close),
          onPressed: c.cancel,
        );
        progress = c.totalBytes > 0
            ? (c.bytesReceived / c.totalBytes).clamp(0.0, 1.0)
            : -1;
        break;
      case UpdateState.verifying:
        title = 'Verifying…';
        subtitle = const Text('Verifying…');
        trailing = const SizedBox(
          width: 18,
          height: 18,
          child: const VesperLoading(size: 24),
        );
        progress = -1;
        break;
      case UpdateState.ready:
        title = 'Update ${c.version ?? ''} ready';
        subtitle = c.totalBytes > 0
            ? Text('${(c.totalBytes / (1024 * 1024)).toStringAsFixed(0)} MB')
            : null;
        leading = const Icon(Icons.check_circle, color: Colors.green);
        trailing = FilledButton(
          onPressed: () => _install(context),
          child: const Text('Install'),
        );
        progress = null;
        break;
      case UpdateState.failed:
        title = 'Check for updates';
        subtitle = Text(
          c.error ?? 'Couldn\'t check for updates. Check your connection.',
          style: const TextStyle(color: Colors.red),
        );
        trailing = TextButton(onPressed: onCheck, child: const Text('Retry'));
        progress = null;
        break;
      case UpdateState.installing:
        title = 'Installing update ${c.version ?? ''}';
        subtitle = const Text('Installing…');
        progress = null;
        break;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: leading,
          title: Text(title),
          subtitle: subtitle is Text || subtitle is Column
              ? subtitle
              : (subtitle ?? const SizedBox.shrink()),
          trailing: trailing,
          onTap: (c.state == UpdateState.idle ||
                  c.state == UpdateState.upToDate ||
                  c.state == UpdateState.failed ||
                  c.state == UpdateState.cancelled)
              ? onCheck
              : null,
        ),
        if (progress != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: LinearProgressIndicator(
              value: progress < 0 ? null : progress,
            ),
          ),
        if (c.state == UpdateState.failed && c.error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              c.error!,
              style: const TextStyle(color: Colors.red),
            ),
          ),
      ],
    );
  }
}
