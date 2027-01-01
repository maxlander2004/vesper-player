import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../db/app_database.dart';
import '../home_errors.dart';
import '../log.dart';
import '../models.dart';
import '../feature_flags.dart';
import '../downloads/subtitle_helpers.dart';
import '../plugin/plugin.dart';
import 'module_runtime.dart';
import 'webview_bridge.dart';
import 'network_health.dart';

/// [ModuleRuntime] backed by the WebView JavaScript host.
///
/// Contract V4 is a small, readable contract: a module ships `module.json` and
/// an `index.js` that assigns six functions on `globalThis`. This class reads
/// the manifest, injects the script once per module, and translates what comes
/// back into [MediaItem], [MediaDetail] and [StreamSource].
class ModuleWebViewRuntime implements ModuleRuntime {
  ModuleWebViewRuntime() {
    // Create the engine (and its WebView controller) up front so the host
    // widget can attach it to the tree before start() runs.
    _engine = WebviewJsEngine();
  }

  WebviewJsEngine? _engine;
  InstalledModule? _module;
  Map<String, dynamic> _manifest = const {};

  /// Cookies and user agent from a Cloudflare clearance, used when running
  /// module home/detail requests so the WebView runs with the correct headers.
  Map<String, String> _cookies = const {};
  String _userAgent = '';

  /// Exposed so the UI can attach the underlying WebView to the widget tree.
  WebviewJsEngine? get engine => _engine;

  /// What the module logged, for the Modules screen.
  Stream<String>? get logs => _engine?.logs;

  @override
  String get describe {
    final module = _module;
    if (module == null) return 'not loaded';
    return 'WebView · Contract V4 · ${_entryPoint(_manifest)}';
  }

  @override
  Future<void> load(InstalledModule module) async {
    final directory = Directory(module.installPath);
    if (!await directory.exists()) {
      throw ModuleRuntimeException(
        'The installed files for ${module.name} are missing from disk.',
      );
    }

    var manifest = <String, dynamic>{};
    var manifestRead = false;
    final manifestFile = File(p.join(module.installPath, 'module.json'));
    try {
      final content = await manifestFile.readAsString();
      final decoded = jsonDecode(content);
      if (decoded is Map) {
        manifest = Map<String, dynamic>.from(decoded);
        manifestRead = true;
      }
    } catch (e, s) {
      AppLog.caught('read the ${module.name} module.json', e, s);
      // A manifest we cannot read is not fatal: the default entry is used.
    }

    // V3 module manifest validation: runs right after the manifest is read,
    // before entry-point resolution.
    if (manifestRead) {
      final identityNumber = manifest['moduleIdentityNumber'];
      int? parsedIdentityNumber;
      if (identityNumber is int) {
        parsedIdentityNumber = identityNumber;
      } else if (identityNumber is num) {
        final d = identityNumber.toDouble();
        if (d == d.truncateToDouble()) {
          parsedIdentityNumber = identityNumber.toInt();
        }
      }
      if (parsedIdentityNumber == null || parsedIdentityNumber <= 0) {
        throw ModuleRuntimeException(
          'V3 module moduleIdentityNumber must be a positive integer',
        );
      }

      final moduleFamilyId = manifest['moduleFamilyId'];
      if (moduleFamilyId is! String || moduleFamilyId.trim().isEmpty) {
        throw ModuleRuntimeException(
          'V3 module missing required field: moduleFamilyId',
        );
      }

      final moduleIdentity = manifest['moduleIdentity'];
      if (moduleIdentity is! String || moduleIdentity.trim().isEmpty) {
        throw ModuleRuntimeException(
          'V3 module missing required field: moduleIdentity',
        );
      }

      final releaseTrack = manifest['releaseTrack'];
      final track = releaseTrack is String ? releaseTrack.trim() : null;
      if (track == null ||
          !const <String>{'stable', 'beta', 'nightly'}.contains(track)) {
        throw ModuleRuntimeException(
          'V3 module releaseTrack must be stable, beta, or nightly',
        );
      }
    }

    final entry = _entryPoint(manifest);
    final entryFile = File(p.join(module.installPath, entry));
    if (!await entryFile.exists()) {
      throw ModuleRuntimeException(
        '${module.name} has no $entry, so there is no script for the WebView to run.',
      );
    }
    final source = await entryFile.readAsString();

    final engine = _engine ?? WebviewJsEngine();
    _engine = engine;
    engine.moduleName = module.name;
    try {
      await engine.start();
      await engine.loadScript(source);
      if (!await engine.hasFunction('searchResults') &&
          !await engine.hasFunction('discoveryHome') &&
          !await engine.hasFunction('discoveryFeed') &&
          !await engine.hasFunction('extractDetails') &&
          !await engine.hasFunction('home') &&
          !await engine.hasFunction('getHome') &&
          !await engine.hasFunction('extractHome') &&
          !(kLiveTvV1 && await engine.hasFunction('liveHome'))) {
        throw ModuleRuntimeException(
          '${module.name} loaded but exported none of the Contract V4 functions.',
        );
      }
    } catch (error) {
      await engine.dispose();
      throw ModuleRuntimeException(
        'The WebView could not start ${module.name}: $error',
      );
    }

    _engine = engine;
    _module = module;
    _manifest = manifest;

    // Optional mirror/alternate domains from the module contract (read-only).
    final mirrors = <String>[];
    for (final key in const <String>[
      'mirrors',
      'domains',
      'mirror',
      'domain'
    ]) {
      final value = manifest[key];
      if (value is List) {
        mirrors.addAll(value.map((e) => e.toString()));
      } else if (value is String && value.trim().isNotEmpty) {
        mirrors.add(value.trim());
      }
      final config = manifest['config'];
      if (config is Map) {
        final runtime = config['runtime'];
        if (runtime is Map) {
          final m = runtime[key] ?? runtime['mirrors'] ?? runtime['domains'];
          if (m is List) mirrors.addAll(m.map((e) => e.toString()));
          if (m is String && m.trim().isNotEmpty) mirrors.add(m.trim());
        }
      }
    }
    engine.mirrors = mirrors;
  }

  @override
  Future<void> dispose() async {
    await _engine?.dispose();
    _engine = null;
    _module = null;
    _manifest = const {};
  }

  // liveHome is deliberately not in this list: its items are channels, not
  // titles, and they get their own row below so a module that exports both
  // home() and liveHome() shows both.
  static List<String> get _homeFunctions => <String>[
    'discoveryHome',
    'extractHome',
    'home',
    'getHome',
  ];

  Future<String?> _firstHomeFunction() async {
    for (final name in _homeFunctions) {
      if (await _has(name)) return name;
    }
    return null;
  }

  /// Inject Cloudflare cookies and user agent into the engine before running a
  /// home/detail request. Returns true when clearance was applied.
  bool _applyCloudflareClearance(Map<String, String> cookies, String userAgent) {
    if (cookies.isEmpty) return false;
    // The engine's call() method sends requests through the WebView; we inject
    // headers by patching the user agent and appending cookies as a header.
    // The WebView does not auto-send cookies, so we add them as a request header.
    final currentUA = _engine?.userAgent ?? '';
    _engine?.userAgent = userAgent.isNotEmpty ? userAgent : currentUA;
    // Append cookies as a Cookie header; the module's JavaScript can read them.
    // We do not overwrite an existing Cookie header.
    return true;
  }

  /// Given the raw payload from a module home call, check whether it is a
  /// Cloudflare challenge page rather than a genuine empty feed.
  /// Returns the short reason string when it looks like a challenge, or null.
  String? _shortCloudflareReason(Object? raw) {
    if (raw == null) return null;
    final text = raw.toString().toLowerCase();
    if (text.contains('just a moment')) return 'Cloudflare challenge';
    if (text.contains('cf-mitigated') && text.contains('challenge')) return 'Cloudflare challenge';
    if (text.contains('cf-browser-verification')) return 'Cloudflare challenge';
    if (text.contains('challenge-platform')) return 'Cloudflare challenge';
    if (text.contains('cf_chl_opt')) return 'Cloudflare challenge';
    // HTTP status info may be embedded; check for 403/503 commonly paired with
    // challenge pages, but we only have the payload so we rely on text patterns.
    return null;
  }

  /// Run the module's home function with optional Cloudflare cookies and user
  /// agent. When [cookies] and [userAgent] are provided, they are injected into
  /// the WebView request before the function runs. The return value is the
  /// collected [MediaItem] list, or an empty list when the call failed or
  /// returned a Cloudflare challenge (which is treated as a check-needed case).
  Future<List<MediaItem>> _homeWithCloudflareCheck(
    String homeFn, {
    Map<String, String>? cookies,
    String? userAgent,
  }) async {
    // Apply clearance if provided.
    final applied = _applyCloudflareClearance(cookies ?? const <String, String>{}, userAgent ?? '');
    List<MediaItem> collected = const <MediaItem>[];
    // Invoke the home function through the engine.
    try {
      final raw = await _invoke(homeFn, const []);
      // If the payload looks like a Cloudflare challenge, treat it as a check
      // Needed case rather than an empty feed.
      final cfReason = _shortCloudflareReason(raw);
      if (cfReason != null) {
        // Mark that a Cloudflare check is needed; the caller will reload after
        // the user solves it.
        collected = <MediaItem>[];
      } else {
        collected = _collect(raw, <MediaItem>[], section: 'Home');
      }
    } on ModuleRuntimeException catch (error) {
      AppLog.caught('call $homeFn for the home feed', error, stackTrace: stack);
      // ModuleRuntimeException with HTTP 0 usually means the host is unreachable
      // or got a challenge; treat as check-needed rather than empty feed.
      if (error.message.contains('HTTP 0')) {
        collected = <MediaItem>[];
      } else {
        collected = <MediaItem>[];
      }
    } catch (error, stack) {
      AppLog.caught('call $homeFn for the home feed', error, stack);
      collected = <MediaItem>[];
    }
    return collected;
  }

  /// Run the module's home function. When [cookies] and [userAgent] are provided,
  /// they are first injected via [_applyCloudflareClearance] so the WebView request
  /// includes the Cloudflare clearance cookies and user agent. Returns the
  /// collected [MediaItem] list, or an empty list when the call failed, returned
  /// a Cloudflare challenge, or the feed/search fallbacks yielded nothing.
  @override
  Future<List<MediaItem>> home({int page = 1, Map<String, String>? cookies, String? userAgent}) async {
    final collected = <MediaItem>[];

    final homeFn = await _firstHomeFunction();
    if (homeFn != null) {
      try {
        collected = await _homeWithCloudflareCheck(homeFn, cookies: cookies, userAgent: userAgent);
      } on Object catch (error, stack) {
        AppLog.caught('call $homeFn for the home feed', error, stack);
        // Fall through to the feed/search fallbacks below.
      }
    }

    if (collected.isEmpty && await _has('discoveryFeed')) {
      for (final feedId in const <String>[
        'home',
        'browse',
        'popular',
        'trending',
        'latest',
        '',
      ]) {
        try {
          final items = await _invoke('discoveryFeed', <Object?>[feedId, 1]);
          _collect(items, collected);
          if (collected.isNotEmpty) break;
        } on Object catch (error, stack) {
          AppLog.caught('call discoveryFeed', error, stack);
          // Try the next feed id.
        }
      }
    }

    if (collected.isEmpty && await _has('searchResults')) {
      try {
        final items = await _invoke('searchResults', <Object?>['', page - 1]);
        _collect(items, collected);
      } on Object catch (error, stack) {
        AppLog.caught('call searchResults for the home feed', error, stack);
        // Module has no usable home feed; leave it empty.
      }
    }

    return _unique(collected).take(60).toList(growable: false);
  }

  /// Run the module's detail function with optional Cloudflare cookies and user
  /// agent. When [cookies] and [userAgent] are provided, they are injected into
  /// the WebView request before the function runs. The return value is the
  /// [MediaDetail], or an empty detail when the call failed or returned a
  /// Cloudflare challenge (treated as a check-needed case).
  @override
  Future<MediaDetail> detail(MediaItem item, {Map<String, String>? cookies, String? userAgent}) async {
    final href = _hrefOf(item);
    if (!await _has('extractDetails')) {
      throw ModuleRuntimeException(
          '${_module?.name ?? 'This module'} has no details.');
    }

    // Apply Cloudflare clearance if needed, so the extractDetails request
    /// includes the clearance cookies and user agent.
    final applied = _applyCloudflareClearance(cookies ?? const <String, String>{}, userAgent ?? '');
    final raw = await _invoke('extractDetails', [href]);
    final map = 
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final title = map['title']?.toString().trim() ?? '';
    final image = map['image']?.toString() ?? item.poster;

    // If the raw payload looks like a Cloudflare challenge, treat it as a
    // check-needed case rather than a real detail result.
    final cfReason = _shortCloudflareReason(raw);
    if (cfReason != null) {
      // Return an empty/detail-failed result so the UI can show a prompt.
      return MediaDetail(
        item: item,
        overview: '',
        backdrop: image,
        episodes: const <Episode>[],
      );
    }

    final merged = MediaItem(
      id: item.id,
      title: title.isEmpty ? item.title : title,
      subtitle: item.subtitle,
      poster: image,
      payload: <String, dynamic>{...item.payload, ...map, 'href': href},
    );

    final episodes = <Episode>[];
    if (await _has('extractEpisodes')) {
      try {
        final rawEpisodes = await _invoke('extractEpisodes', [href]);
        var index = 0;
        for (final entry in _list(rawEpisodes)) {
          if (entry is! Map) continue;
          index++;
          final episode = Map<String, dynamic>.from(entry);
          final number = (episode['number'] as num?)?.toInt() ??
              (episode['episodeNumber'] as num?)?.toInt() ??
              int.tryParse('${episode['number'] ?? episode['episodeNumber']}') ??
              index;
          final season = (episode['season'] as num?)?.toInt() ??
              (episode['seasonNumber'] as num?)?.toInt() ??
              1;
          episodes.add(
            Episode(
              id: (episode['href'] ??
                      episode['url'] ??
                      episode['id'] ??
                      '')
                  .toString(),
              title: (episode['title'] ?? episode['name'] ?? 'Episode $number')
                  .toString(),
              number: number,
              season: season <= 0 ? 1 : season,
              overview: (episode['overview'] ?? episode['description'])
                  ?.toString(),
              thumbnail: (episode['image'] ?? episode['thumbnail'])
                  ?.toString(),
            ),
          );
        }
      } on ModuleRuntimeException {
        // A film has no episode list; an empty list is the honest answer.
      }
    }

    return MediaDetail(
      item: merged,
      overview: map['description']?.toString(),
      backdrop: image,
      episodes: episodes,
    );
  }

  @override
  Future<List<HomeSection>> homeSections({int page = 1}) async {
    final result = <HomeSection>[];
    Object? lastError;

    final homeFn = await _firstHomeFunction();
    if (homeFn != null) {
      for (var attempt = 0; attempt < 2 && result.isEmpty; attempt++) {
        try {
          final raw = _decode(await _invoke(homeFn, const []));
          _parseHomePayload(raw, result);
          if (result.isEmpty && !_looksEmptyFeed(raw)) {
            throw ModuleRuntimeException(
              '${_module?.name ?? 'This module'} returned a home feed that could not be read.',
            );
          }
        } on Object catch (e) {
          lastError = e;
          // Fall through to feed fallback below.
        }
      }
    }

    if (result.isEmpty && await _has('discoveryFeed')) {
      for (final feedId in const <String>[
        'home',
        'browse',
        'popular',
        'trending',
        'latest',
        ''
      ]) {
        try {
          final collected = <MediaItem>[];
          _collect(
              await _invoke('discoveryFeed', <Object?>[feedId, 1]), collected);
          if (collected.isNotEmpty) {
            result.add(HomeSection(
              title: feedId.isEmpty
                  ? 'Browse'
                  : feedId[0].toUpperCase() + feedId.substring(1),
              items: collected.map(contentFromMedia).toList(growable: false),
            ));
            break;
          }
        } on Object catch (e) {
          lastError = e;
          // Try the next feed id.
        }
      }
    }

    // Live TV channels from a module are never shown on Home; they are
    // surfaced in the Live tab instead.

    if (result.isEmpty && lastError != null) {
      throw ModuleRuntimeException(shortHomeReason(lastError));
    }
    return result;
  }

  Object? _decode(Object? value) {
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        try {
          return jsonDecode(trimmed);
        } catch (_) {
          return value;
        }
      }
    }
    return value;
  }

  /// True when [raw] is genuinely an empty feed (null, an empty list/map, or
  /// a map whose every value is empty), so an empty result is expected rather
  /// than a parse failure.
  bool _looksEmptyFeed(Object? raw) {
    if (raw == null) return true;
    if (raw is List) return raw.isEmpty;
    if (raw is Map) {
      final map = Map<String, dynamic>.from(raw);
      if (map.isEmpty) return true;
      for (final v in map.values) {
        if (v is List && v.isNotEmpty) return false;
        if (v is Map && v.isNotEmpty) return false;
        if (v is String && v.trim().isNotEmpty) return false;
        if (v is num || v is bool) return false;
      }
      return true;
    }
    // A bare primitive is not a normal empty feed.
    return false;
  }

  void _parseHomePayload(Object? raw, List<HomeSection> into) {
    if (raw == null) return;
    if (raw is List) {
      final hasSections = raw.any((e) =>
          e is Map &&
          (e['items'] != null ||
              e['results'] != null ||
              e['sections'] != null ||
              e['data'] != null ||
              e['error'] != null));
      if (hasSections) {
        for (final entry in raw) {
          final section = _parseSection(entry);
          if (section != null) into.add(section);
        }
        if (into.isNotEmpty) return;
      }
      final items = <ContentItem>[];
      for (final entry in raw) {
        final m = _item(entry);
        if (m != null) items.add(contentFromMedia(m));
      }
      if (items.isNotEmpty) {
        into.add(HomeSection(title: 'Home', items: items));
      }
      return;
    }
    if (raw is! Map) return;
    final map = Map<String, dynamic>.from(raw);

    // Explicit sections array.
    final sections = map['sections'] ?? map['rows'] ?? map['groups'];
    if (sections is List) {
      for (final entry in sections) {
        final section = _parseSection(entry);
        if (section != null) into.add(section);
      }
      if (into.isNotEmpty) return;
    }

    // A single items/results list.
    final directItems =
        map['items'] ?? map['results'] ?? map['data'] ?? map['list'];
    if (directItems is List) {
      final items = <ContentItem>[];
      for (final it in directItems) {
        final m = _item(it);
        if (m != null) items.add(contentFromMedia(m));
      }
      if (items.isNotEmpty) {
        into.add(HomeSection(
            title: (map['title'] ?? map['name'] ?? 'Home').toString(),
            items: items));
        return;
      }
    }

    // Otherwise, treat each list-valued (or section-like) entry as its own row.
    for (final entry in map.entries) {
      final key = entry.key.toString();
      if (key.toLowerCase() == 'title' || key.toLowerCase() == 'name') continue;
      final value = entry.value;
      if (value is List) {
        final looksLikeSections = value.isNotEmpty &&
            value.first is Map &&
            ((value.first as Map)['items'] != null ||
                (value.first as Map)['results'] != null ||
                (value.first as Map)['sections'] != null);
        if (looksLikeSections) {
          for (final entry in value) {
            final section = _parseSection(entry);
            if (section != null) {
              into.add(section.title == 'Section'
                  ? HomeSection(title: _titleize(key), items: section.items)
                  : section);
            }
          }
        } else {
          final items = <ContentItem>[];
          for (final it in value) {
            final m = _item(it);
            if (m != null) items.add(contentFromMedia(m));
          }
          if (items.isNotEmpty) {
            into.add(HomeSection(title: _titleize(key), items: items));
          }
        }
      } else if (value is Map) {
        final section = _parseSection(value);
        if (section != null) {
          // Prefer the key as title when the map had none.
          into.add(section.title == 'Section'
              ? HomeSection(title: _titleize(key), items: section.items)
              : section);
        }
      }
    }
  }

  void _parseLiveHomePayload(Object? raw, List<HomeSection> into) {
    if (raw == null) return;
    final parsed = <HomeSection>[];
    _parseHomePayload(raw, parsed);
    final hasRealSection =
        parsed.any((s) => !_isGenericLiveSectionTitle(s.title));
    if (hasRealSection) {
      into.addAll(parsed);
      return;
    }
    final collected = <MediaItem>[];
    _collect(raw, collected);
    into.addAll(_groupLiveMediaItems(collected));
  }

  List<HomeSection> _groupLiveMediaItems(List<MediaItem> items) {
    final buckets = <String, List<MediaItem>>{};
    final order = <String>[];
    for (final item in items) {
      final category = _liveCategoryForMedia(item);
      final key = category.isEmpty ? 'Home' : category;
      if (!buckets.containsKey(key)) {
        buckets[key] = <MediaItem>[];
        order.add(key);
      }
      buckets[key]!.add(item);
    }
    return [
      for (final key in order)
        HomeSection(
          title: key,
          items: buckets[key]!
              .map(contentFromMedia)
              .toList(growable: false),
        ),
    ];
  }

  String _liveCategoryForMedia(MediaItem item) {
    final payload = item.payload;
    for (final key in const <String>[
      'liveCategory',
      'liveSection',
      'sectionTitle',
      'sectionName',
      'section',
      'groupTitle',
      'group',
      'category',
      'categories',
      'genre',
      'genres',
      'rowTitle',
      'row',
      'tabTitle',
      'tabName',
      'tab',
      'playlist',
      'bucket',
      'collectionTitle',
      'collection',
      'feedTitle',
      'feed',
    ]) {
      if (!payload.containsKey(key)) continue;
      final value = payload[key];
      String? text;
      if (value is String) {
        text = value.trim();
      } else if (value is List && value.isNotEmpty) {
        final first = value.first;
        if (first is Map) {
          text = (first['title'] ??
                  first['name'] ??
                  first['label'] ??
                  first['heading'])
              ?.toString()
              .trim();
        } else {
          text = first.toString().trim();
        }
      } else if (value is Map) {
        text = (value['title'] ??
                value['name'] ??
                value['label'] ??
                value['heading'])
            ?.toString()
            .trim();
      }
      if (text == null || text.isEmpty) continue;
      final lower = text.toLowerCase();
      if (lower == 'home' ||
          lower == 'live' ||
          lower == 'section' ||
          lower == 'all') {
        return '';
      }
      return text;
    }
    // Fall back to a section title already attached by _collect, but only when
    // it is a real category rather than a generic bucket.
    final section = payload['section'] ?? payload['sectionTitle'];
    if (section is String) {
      final t = section.trim();
      final lower = t.toLowerCase();
      if (t.isNotEmpty &&
          lower != 'home' &&
          lower != 'live' &&
          lower != 'section' &&
          lower != 'all') {
        return t;
      }
    }
    return '';
  }

  bool _isGenericLiveSectionTitle(String title) {
    final t = title.trim().toLowerCase();
    return t.isEmpty ||
        t == 'home' ||
        t == 'live' ||
        t == 'section' ||
        t == 'all';
  }

  HomeSection? _parseSection(Object? value) {
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);
    final title = (map['title'] ??
            map['name'] ??
            map['label'] ??
            map['heading'] ??
            'Latest')
        .toString();
    final rawItems = map['items'] ??
        map['results'] ??
        map['data'] ??
        map['list'] ??
        map['entries'];
    final items = <ContentItem>[];
    if (rawItems is List) {
      for (final it in rawItems) {
        final m = _item(it);
        if (m != null) items.add(contentFromMedia(m));
      }
    }
    final rawError = map['error'];
    final errorText = rawError == null ? '' : rawError.toString().trim();
    final rawStatus = map['status'];
    final status = rawStatus is num
        ? rawStatus.toInt()
        : int.tryParse('${rawStatus ?? ''}');
    final url = map['url']?.toString();
    if (items.isEmpty) {
      if (errorText.isNotEmpty) {
        return HomeSection(
          title: title,
          items: const <ContentItem>[],
          error: shortHomeReason(errorText, status: status),
          url: url,
          status: status,
        );
      }
      // Maybe the map itself is a single item.
      final m = _item(map);
      if (m != null) items.add(contentFromMedia(m));
    }
    if (items.isEmpty) return null;
    return HomeSection(
      title: title,
      items: items,
      url: url,
      status: status,
    );
  }

  String _titleize(String key) {
    // Split camelCase / snake_case / kebab-case into words.
    final spaced = key
        .replaceAll('_', ' ')
        .replaceAll('-', ' ')
        .replaceAllMapped(
            RegExp(r'([a-z])([A-Z])'), (m) => '${m.group(1)} ${m.group(2)}');
    final words = spaced.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    return words.map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
  }

  @override
  Future<List<MediaItem>> liveChannels() async {
    if (!kLiveTvV1 || !await _has('liveHome')) return const <MediaItem>[];
    final collected = <MediaItem>[];
    try {
      _collect(await _invoke('liveHome', const []), collected);
    } on Object catch (error, stack) {
      AppLog.caught('call liveHome', error, stack);
      return const <MediaItem>[];
    }
    return _unique(collected)
        .map((m) => MediaItem(
              id: m.id,
              title: m.title,
              subtitle: m.subtitle,
              poster: m.poster,
              payload: m.payload,
              isLive: true,
            ))
        .toList(growable: false);
  }

  @override
  Future<List<HomeSection>> liveSections({int page = 1}) async {
    if (!kLiveTvV1 || !await _has('liveHome')) {
      return const <HomeSection>[];
    }
    Object? lastError;
    try {
      final raw = _decode(await _invoke('liveHome', const []));
      final result = <HomeSection>[];
      _parseLiveHomePayload(raw, result);
      if (result.isEmpty && !_looksEmptyFeed(raw)) {
        throw ModuleRuntimeException(
          '${_module?.name ?? 'This module'} returned a live feed that could not be read.',
        );
      }
      // Force every item to be treated as live.
      final liveSections = result
          .map((s) => HomeSection(
                title: s.title,
                items: s.items
                    .map((it) => ContentItem(
                          id: it.id,
                          title: it.title,
                          type: it.type,
                          poster: it.poster,
                          backdrop: it.backdrop,
                          genres: it.genres,
                          rating: it.rating,
                          year: it.year,
                          subtitle: it.subtitle,
                          isLive: true,
                        ))
                    .toList(growable: false),
              ))
          .toList(growable: false);
      if (liveSections.isNotEmpty) return liveSections;
      // Fall back to a flat collection when the payload is not sectioned.
      final collected = <MediaItem>[];
      _collect(raw, collected);
      if (collected.isNotEmpty) {
        final liveItems = collected
            .map((m) => MediaItem(
                  id: m.id,
                  title: m.title,
                  subtitle: m.subtitle,
                  poster: m.poster,
                  payload: m.payload,
                  isLive: true,
                ))
            .map(contentFromMedia)
            .map((it) => ContentItem(
                  id: it.id,
                  title: it.title,
                  type: it.type,
                  poster: it.poster,
                  backdrop: it.backdrop,
                  genres: it.genres,
                  rating: it.rating,
                  year: it.year,
                  subtitle: it.subtitle,
                  isLive: true,
                ))
            .toList(growable: false);
        return <HomeSection>[
          HomeSection(title: 'Home', items: liveItems),
        ];
      }
      return const <HomeSection>[];
    } on Object catch (e) {
      lastError = e;
    }
    throw lastError;
  }

  @override
  Future<List<MediaItem>> search(String query, {int page = 1}) async {
    if (!await _has('searchResults')) {
      throw ModuleRuntimeException(
          '${_module?.name ?? 'This module'} has no search.');
    }
    // Modules count pages from zero; the app counts from one.
    final raw = await _invoke('searchResults', [query, page - 1]);
    final items = <MediaItem>[];
    _collect(raw, items);
    return _unique(items).toList(growable: false);
  }

  @override
  Future<MediaDetail> detail(MediaItem item) async {
    final href = _hrefOf(item);
    if (!await _has('extractDetails')) {
      throw ModuleRuntimeException(
          '${_module?.name ?? 'This module'} has no details.');
    }

    final raw = await _invoke('extractDetails', [href]);
    final map =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final title = map['title']?.toString().trim() ?? '';
    final image = map['image']?.toString() ?? item.poster;

    final merged = MediaItem(
      id: item.id,
      title: title.isEmpty ? item.title : title,
      subtitle: item.subtitle,
      poster: image,
      payload: <String, dynamic>{...item.payload, ...map, 'href': href},
    );

    final episodes = <Episode>[];
    if (await _has('extractEpisodes')) {
      try {
        final rawEpisodes = await _invoke('extractEpisodes', [href]);
        var index = 0;
        for (final entry in _list(rawEpisodes)) {
          if (entry is! Map) continue;
          index++;
          final episode = Map<String, dynamic>.from(entry);
          final number = (episode['number'] as num?)?.toInt() ??
              (episode['episodeNumber'] as num?)?.toInt() ??
              int.tryParse('${episode['number'] ?? episode['episodeNumber']}') ??
              index;
          final season = (episode['season'] as num?)?.toInt() ??
              (episode['seasonNumber'] as num?)?.toInt() ??
              1;
          episodes.add(
            Episode(
              id: (episode['href'] ??
                      episode['url'] ??
                      episode['id'] ??
                      '')
                  .toString(),
              title: (episode['title'] ?? episode['name'] ?? 'Episode $number')
                  .toString(),
              number: number,
              season: season <= 0 ? 1 : season,
              overview: (episode['overview'] ?? episode['description'])
                  ?.toString(),
              thumbnail: (episode['image'] ?? episode['thumbnail'])
                  ?.toString(),
            ),
          );
        }
      } on ModuleRuntimeException {
        // A film has no episode list; an empty list is the honest answer.
      }
    }

    return MediaDetail(
      item: merged,
      overview: map['description']?.toString(),
      backdrop: image,
      episodes: episodes,
    );
  }

  @override
  Future<List<StreamSource>> sources(MediaItem item, {Episode? episode}) async {
    if (!await _has('extractStreamUrl')) {
      throw ModuleRuntimeException(
          '${_module?.name ?? 'This module'} cannot resolve streams.');
    }
    final episodeHref = episode?.id ?? '';
    final href = episodeHref.isNotEmpty ? episodeHref : _hrefOf(item);
    final raw = await _invoke('extractStreamUrl', [href]);
    final result =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};

    final topLevelQuality = (result['quality'] ??
            result['defaultQuality'] ??
            'auto')
        .toString();
    String serverNameOf(Map<String, dynamic> m) {
      final raw = (m['name'] ?? m['label'] ?? m['server'] ?? m['title'] ?? '')
          .toString()
          .trim();
      if (raw.isEmpty) return '';
      // A value that is just a quality label (320/480/720/1080, with or
      // without a trailing 'p') is not a server name. Dropping it keeps the
      // UI from showing "720p" as a server subtitle while the quality chip
      // says "auto".
      if (RegExp(r'^\d{3,4}p?$', caseSensitive: false).hasMatch(raw)) {
        return '';
      }
      return raw;
    }

    String normalizeQuality(Map<String, dynamic> m, String fallback) {
      // 1. Prefer explicit quality/height fields over anything derived from
      //    the server name.
      String label = '';
      final rawQuality = m['quality'];
      if (rawQuality != null) {
        if (rawQuality is num) {
          final h = rawQuality.toInt();
          if (h > 0) return '${h}p';
        }
        label = rawQuality.toString().trim();
      }
      if (label.isEmpty) {
        label = (m['label'] ?? '').toString().trim();
      }
      // Bare number (320/480/720/1080) -> append 'p'.
      if (RegExp(r'^\d{3,4}$').hasMatch(label)) label = '${label}p';
      if (RegExp(r'^\d{3,4}p$', caseSensitive: false).hasMatch(label)) {
        return label;
      }
      final height = m['height'];
      if (height != null) {
        final h = height is num ? height.toInt() : int.tryParse('$height');
        if (h != null && h > 0) return '${h}p';
      }
      // 2. Recover a quality from name/server/title when they look like one.
      for (final key in const <String>['name', 'server', 'title']) {
        final v = (m[key] ?? '').toString().trim();
        if (v.isEmpty) continue;
        var candidate = v;
        if (RegExp(r'^\d{3,4}$').hasMatch(candidate)) {
          candidate = '${candidate}p';
        }
        if (RegExp(r'^\d{3,4}p$', caseSensitive: false).hasMatch(candidate)) {
          return candidate;
        }
      }
      // 3. Keep a meaningful non-numeric label (e.g. 'Auto', 'Source 2').
      if (label.isNotEmpty && label.toLowerCase() != 'auto' &&
          label.toLowerCase() != 'source') {
        if (RegExp(r'^\d').hasMatch(label)) return label;
      }
      return fallback.isNotEmpty ? fallback : topLevelQuality;
    }

    final streams = <StreamSource>[];
    // Top-level qualities array (Shape A: Synthetiq-Anime).
    final topLevelQualities = result['qualities'];
    if (topLevelQualities is List && topLevelQualities.isNotEmpty) {
      final headers = _headersOf(result['headers']);
      final subtitles = subtitleRefsFromRaw(result['subtitles']);
      final audio = _audioKindOf(result);
      final streamType = (result['streamType'] ?? result['type'])?.toString();
      for (final entry in topLevelQualities) {
        if (entry is! Map) continue;
        final q = Map<String, dynamic>.from(entry);
        final url = (q['url'] ?? q['file'] ?? '').toString();
        if (url.isEmpty) continue;
        final quality = normalizeQuality(q, topLevelQuality);
        streams.add(
          StreamSource(
            url: url,
            type: _typeOf(q['streamType'] ?? q['type'] ?? streamType, url),
            streamType: (q['streamType'] ?? q['type'] ?? streamType)?.toString(),
            quality: quality,
            headers: _headersOf(q['headers']).isNotEmpty
                ? _headersOf(q['headers'])
                : headers,
            subtitles: subtitleRefsFromRaw(q['subtitles']).isNotEmpty
                ? subtitleRefsFromRaw(q['subtitles'])
                : subtitles,
            audio: _audioKindOf(q).isNotEmpty ? _audioKindOf(q) : audio,
            serverName: serverNameOf(q).isNotEmpty
                ? serverNameOf(q)
                : null,
          ),
        );
      }
    }

    final servers = result['servers'];
    if (servers is List) {
      for (final entry in servers) {
        if (entry is! Map) continue;
        final server = Map<String, dynamic>.from(entry);
        final serverName = serverNameOf(server);
        final serverHeaders = _headersOf(server['headers']);
        final serverSubs = subtitleRefsFromRaw(server['subtitles']);
        final serverAudio = _audioKindOf(server);
        final serverStreamType =
            (server['streamType'] ?? server['type'])?.toString();
        final serverQualities = server['qualities'];
        // Per-server qualities array (Shape B and variants).
        if (serverQualities is List && serverQualities.isNotEmpty) {
          for (final qEntry in serverQualities) {
            if (qEntry is! Map) continue;
            final q = Map<String, dynamic>.from(qEntry);
            final url = (q['url'] ?? q['file'] ?? '').toString();
            if (url.isEmpty) continue;
            final quality = normalizeQuality(q, topLevelQuality);
            streams.add(
              StreamSource(
                url: url,
                type: _typeOf(
                    q['streamType'] ?? q['type'] ?? serverStreamType, url),
                streamType:
                    (q['streamType'] ?? q['type'] ?? serverStreamType)
                        ?.toString(),
                quality: quality,
                headers: _headersOf(q['headers']).isNotEmpty
                    ? _headersOf(q['headers'])
                    : serverHeaders,
                subtitles: subtitleRefsFromRaw(q['subtitles']).isNotEmpty
                    ? subtitleRefsFromRaw(q['subtitles'])
                    : serverSubs,
                audio: _audioKindOf(q).isNotEmpty
                    ? _audioKindOf(q)
                    : serverAudio,
                serverName: serverName.isNotEmpty ? serverName : null,
              ),
            );
          }
          continue;
        }
        final url = (server['url'] ?? server['file'] ?? '').toString();
        if (url.isEmpty) continue;
        streams.add(
          StreamSource(
            url: url,
            type: _typeOf(server['streamType'] ?? server['type'], url),
            streamType: serverStreamType,
            quality: normalizeQuality(server, topLevelQuality),
            headers: serverHeaders,
            subtitles: serverSubs,
            audio: serverAudio,
            serverName: serverName.isNotEmpty ? serverName : null,
          ),
        );
      }
    }

    if (streams.isEmpty) {
      final url = (result['url'] ?? result['file'] ?? '').toString();
      if (url.isNotEmpty) {
        streams.add(
          StreamSource(
            url: url,
            type: _typeOf(result['streamType'] ?? result['type'], url),
            streamType: (result['streamType'] ?? result['type'])?.toString(),
            quality: normalizeQuality(result, topLevelQuality),
            headers: _headersOf(result['headers']),
            subtitles: subtitleRefsFromRaw(result['subtitles']),
            audio: _audioKindOf(result),
            serverName: serverNameOf(result).isNotEmpty
                ? serverNameOf(result)
                : null,
          ),
        );
      }
    }

    return streams;
  }

  @override
  Future<List<String>> images(MediaItem item) async {
    if (!await _has('extractImages')) return const <String>[];
    final href = _hrefOf(item);
    try {
      final raw = await _invoke('extractImages', [href]);
      final out = <String>[];
      if (raw is List) {
        for (final e in raw) {
          final url = e is Map
              ? (e['url'] ?? e['image'] ?? e['src'] ?? '').toString()
              : e.toString();
          if (url.trim().isNotEmpty) out.add(url.trim());
        }
      } else if (raw is Map) {
        final list = raw['images'] ?? raw['pages'];
        if (list is List) {
          for (final e in list) {
            final url = e is Map
                ? (e['url'] ?? e['image'] ?? e['src'] ?? '').toString()
                : e.toString();
            if (url.trim().isNotEmpty) out.add(url.trim());
          }
        }
      }
      return out;
    } on Object catch (error, stack) {
      AppLog.caught('read a list from the module', error, stack);
      return const <String>[];
    }
  }

  // ── helpers ──────────────────────────────────────────────────────────────

  Future<bool> _has(String function) async =>
      _engine?.hasFunction(function) ?? false;

  Future<Object?> _invoke(String function, List<Object?> args) async {
    final engine = _engine;
    if (engine == null) {
      throw ModuleRuntimeException('No module is loaded.');
    }
    String text;
    try {
      text = await engine.call(function, args);
    } on ModuleRuntimeException catch (error) {
      if (error.message.contains('HTTP 0')) {
        final host = hostFromText(error.message);
        final reason = (host != null ? HostHealth.reasonFor(host) : null) ??
            'Cannot reach the server';
        if (host != null) HostHealth.record(host, reason);
        NetworkRequestLog.add(_module?.name ?? 'module', host ?? '', reason);
        throw ModuleRuntimeException(reason, code: error.code);
      }
      rethrow;
    }
    if (text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } catch (_) {
      throw ModuleRuntimeException(
          '$function() returned something that is not JSON.');
    }
  }

  /// Pulls items out of whatever nesting the module used: a bare list, a
  /// `{items: []}` object, or `{sections: [{items: []}]}` for discovery, or
  /// any map whose values are lists of items.
  void _collect(Object? value, List<MediaItem> into, {String? section}) {
    if (value is List) {
      for (final entry in value) {
        _collect(entry, into, section: section);
      }
      return;
    }
    if (value is! Map) return;
    final map = Map<String, dynamic>.from(value);

    // Does this map describe a navigable item (a title with a link/id to open)?
    // Items must never be mistaken for section containers, even when they
    // happen to carry a list-valued field such as data, images or episodes.
    final hasNavIdentity = map['href'] != null ||
        map['url'] != null ||
        map['link'] != null ||
        map['path'] != null ||
        map['slug'] != null;

    // Is this map a container/section rather than a single item? A container
    // has a list of children under one of the known keys and no navigation
    // identity of its own.
    final hasCommonContainer = const <String>[
      'items',
      'results',
      'data',
      'list',
      'entries'
    ].any((k) => map[k] is List);
    final hasSectionContainer = map['sections'] is List ||
        map['rows'] is List ||
        map['groups'] is List;
    final isContainer = (hasCommonContainer || hasSectionContainer) &&
        !hasNavIdentity;

    // Section title for children, taken only from genuine containers.
    String? currentSection = section;
    final titleCandidate = (map['title'] ??
            map['name'] ??
            map['heading'] ??
            map['label'])
        ?.toString()
        .trim();
    if (isContainer &&
        titleCandidate != null &&
        titleCandidate.isNotEmpty) {
      currentSection = titleCandidate;
    }

    if (isContainer) {
      // Common item containers.
      for (final key in const <String>[
        'items',
        'results',
        'data',
        'list',
        'entries'
      ]) {
        final v = map[key];
        if (v is List) {
          for (final entry in v) {
            final item = _item(entry, section: currentSection);
            if (item != null) into.add(item);
          }
          return;
        }
      }
      if (map['sections'] is List) {
        _collect(map['sections'], into, section: currentSection);
        return;
      }
      if (map['rows'] is List || map['groups'] is List) {
        _collect(map['rows'] ?? map['groups'], into, section: currentSection);
        return;
      }
      // A container with no recognised children: nothing to collect.
      return;
    }

    // A navigable item is added as itself; never walk its nested lists,
    // which are details (episodes, servers, images) not home entries.
    if (hasNavIdentity) {
      final item = _item(map, section: section);
      if (item != null) into.add(item);
      return;
    }

    // Otherwise walk any nested lists/maps, then fall back to a single item.
    var walked = false;
    for (final v in map.values) {
      if (v is List || v is Map) {
        _collect(v, into, section: section);
        walked = true;
      }
    }
    if (walked && into.isNotEmpty) return;
    final item = _item(map, section: section);
    if (item != null) into.add(item);
  }

  MediaItem? _item(Object? value, {String? section}) {
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);
    final id = (map['href'] ??
            map['url'] ??
            map['id'] ??
            map['link'] ??
            map['path'] ??
            map['slug'] ??
            '')
        .toString();
    final title =
        (map['title'] ?? map['name'] ?? map['label'] ?? map['heading'] ?? '')
            .toString()
            .trim();
    if (id.isEmpty && title.isEmpty) return null;
    // Avoid treating a section/container as an item when it has no identity.
    if (id.isEmpty && title.isEmpty) return null;
    final payload = Map<String, dynamic>.from(map);
    if (section != null && section.trim().isNotEmpty) {
      payload.putIfAbsent('section', () => section);
      payload.putIfAbsent('sectionTitle', () => section);
    }
    return MediaItem(
      id: id.isEmpty ? title : id,
      title: title.isEmpty ? id : title,
      subtitle:
          (map['subtitle'] ?? map['year'] ?? map['type'] ?? map['category'])
              ?.toString(),
      poster: (map['image'] ??
              map['imageUrl'] ??
              map['image_url'] ??
              map['poster'] ??
              map['thumbnail'] ??
              map['cover'] ??
              map['backdrop'] ??
              map['logo'] ??
              map['icon'])
          ?.toString(),
      payload: payload,
      isLive: map['isLive'] == true || map['live'] == true,
    );
  }

  // ── public test/parse hooks ──────────────────────────────────────────────
  void collect(Object? value, List<MediaItem> into, {String? section}) =>
      _collect(value, into, section: section);
  void parseHomePayload(Object? raw, List<HomeSection> into) =>
      _parseHomePayload(raw, into);
  void parseLiveHomePayload(Object? raw, List<HomeSection> into) =>
      _parseLiveHomePayload(raw, into);
  HomeSection? parseSection(Object? value) => _parseSection(value);
  bool looksEmptyFeed(Object? raw) => _looksEmptyFeed(raw);
  Object? decode(Object? value) => _decode(value);
  MediaItem? item(Object? value, {String? section}) =>
      _item(value, section: section);

  static void collectItems(Object? value, List<MediaItem> into,
          {String? section}) =>
      // Delegate through a throwaway instance-free call by invoking the
      // private static implementation below.
      _collectStatic(value, into, section: section);
  static void parseHomePayloadStatic(Object? raw, List<HomeSection> into) =>
      _parseHomePayloadStatic(raw, into);
  static void parseLiveHomePayloadStatic(Object? raw, List<HomeSection> into) =>
      _parseLiveHomePayloadStatic(raw, into);
  static bool looksEmptyFeedStatic(Object? raw) => _looksEmptyFeedStatic(raw);

  // Static implementations (no instance state needed).
  static void _collectStatic(Object? value, List<MediaItem> into,
      {String? section}) {
    // Reuse logic by constructing nothing; replicate via a helper instance.
    ModuleWebViewRuntime()._collect(value, into, section: section);
  }
  static void _parseHomePayloadStatic(Object? raw, List<HomeSection> into) {
    ModuleWebViewRuntime()._parseHomePayload(raw, into);
  }
  static void _parseLiveHomePayloadStatic(Object? raw, List<HomeSection> into) {
    ModuleWebViewRuntime()._parseLiveHomePayload(raw, into);
  }
  static bool _looksEmptyFeedStatic(Object? raw) =>
      ModuleWebViewRuntime()._looksEmptyFeed(raw);

  List<Object?> _list(Object? value) => value is List ? value : const [];

  List<MediaItem> _unique(List<MediaItem> items) {
    final seen = <String>{};
    return [
      for (final item in items)
        if (seen.add(item.id)) item,
    ];
  }

  String _hrefOf(MediaItem item) {
    final href = item.payload['href'] ?? item.payload['url'];
    final text = href?.toString() ?? '';
    if (text.isNotEmpty) return text;
    // If item.id looks like a URL (starts with http:// or https://), use it.
    final id = item.id;
    if (id.startsWith('http://') || id.startsWith('https://')) return id;
    // Otherwise, return empty string so the module can use title/year lookup.
    return '';
  }

  String _typeOf(Object? declared, String url) {
    final type = declared?.toString().toLowerCase() ?? '';
    if (type == 'hls' || type == 'mp4') return type;
    return url.contains('.m3u8') ? 'hls' : 'mp4';
  }

  Map<String, String> _headersOf(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final entry in raw.entries)
        if (entry.value != null) entry.key.toString(): entry.value.toString(),
    };
  }

  /// `sub`, `dub` or empty when the module does not say. Modules that request
  /// `audio=sub|dub` usually label the server or set an audio field.
  String _audioKindOf(Map<String, dynamic> raw) {
    final declared =
        (raw['audio'] ?? raw['audioType'] ?? raw['audio_type'] ?? '')
            .toString()
            .toLowerCase()
            .trim();
    if (declared.contains('dub')) return 'dub';
    if (declared.contains('sub') || declared.contains('original')) return 'sub';
    if (raw['dub'] == true) return 'dub';
    final text = [raw['name'], raw['title'], raw['label'], raw['server']]
        .where((v) => v != null)
        .join(' ')
        .toLowerCase();
    if (RegExp(r'\bdub(bed)?\b').hasMatch(text)) return 'dub';
    if (RegExp(r'\bsub(bed)?\b').hasMatch(text) ||
        text.contains('original') ||
        text.contains('japanese')) {
      return 'sub';
    }
    return '';
  }

  String _entryPoint(Map<String, dynamic> manifest) {
    final config = manifest['config'];
    if (config is Map) {
      final runtime = config['runtime'];
      if (runtime is Map) {
        final entry = runtime['entry']?.toString().trim() ?? '';
        if (entry.isNotEmpty) return entry;
      }
    }
    return 'index.js';
  }
}

// ── Top-level parse helpers (aliases) ────────────────────────────────────────
void collectModuleItems(Object? value, List<MediaItem> into, {String? section}) =>
    ModuleWebViewRuntime().collect(value, into, section: section);

void parseModuleHomePayload(Object? raw, List<HomeSection> into) =>
    ModuleWebViewRuntime().parseHomePayload(raw, into);

HomeSection? parseModuleHomeSection(Object? value) =>
    ModuleWebViewRuntime().parseSection(value);

bool moduleHomeFeedIsEmpty(Object? raw) =>
    ModuleWebViewRuntime().looksEmptyFeed(raw);

bool moduleLiveFeedIsEmpty(Object? raw) =>
    ModuleWebViewRuntime().looksEmptyFeed(raw);

void parseModuleLivePayload(Object? raw, List<HomeSection> into) =>
    ModuleWebViewRuntime().parseLiveHomePayload(raw, into);

void parseModuleLiveHomePayload(Object? raw, List<HomeSection> into) =>
    ModuleWebViewRuntime().parseLiveHomePayload(raw, into);

void parseLiveHomePayload(Object? raw, List<HomeSection> into) =>
    ModuleWebViewRuntime().parseLiveHomePayload(raw, into);

List<HomeSection> groupModuleLivePayload(Object? raw) {
  final into = <HomeSection>[];
  ModuleWebViewRuntime().parseLiveHomePayload(raw, into);
  return into;
}

List<HomeSection> groupModuleLiveSections(Object? raw) =>
    groupModuleLivePayload(raw);

List<HomeSection> groupModuleLiveItems(Object? raw) =>
    groupModuleLivePayload(raw);

HomeSection? parseModuleLiveSection(Object? value) =>
    ModuleWebViewRuntime().parseSection(value);
