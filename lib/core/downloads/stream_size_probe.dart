import 'package:dio/dio.dart';

import '../models.dart';
import 'stream_size.dart';

class StreamSizeProbe {
  StreamSizeProbe({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;
  final Map<String, int?> _cache = <String, int?>{};

  Future<int?> probe(StreamSource source) async {
    if (_cache.containsKey(source.url)) return _cache[source.url];
    try {
      final response = await _dio.head(
        source.url,
        options: Options(
          headers: source.headers,
          followRedirects: true,
          validateStatus: (status) => status != null && status < 400,
        ),
      );
      final size = parseContentLength(
        response.headers.value('content-length'),
      );
      _cache[source.url] = size;
      return size;
    } catch (_) {
      _cache[source.url] = null;
      return null;
    }
  }

  void clear() => _cache.clear();
}
