/// Small pure helpers shared by the UI, search and downloads.
library;

import 'dart:async';

/// A live channel that shows no picture after this long is treated as dead.
const Duration kLiveStallTimeout = Duration(seconds: 15);

/// Small gate that holds Home and Search until the installed modules and
/// add-ons have loaded from storage. A cold start must never search an empty
/// source list and say "Can't find source".
class SourcesReadyGate {
  bool loaded = false;
  final List<Completer<void>> _waiters = <Completer<void>>[];

  void markLoaded() {
    if (loaded) return;
    loaded = true;
    for (final waiter in _waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiters.clear();
  }

  Future<void> wait() {
    if (loaded) return Future<void>.value();
    final completer = Completer<void>();
    _waiters.add(completer);
    return completer.future;
  }
}

/// The TMDB image base. All posters go through this helper so the app never
/// asks the network for an original-size file on a phone.
const String tmdbImageBase = 'https://image.tmdb.org/t/p/';

/// Returns a small-format URL for a poster/backdrop. TMDB original or large
/// sizes are rewritten to w300; other hosts are left unchanged.
String? displayImageUrl(String? raw, {String size = 'w300'}) {
  final url = raw?.trim() ?? '';
  if (url.isEmpty) return null;
  final uri = Uri.tryParse(url);
  if (uri == null) return url;
  if (uri.host.toLowerCase() != 'image.tmdb.org') return url;
  final segments = uri.pathSegments;
  if (segments.length >= 3 && segments[0] == 't' && segments[1] == 'p') {
    final rest = segments.sublist(3).join('/');
    if (rest.isEmpty) return url;
    return '$tmdbImageBase$size/$rest';
  }
  return url;
}

/// Removes "(YYYY)" and bare years from the text sent to modules, so a query
/// such as "Avatar (2009)" becomes "Avatar". The visible field keeps the text
/// the user typed.
String cleanModuleQuery(String query) {
  var text = query.trim();
  text = text.replaceAll(RegExp(r'\(\s*(19|20)\d{2}\s*\)'), ' ');
  text = text.replaceAll(RegExp(r'\b(19|20)\d{2}\b'), ' ');
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// One short, plain reason for a failed playback attempt. Never a raw HTTP
/// code and never a list of modules.
String shortPlaybackReason(Object? error) {
  final text = (error ?? '').toString().toLowerCase();
  if (text.contains('drm') ||
      text.contains('widevine') ||
      text.contains('encrypted') ||
      text.contains('protected')) {
    return 'video is locked (DRM)';
  }
  if (text.contains('expired') ||
      text.contains('404') ||
      text.contains('410') ||
      text.contains('stale') ||
      text.contains('signed')) {
    return 'link expired';
  }
  if (text.contains('timeout') ||
      text.contains('timed out') ||
      text.contains('did not answer') ||
      text.contains('no answer')) {
    return 'source did not answer';
  }
  if (text.contains('401') ||
      text.contains('403') ||
      text.contains('forbidden') ||
      text.contains('unauthorized') ||
      text.contains('proxy')) {
    return 'source refused the link';
  }
  return 'source did not answer';
}

/// One short, plain reason for a failed download. Raw status codes are never
/// shown; HTTP 200 is a success and is treated as one by the downloader.
String shortDownloadReason(Object? error) {
  final text = (error ?? '').toString().toLowerCase();
  if (text.contains('drm') || text.contains('widevine')) {
    return 'video is locked (DRM)';
  }
  if (text.contains('401') ||
      text.contains('403') ||
      text.contains('forbidden') ||
      text.contains('unauthorized') ||
      text.contains('refused')) {
    return 'source refused the link';
  }
  if (text.contains('404') ||
      text.contains('410') ||
      text.contains('expired') ||
      text.contains('stale')) {
    return 'link expired';
  }
  if (text.contains('timeout') ||
      text.contains('timed out') ||
      text.contains('no answer') ||
      text.contains('stalled')) {
    return 'source did not answer';
  }
  if (text.contains('html page') || text.contains('not media')) {
    return 'source did not return a video';
  }
  if (text.contains('network') || text.contains('connection')) {
    return 'no network connection';
  }
  return 'download failed';
}

/// A proxy link with a keyed/signed query is refused by many hosts with 401,
/// and a broken signed link is dead on arrival. These are skipped when a
/// playable source is picked.
bool isUnplayableLink(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return true;
  final path = uri.path.toLowerCase();
  final host = uri.host.toLowerCase();
  final hasKey = uri.queryParameters.keys.any((k) {
    final key = k.toLowerCase();
    return key == 'key' || key == 'token' || key == 'signature';
  });
  if (hasKey &&
      (path.contains('proxy') ||
          host.contains('proxy') ||
          path.contains('/p/') ||
          path.contains('/api/link'))) {
    return true;
  }
  return false;
}
