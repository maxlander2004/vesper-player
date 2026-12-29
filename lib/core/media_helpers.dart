/// Small pure helpers shared by the UI, search and downloads.
library;

import 'dart:async';

import 'models.dart';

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

/// Minutes from a payload or duration string. Returns null when unknown.
int? runtimeMinutesFromPayload(Map<String, dynamic>? payload) {
  if (payload == null) return null;
  for (final key in const ['runtime', 'runtimeMinutes', 'duration', 'length']) {
    final raw = payload[key];
    if (raw == null) continue;
    if (raw is num) return raw.round();
    final text = raw.toString().trim().toLowerCase();
    final hm = RegExp(r'(\d+)\s*h\s*(\d+)?').firstMatch(text);
    if (hm != null) {
      final h = int.tryParse(hm.group(1) ?? '') ?? 0;
      final m = int.tryParse(hm.group(2) ?? '0') ?? 0;
      return h * 60 + m;
    }
    final mins = RegExp(r'(\d+)\s*min').firstMatch(text);
    if (mins != null) return int.tryParse(mins.group(1) ?? '');
    final secs = int.tryParse(text);
    if (secs != null && secs > 300) return (secs / 60).round();
  }
  return null;
}

/// Returns [title] with the year appended once. If [title] already ends with
/// "(YYYY)" for [year], it is returned unchanged, so a source title that
/// already carries the year is not doubled.
String titleWithYear(String title, int? year) {
  final trimmed = title.trim();
  if (year == null) return trimmed;
  final suffix = '($year)';
  if (trimmed.endsWith(suffix)) return trimmed;
  if (RegExp(r'\(\d{4}\)$').hasMatch(trimmed) &&
      trimmed.substring(trimmed.length - 5, trimmed.length - 1) == '$year') {
    return trimmed;
  }
  return '$trimmed ($year)';
}

/// Alias kept for callers that prefer a "display" name.
String displayTitleWithYear(String title, int? year) => titleWithYear(title, year);

/// True when [title] already ends with "(YYYY)".
bool titleAlreadyHasYear(String title, int year) {
  return title.trim().endsWith('($year)');
}

/// Minimum bytes below which a download is treated as junk.
bool isJunkDownloadSize(int bytes, {required bool isMovie}) {
  if (bytes <= 0) return false;
  final min = isMovie ? 30 * 1024 * 1024 : 20 * 1024 * 1024;
  return bytes < min;
}

/// True when the matched source title does not match the requested title.
bool downloadTitleMismatch(DownloadMatchInfo info) {
  final detail = _normalizeTitle(info.detailTitle);
  final source = _normalizeTitle(info.sourceTitle);
  if (detail.isEmpty || source.isEmpty) return false;
  if (detail == source) return false;
  if (source.contains(detail) || detail.contains(source)) return false;
  return true;
}

/// Short reason when a download source must be refused, or null when it is
/// acceptable. Covers wrong type (movie for an episode), wrong title and junk
/// size.
String? downloadRefusalReason(
  DownloadMatchInfo info, {
  int? sizeBytes,
  bool? seriesEpisode,
}) {
  final detailType = (info.detailType ?? '').toLowerCase();
  final sourceType = (info.sourceType ?? '').toLowerCase();
  final isSeries = seriesEpisode ??
      (detailType.contains('series') ||
          detailType.contains('tv') ||
          detailType.contains('anime'));
  if (isSeries && sourceType == 'movie') {
    return 'No working download from this source: wrong type (movie for an episode)';
  }
  if (downloadTitleMismatch(info)) {
    return 'No working download from this source: wrong title';
  }
  if (sizeBytes != null && sizeBytes > 0) {
    final isMovie = !isSeries && detailType == 'movie';
    if (isJunkDownloadSize(sizeBytes, isMovie: isMovie)) {
      return 'No working download from this source: file too small';
    }
  }
  return null;
}

/// Alias for [downloadRefusalReason].
String? refuseDownloadSource(
  DownloadMatchInfo info, {
  int? sizeBytes,
  bool? seriesEpisode,
}) =>
    downloadRefusalReason(info, sizeBytes: sizeBytes, seriesEpisode: seriesEpisode);

/// What a source matched before a download starts.
class DownloadMatchInfo {
  const DownloadMatchInfo({
    this.detailTitle,
    this.detailYear,
    this.detailType,
    this.detailRuntimeMinutes,
    this.sourceTitle,
    this.sourceYear,
    this.sourceType,
    this.sourceRuntimeMinutes,
    this.sourceLabel,
  });

  final String? detailTitle;
  final int? detailYear;
  final String? detailType;
  final int? detailRuntimeMinutes;
  final String? sourceTitle;
  final int? sourceYear;
  final String? sourceType;
  final int? sourceRuntimeMinutes;
  final String? sourceLabel;
}

String _normalizeTitle(String? value) =>
    (value ?? '').toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// Short warning when a source looks like a different title or runtime.
String? downloadTitleWarning(DownloadMatchInfo info) {
  final detailTitle = _normalizeTitle(info.detailTitle);
  final sourceTitle = _normalizeTitle(info.sourceTitle);
  final titleMismatch = detailTitle.isNotEmpty &&
      sourceTitle.isNotEmpty &&
      detailTitle != sourceTitle &&
      !sourceTitle.contains(detailTitle) &&
      !detailTitle.contains(sourceTitle);
  final yearMismatch = info.detailYear != null &&
      info.sourceYear != null &&
      (info.detailYear! - info.sourceYear!).abs() > 1;
  final typeMismatch = info.detailType != null &&
      info.sourceType != null &&
      info.detailType!.toLowerCase() != info.sourceType!.toLowerCase();
  final runtimeMismatch = info.detailRuntimeMinutes != null &&
      info.sourceRuntimeMinutes != null &&
      (info.detailRuntimeMinutes! - info.sourceRuntimeMinutes!).abs() > 5;
  final liveActionMismatch = (info.sourceLabel ?? '').toLowerCase().contains('live action') &&
      (info.detailType ?? '').toLowerCase().contains('anime');
  if (!(titleMismatch ||
      yearMismatch ||
      typeMismatch ||
      runtimeMismatch ||
      liveActionMismatch)) {
    return null;
  }
  final type = (info.sourceType ?? 'source').toLowerCase();
  final runtime = info.sourceRuntimeMinutes == null
      ? ''
      : ' ${info.sourceRuntimeMinutes! ~/ 60}h ${info.sourceRuntimeMinutes! % 60}m';
  return 'Source looks like a different title: $type$runtime'.trim();
}

String formatRuntimeMinutes(int? minutes) {
  if (minutes == null || minutes <= 0) return '';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  if (h == 0) return '${m}m';
  if (m == 0) return '${h}h';
  return '${h}h ${m}m';
}

/// Normalises a title for comparison: lower case, punctuation removed.
String normalizeStreamTitle(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// True when the stream's title matches the title the user opened. Case and
/// punctuation are ignored; containment counts as a match so a slightly longer
/// module title does not trip the guard.
bool streamTitlesMatch(
  String openedTitle,
  String streamTitle, {
  int? openedYear,
  int? streamYear,
}) {
  final a = normalizeStreamTitle(openedTitle);
  final b = normalizeStreamTitle(streamTitle);
  if (a.isEmpty || b.isEmpty) return true;
  var ok = a == b || a.contains(b) || b.contains(a);
  if (ok && openedYear != null && streamYear != null) {
    if ((openedYear - streamYear).abs() > 1) ok = false;
  }
  return ok;
}

/// Aliases kept for callers that use a different name.
bool titlesMatch(
  String openedTitle,
  String streamTitle, {
  int? openedYear,
  int? streamYear,
}) =>
    streamTitlesMatch(
      openedTitle,
      streamTitle,
      openedYear: openedYear,
      streamYear: streamYear,
    );

bool titleMatches(
  String openedTitle,
  String streamTitle, {
  int? openedYear,
  int? streamYear,
}) =>
    streamTitlesMatch(
      openedTitle,
      streamTitle,
      openedYear: openedYear,
      streamYear: streamYear,
    );

/// Message shown when a module has no stream for a title/episode.
String noStreamMessage(
  String moduleName,
  String title, {
  int? season,
  int? episode,
}) {
  var text = title.trim();
  if (season != null && season > 0 && episode != null && episode > 0) {
    text += ' S$season' + 'E' + episode.toString().padLeft(2, '0');
  } else if (episode != null && episode > 0) {
    text += ' E${episode.toString().padLeft(2, '0')}';
  }
  return '$moduleName has no stream for $text';
}

/// Message shown when a module returns a different title than the one opened.
String wrongTitleMessage(String moduleName, String returnedTitle) =>
    '$moduleName returned a different title ($returnedTitle)';

/// Formats a movie runtime from a payload as H:MM:SS when possible.
String? movieRuntimeLabel(Map<String, dynamic>? payload) {
  if (payload == null) return null;
  for (final key in const <String>[
    'runtime',
    'duration',
    'length',
    'runTime',
    'runtimeSeconds',
  ]) {
    final raw = payload[key];
    if (raw == null) continue;
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    if (RegExp(r'^\d+:\d{2}(:\d{2})?$').hasMatch(text)) return text;
    final secs = int.tryParse(text);
    if (secs != null && secs > 0) {
      final h = secs ~/ 3600;
      final m = (secs % 3600) ~/ 60;
      final s = secs % 60;
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
  }
  final mins = runtimeMinutesFromPayload(payload);
  if (mins != null && mins > 0) {
    return '${mins ~/ 60}:${(mins % 60).toString().padLeft(2, '0')}:00';
  }
  return null;
}

/// True when a module/addon name or id is known to need an account.
bool isAccountGatedName(String name, {String id = ''}) {
  final haystack = '$name $id'.toLowerCase();
  return haystack.contains('pengu');
}

/// True when a stream source points at a sign-in/account page instead of a
/// playable file.
bool streamSourceNeedsAccount(StreamSource source) {
  final haystack =
      '${source.url} ${source.serverName ?? ''} ${source.label ?? ''} ${source.contentType ?? ''}'
          .toLowerCase();
  return haystack.contains('pengu') ||
      haystack.contains('sign in') ||
      haystack.contains('sign-in') ||
      haystack.contains('login') ||
      haystack.contains('account');
}

/// Short reason used when an account-gated module/addon is refused.
String accountGatedMessage(String moduleName) => '$moduleName needs an account';
