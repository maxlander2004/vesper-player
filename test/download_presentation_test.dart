import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/db/app_database.dart';
import 'package:vesper_player/core/downloads/download_presentation.dart';

DownloadEntry entry({
  String title = 'One Piece - Episode 1090 - The Fight',
  String status = 'running',
  int done = 0,
  int total = 0,
  bool estimate = false,
  int speed = 0,
  String key = 'k',
  String moduleId = 'm',
  String? localPath,
  int minutesAgo = 0,
}) =>
    DownloadEntry(
      key: key,
      moduleId: moduleId,
      title: title,
      url: 'https://cdn.example.com/a.m3u8',
      kind: 'hls',
      quality: '720',
      status: status,
      bytesDone: done,
      bytesTotal: total,
      totalIsEstimate: estimate,
      speedBps: speed,
      localPath: localPath,
      createdAt: DateTime(2026, 12, 6).subtract(Duration(minutes: minutesAgo)),
    );

void main() {
  group('sizeLine', () {
    test('never prints the total, estimate or not', () {
      expect(
        sizeLine(entry(done: 19 * 1024 * 1024, total: 171 * 1024 * 1024, estimate: true)),
        '19.0 MB',
      );
      expect(
        sizeLine(entry(done: 19 * 1024 * 1024, total: 171 * 1024 * 1024)),
        '19.0 MB',
      );
    });

    test('never prints a zero total', () {
      expect(sizeLine(entry(done: 5 * 1024 * 1024, total: 0)), '5.0 MB · size unknown');
      // Nothing to say for an idle row: its label already reads "Starting…".
      expect(sizeLine(entry(done: 0, total: 0)), '');
    });

    test('a finished row shows only its size', () {
      expect(
        sizeLine(entry(status: 'done', done: 171 * 1024 * 1024, total: 171 * 1024 * 1024)),
        '171.0 MB',
      );
    });
  });

  group('splitShowTitle', () {
    test('strips the show name from an episode title', () {
      final split = splitShowTitle('One Piece - Episode 1090 - The Fight');
      expect(split.show, 'One Piece');
      expect(split.label, 'Episode 1090 - The Fight');
    });

    test('leaves a movie title alone', () {
      final split = splitShowTitle('Mission: Impossible - Dead Reckoning');
      expect(split.show, 'Mission: Impossible - Dead Reckoning');
      expect(split.label, 'Mission: Impossible - Dead Reckoning');
    });

    test('recognises SxxExx titles', () {
      final split = splitShowTitle('Severance - S02E03 - Who Is Alive?');
      expect(split.show, 'Severance');
      expect(split.label, 'S02E03 - Who Is Alive?');
    });
  });

  group('groups', () {
    test('groups episodes of one show and keeps movies single', () {
      final groups = groupDownloads([
        entry(key: 'a', title: 'One Piece - Episode 1090 - A', minutesAgo: 30),
        entry(key: 'b', title: 'One Piece - Episode 1091 - B', minutesAgo: 20),
        entry(key: 'c', title: 'Dune', status: 'done', minutesAgo: 10),
      ]);
      expect(groups.length, 2);
      final show = groups.firstWhere((g) => g.show == 'One Piece');
      expect(show.isShow, isTrue);
      expect(show.entries.map((e) => e.key), ['a', 'b']);
      expect(show.subtitle, '2 episodes · 2 downloading');
      expect(groups.firstWhere((g) => g.show == 'Dune').isShow, isFalse);
    });

    test('orders the downloading group first', () {
      final groups = groupDownloads([
        entry(key: 'a', title: 'Dune', status: 'done', minutesAgo: 0),
        entry(key: 'b', title: 'One Piece - Episode 1 - x', minutesAgo: 60),
        entry(key: 'c', title: 'One Piece - Episode 2 - y', minutesAgo: 50),
      ]);
      expect(groups.first.show, 'One Piece');
    });
  });

  group('filters and counts', () {
    final items = [
      entry(key: 'a', status: 'running'),
      entry(key: 'b', status: 'queued'),
      entry(key: 'c', status: 'paused'),
      entry(key: 'd', status: 'done'),
      entry(key: 'e', status: 'failed'),
      entry(key: 'f', status: 'canceled'),
    ];

    test('counts every bucket', () {
      expect(downloadCounts(items), {
        'all': 6,
        'active': 1,
        'waiting': 2,
        'done': 1,
        'failed': 2,
      });
    });

    test('filter keeps only matching rows', () {
      expect(filterDownloads(items, 'active').length, 1);
      expect(filterDownloads(items, 'waiting').length, 2);
      expect(filterDownloads(items, 'done').length, 1);
      expect(filterDownloads(items, 'failed').length, 2);
      expect(filterDownloads(items, 'all').length, 6);
    });
  });

  group('status line', () {
    test('running shows only the bytes reached and the speed', () {
      final line = statusLineFor(
        entry(done: 20 * 1024 * 1024, total: 171 * 1024 * 1024, speed: 1200000),
      );
      expect(line.label, 'Downloading');
      expect(line.segments, ['20.0 MB', '1.1 MB/s']);
      expect(line.full, 'Downloading · 20.0 MB · 1.1 MB/s');
      expect(line.full, isNot(contains('171')));
    });

    test('a queued row shows no planned size', () {
      final line = statusLineFor(
        entry(status: 'queued', total: 171 * 1024 * 1024, estimate: true),
      );
      expect(line.full, 'Queued');
    });

    test('a preparing row says Starting without a size', () {
      expect(statusLineFor(entry(status: 'preparing')).full, 'Starting…');
    });

    test('a retrying row shows the attempt', () {
      final line = statusLineFor(entry(status: 'running')
          .copyWith(error: 'Retrying (2/3)…'));
      expect(line.full, 'Retrying (2/3)…');
    });

    test('paused shows no speed and no eta', () {
      final line = statusLineFor(
        entry(status: 'paused', done: 7 * 1024 * 1024, total: 171 * 1024 * 1024, speed: 0),
      );
      expect(line.full, 'Paused · 7.0 MB');
    });

    test('completed carries size, quality and source', () {
      final line = statusLineFor(entry(status: 'done', done: 171 * 1024 * 1024));
      expect(line.label, '171.0 MB');
      expect(line.segments, contains('720'));
      expect(line.segments, contains('cdn.example.com'));
    });

    test('failed says so and offers retry', () {
      final line = statusLineFor(entry(status: 'failed'));
      expect(line.label, "Couldn't download");
      expect(line.chip, 'Resume');
    });

    test('a failed row carries the reason', () {
      final line = statusLineFor(
        entry(status: 'failed').copyWith(error: 'Blocked (403)'),
      );
      expect(line.label, 'Failed · Blocked (403)');
      expect(line.chip, 'Resume');
    });
  });

  group('usedBytes', () {
    test('counts finished files and bytes written by active rows', () {
      final items = [
        entry(key: 'a', status: 'done', done: 1024 * 1024),
        entry(key: 'b', status: 'running', done: 512 * 1024),
        entry(key: 'c', status: 'paused', done: 256 * 1024),
        entry(key: 'd', status: 'canceled', done: 999),
      ];
      expect(usedBytes(items), (1024 + 512 + 256) * 1024);
    });

    test('prefers real file lengths when given', () {
      final items = [
        entry(key: 'a', status: 'done', done: 1, localPath: '/x/a.mp4'),
      ];
      expect(usedBytes(items, fileLengths: {'/x/a.mp4': 4096}), 4096);
    });
  });
}
