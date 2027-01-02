import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/media_helpers.dart';

/// Downloads posters into the app cache folder once and reuses them. The second
/// open then reads from disk instead of the mobile network.
class PosterDiskCache {
  PosterDiskCache._();

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 25),
      responseType: ResponseType.bytes,
    ),
  );
  static final Map<String, Future<File?>> _inflight = <String, Future<File?>>{};
  static final Map<String, File?> _memory = <String, File?>{};

  static Future<File?> get(String rawUrl) {
    final url = displayImageUrl(rawUrl);
    if (url == null) return Future<File?>.value(null);
    if (_memory.containsKey(url)) return Future<File?>.value(_memory[url]);
    return _inflight.putIfAbsent(url, () => _load(url));
  }

  static Future<File?> _load(String url) async {
    try {
      final cacheDir = Directory(
        p.join((await getTemporaryDirectory()).path, 'vesper_posters'),
      );
      if (!await cacheDir.exists()) await cacheDir.create(recursive: true);
      final name = url
          .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
          .replaceAll(RegExp(r'_+'), '_');
      final file = File(p.join(cacheDir.path, name.length > 120 ? name.substring(name.length - 120) : name));
      if (await file.exists()) {
        if (await file.length() > 0) {
          _memory[url] = file;
          return file;
        }
        await file.delete();
      }
      final response = await _dio.get<List<int>>(url);
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) {
        _memory[url] = null;
        return null;
      }
      final temp = File('${file.path}.tmp');
      await temp.writeAsBytes(bytes, flush: false);
      await temp.rename(file.path);
      _memory[url] = file;
      return file;
    } on Object {
      _memory[url] = null;
      return null;
    } finally {
      _inflight.remove(url);
    }
  }
}

/// A poster/backdrop that shows a clean placeholder at once and swaps in the
/// small cached image when it arrives. A missing image never blocks the row.
class CachedPosterImage extends StatefulWidget {
  const CachedPosterImage({
    super.key,
    required this.url,
    this.title = '',
    this.fit = BoxFit.cover,
    this.cacheWidth = 360,
    this.placeholderColor = const Color(0xFF12384A),
  });

  final String? url;
  final String title;
  final BoxFit fit;
  final int? cacheWidth;
  final Color placeholderColor;

  @override
  State<CachedPosterImage> createState() => _CachedPosterImageState();
}

class _CachedPosterImageState extends State<CachedPosterImage> {
  Future<File?>? _future;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(covariant CachedPosterImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _start();
  }

  void _start() {
    final url = displayImageUrl(widget.url);
    _future = url == null ? null : PosterDiskCache.get(url);
  }

  Widget _placeholder() {
    return ColoredBox(
      color: widget.placeholderColor,
      child: widget.title.trim().isEmpty
          ? const SizedBox.expand()
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Text(
                  widget.title,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: Colors.white38),
                ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final future = _future;
    if (future == null) return _placeholder();
    return FutureBuilder<File?>(
      future: future,
      builder: (context, snap) {
        final file = snap.data;
        if (file == null) return _placeholder();
        return Image.file(
          file,
          fit: widget.fit,
          cacheWidth: widget.cacheWidth,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _placeholder(),
        );
      },
    );
  }
}
