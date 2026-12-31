import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/download_service.dart';

void main() {
  test('range downloader resumes from saved bytes', () async {
    final data = List<int>.generate(200000, (i) => i % 256);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requestedRanges = <String>[];
    server.listen((req) {
      final range = req.headers.value('range');
      if (range != null) requestedRanges.add(range);
      int start = 0;
      int end = data.length - 1;
      if (range != null && range.startsWith('bytes=')) {
        final parts = range.substring(6).split('-');
        start = int.tryParse(parts[0]) ?? 0;
        if (parts.length > 1 && parts[1].isNotEmpty) {
          end = int.tryParse(parts[1]) ?? end;
        } else {
          end = data.length - 1;
        }
      }
      if (start >= data.length) {
        req.response.statusCode = 416;
        req.response.headers.set('content-range', 'bytes */${data.length}');
        req.response.close();
        return;
      }
      end = end.clamp(start, data.length - 1);
      req.response.statusCode = range == null ? 200 : 206;
      req.response.headers.set('accept-ranges', 'bytes');
      req.response.headers.set('content-range', 'bytes $start-$end/${data.length}');
      req.response.headers.set('content-type', 'application/octet-stream');
      req.response.add(data.sublist(start, end + 1));
      req.response.close();
    });

    final dir = await Directory.systemTemp.createTemp('vesper_range_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File('${dir.path}/out.bin');
    final url = 'http://127.0.0.1:${server.port}/file.bin';

    // First run: cancel after a short delay so a partial range is left.
    final token1 = CancelToken();
    Future.delayed(const Duration(milliseconds: 5), () => token1.cancel());
    try {
      await downloadFileWithRanges(
        url: url,
        target: target,
        token: token1,
        connections: 2,
      );
    } catch (_) {}

    final requestedBefore = List<String>.from(requestedRanges);
    requestedRanges.clear();

    // Second run: should reuse saved bytes and request a non-zero start.
    await downloadFileWithRanges(
      url: url,
      target: target,
      connections: 2,
    );

    expect(await target.exists(), isTrue);
    expect(await target.length(), data.length);
    expect(
      requestedRanges.any((r) => !r.startsWith('bytes=0-')),
      isTrue,
      reason: 'expected a resumed range, got $requestedRanges (first: $requestedBefore)',
    );
  });
}
