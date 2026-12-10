import 'dart:io';

import '../format.dart';

/// Bytes kept free beyond what a download needs, so the device does not fill
/// completely while a file is written.
const int downloadSpaceFloor = 200 * 1024 * 1024;

/// Null when a download of [needed] bytes fits on a volume with [free] bytes
/// free; otherwise the reason to show the user.
///
/// An unknown size or unknown free space never blocks a download: the write
/// itself reports a full disk, and guessing would block valid downloads.
String? spaceShortfall(int? free, int needed) {
  if (free == null || needed <= 0) return null;
  final required = needed + downloadSpaceFloor;
  if (free >= required) return null;
  return 'Not enough free space: ${formatBytes(free)} free, '
      '${formatBytes(required)} needed';
}

/// Free bytes on the volume that holds [path], or null when the device will
/// not tell us. Android ships `df`, so this needs no platform channel and no
/// extra dependency.
Future<int?> freeBytesOn(String path) async {
  final candidates = <List<String>>[
    ['-k', path],
    ['-P', '-k', path],
  ];
  for (final args in candidates) {
    try {
      final result = await Process.run('df', args);
      if (result.exitCode != 0) continue;
      final text = (result.stdout is String) ? result.stdout as String : '';
      final lines = text
          .trim()
          .split('\n')
          .where((l) => l.trim().isNotEmpty)
          .toList();
      if (lines.length < 2) continue;
      final cols = lines.last.trim().split(RegExp(r'\s+'));
      if (cols.length < 4) continue;
      // Filesystem 1K-blocks Used Available Use% Mounted-on
      final availableKb = int.tryParse(cols[3]);
      if (availableKb == null) continue;
      return availableKb * 1024;
    } on Object {
      // Try the next form, then give up quietly: the caller treats an unknown
      // free space as "do not block the download".
    }
  }
  return null;
}
