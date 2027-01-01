import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../search/search_text.dart';

/// A module that has been unpacked on disk and registered.
class InstalledModule {
  const InstalledModule({
    required this.moduleId,
    required this.name,
    required this.installPath,
    required this.installedAt,
    this.familyId = '',
    this.version = '0',
    this.category = 'Other',
    this.iconUrl = '',
    this.siteUrl = '',
    this.contentType = 'video',
    this.sha256,
    this.enabled = true,
    this.pinned = false,
    this.rollbackVersion,
    this.rollbackPath,
    this.pinnedVersion,
  });

  final String moduleId;
  final String familyId;
  final String name;
  final String version;
  final String category;
  final String iconUrl;
  final String siteUrl;
  final String contentType;
  final String installPath;
  final String? sha256;
  final bool enabled;
  final bool pinned;
  final DateTime installedAt;

  /// Version + install path we can revert to if the current one breaks.
  final String? rollbackVersion;
  final String? rollbackPath;

  /// When non-null, the module is locked to this version and catalogue
  /// updates are refused.
  final String? pinnedVersion;

  InstalledModule copyWith({
    bool? enabled,
    bool? pinned,
    String? version,
    String? installPath,
    String? sha256,
    String? siteUrl,
    String? rollbackVersion,
    String? rollbackPath,
    String? pinnedVersion,
    bool clearRollback = false,
    bool clearPinnedVersion = false,
  }) =>
      InstalledModule(
        moduleId: moduleId,
        familyId: familyId,
        name: name,
        version: version ?? this.version,
        category: category,
        iconUrl: iconUrl,
        siteUrl: siteUrl ?? this.siteUrl,
        contentType: contentType,
        installPath: installPath ?? this.installPath,
        sha256: sha256 ?? this.sha256,
        enabled: enabled ?? this.enabled,
        pinned: pinned ?? this.pinned,
        installedAt: installedAt,
        rollbackVersion:
            clearRollback ? null : (rollbackVersion ?? this.rollbackVersion),
        rollbackPath:
            clearRollback ? null : (rollbackPath ?? this.rollbackPath),
        pinnedVersion:
            clearPinnedVersion ? null : (pinnedVersion ?? this.pinnedVersion),
      );

  Map<String, Object?> toRow() => {
        'module_id': moduleId,
        'family_id': familyId,
        'name': name,
        'version': version,
        'category': category,
        'icon_url': iconUrl,
        'site_url': siteUrl,
        'content_type': contentType,
        'install_path': installPath,
        'sha256': sha256,
        'enabled': enabled ? 1 : 0,
        'pinned': pinned ? 1 : 0,
        'rollback_version': rollbackVersion,
        'rollback_path': rollbackPath,
        'pinned_version': pinnedVersion,
        'installed_at': installedAt.millisecondsSinceEpoch,
      };

  factory InstalledModule.fromRow(Map<String, Object?> row) => InstalledModule(
        moduleId: row['module_id'] as String,
        familyId: (row['family_id'] as String?) ?? '',
        name: (row['name'] as String?) ?? '',
        version: (row['version'] as String?) ?? '0',
        category: (row['category'] as String?) ?? 'Other',
        iconUrl: (row['icon_url'] as String?) ?? '',
        siteUrl: (row['site_url'] as String?) ?? '',
        contentType: (row['content_type'] as String?) ?? 'video',
        installPath: (row['install_path'] as String?) ?? '',
        sha256: row['sha256'] as String?,
        enabled: (row['enabled'] as int?) == 1,
        pinned: (row['pinned'] as int?) == 1,
        rollbackVersion: row['rollback_version'] as String?,
        rollbackPath: row['rollback_path'] as String?,
        pinnedVersion: row['pinned_version'] as String?,
        installedAt: DateTime.fromMillisecondsSinceEpoch(
          (row['installed_at'] as int?) ?? 0,
        ),
      );
}

/// A title the user saved to the library.
class SavedItem {
  const SavedItem({
    required this.key,
    required this.moduleId,
    required this.title,
    required this.payload,
    required this.addedAt,
    this.poster,
  });

  final String key;
  final String moduleId;
  final String title;
  final String? poster;
  final String payload;
  final DateTime addedAt;

  factory SavedItem.fromRow(Map<String, Object?> row) => SavedItem(
        key: row['item_key'] as String,
        moduleId: (row['module_id'] as String?) ?? '',
        title: (row['title'] as String?) ?? '',
        poster: row['poster'] as String?,
        payload: (row['payload'] as String?) ?? '{}',
        addedAt: DateTime.fromMillisecondsSinceEpoch(
          (row['added_at'] as int?) ?? 0,
        ),
      );
}

/// A row in the Continue Watching row on Home.
class ContinueWatchingEntry {
  const ContinueWatchingEntry({
    required this.key,
    required this.moduleId,
    required this.itemId,
    required this.title,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAt,
    this.episodeId,
    this.subtitle,
    this.poster,
    this.payload,
    this.episodeJson,
    this.season,
    this.episodeNumber,
    this.lastQuality,
    this.thumbUrl,
    this.audioLang,
    this.subtitleLang,
    this.hidden = false,
    this.completed = false,
  });

  final String key;
  final String moduleId;
  final String itemId;
  final String? episodeId;
  final String title;
  final String? subtitle;
  final String? poster;
  final String? payload;
  final String? episodeJson;
  final int? season;
  final int? episodeNumber;
  final String? lastQuality;
  final String? thumbUrl;
  final String? audioLang;
  final String? subtitleLang;
  final int positionMs;
  final int durationMs;
  final DateTime updatedAt;
  final bool hidden;
  final bool completed;

  factory ContinueWatchingEntry.fromRow(Map<String, Object?> row) =>
      ContinueWatchingEntry(
        key: (row['item_key'] as String?) ?? '',
        moduleId: (row['module_id'] as String?) ?? '',
        itemId: (row['item_id'] as String?) ?? '',
        episodeId: row['episode_id'] as String?,
        title: (row['title'] as String?) ?? '',
        subtitle: row['subtitle'] as String?,
        poster: row['poster'] as String?,
        payload: row['payload'] as String?,
        episodeJson: row['episode_json'] as String?,
        season: row['season'] as int?,
        episodeNumber: row['episode_number'] as int?,
        lastQuality: row['last_quality'] as String?,
        thumbUrl: row['thumb_url'] as String?,
        audioLang: row['audio_lang'] as String?,
        subtitleLang: row['subtitle_lang'] as String?,
        positionMs: (row['position_ms'] as int?) ?? 0,
        durationMs: (row['duration_ms'] as int?) ?? 0,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          (row['updated_at'] as int?) ?? 0,
        ),
        hidden: (row['hidden'] as int?) == 1,
        completed: (row['completed'] as int?) == 1,
      );
}

/// One saved search query.
class SearchHistoryEntry {
  const SearchHistoryEntry({
    required this.query,
    required this.normalized,
    required this.searchedAt,
    required this.useCount,
  });

  final String query;
  final String normalized;
  final DateTime searchedAt;
  final int useCount;

  factory SearchHistoryEntry.fromRow(Map<String, Object?> row) {
    final query = (row['query'] as String?) ?? '';
    final normalized = (row['normalized_query'] as String?) ?? '';
    return SearchHistoryEntry(
      query: query,
      normalized: normalized.isEmpty ? normalizeSearchText(query) : normalized,
      searchedAt: DateTime.fromMillisecondsSinceEpoch(
        (row['searched_at'] as int?) ?? 0,
      ),
      useCount: (row['use_count'] as int?) ?? 1,
    );
  }
}

/// One row of the download queue.
class DownloadEntry {
  const DownloadEntry({
    required this.key,
    required this.moduleId,
    required this.title,
    required this.url,
    required this.kind,
    required this.createdAt,
    this.id,
    this.quality = 'auto',
    this.status = 'queued',
    this.bytesDone = 0,
    this.bytesTotal = 0,
    this.totalIsEstimate = false,
    this.speedBps = 0,
    this.debugLog,
    this.resumeToken,
    this.localPath,
    this.error,
    this.headers = const {},
    this.wifiOnly = false,
    this.directory,
    this.poster,
    this.thumbnail,
    this.payload = '{}',
    this.itemId = '',
    this.episodeId = '',
    this.season,
    this.episodeNumber,
    this.audio = '',
    this.resumeSegment = 0,
    this.resumeOffset = 0,
    this.subtitlesJson,
    this.subtitleError,
    this.altSourcesJson,
    this.chosenPluginId,
    this.hlsDoneJson,
    this.variantUri,
    this.variantHeight,
    this.variantBandwidth,
    this.variantReason,
    this.audioUri,
  });

  final int? id;
  final String key;
  final String moduleId;
  final String title;
  final String url;

  /// `file` or `hls`.
  final String kind;
  final String quality;

  /// `queued`, `running`, `done`, `failed` or `canceled`.
  final String status;
  final int bytesDone;
  final int bytesTotal;
  final bool totalIsEstimate;
  final int speedBps;
  final String? debugLog;
  final String? resumeToken;
  final String? localPath;
  final String? error;
  final Map<String, String> headers;
  final DateTime createdAt;
  final bool wifiOnly;
  final String? directory;
  final String? poster;
  final String? thumbnail;
  final String payload;
  final String itemId;
  final String episodeId;
  final int? season;
  final int? episodeNumber;
  final String audio;
  final int resumeSegment;
  final int resumeOffset;
  final String? subtitlesJson;

  /// Why the sidecar subtitle download failed ("Subtitle failed: 404").
  /// Empty when every subtitle saved or none were offered.
  final String? subtitleError;

  /// JSON list of the other servers offered for the same episode, so a failed
  /// server can be swapped for the next one without re-resolving the plugin.
  final String? altSourcesJson;

  /// The plugin that actually serves this row. Usually the same as
  /// [moduleId]; a row routed to a backup plugin records that plugin here so a
  /// resume can ask the right one.
  final String? chosenPluginId;

  /// JSON list of HLS piece indexes already written to the partial file, so a
  /// retry after an expired or refused link resumes at the first missing piece
  /// instead of downloading the episode again from zero.
  final String? hlsDoneJson;

  /// Stored variant chosen when the user tapped a quality. `_run` uses this
  /// instead of choosing again.
  final String? variantUri;
  final int? variantHeight;
  final int? variantBandwidth;
  final String? variantReason;

  /// URI of the external (demuxed) audio playlist, when the chosen video
  /// variant points at an AUDIO group. Null when audio is muxed in.
  final String? audioUri;

  double get progress =>
      bytesTotal <= 0 ? 0 : (bytesDone / bytesTotal).clamp(0.0, 1.0);

  DownloadEntry copyWith({
    int? id,
    String? url,
    String? kind,
    String? quality,
    Map<String, String>? headers,
    String? payload,
    String? itemId,
    String? episodeId,
    int? season,
    int? episodeNumber,
    String? audio,
    String? status,
    int? bytesDone,
    int? bytesTotal,
    bool? totalIsEstimate,
    int? speedBps,
    String? debugLog,
    String? resumeToken,
    String? localPath,
    String? error,
    bool? wifiOnly,
    String? directory,
    String? poster,
    String? thumbnail,
    int? resumeSegment,
    int? resumeOffset,
    String? subtitlesJson,
    String? subtitleError,
    String? altSourcesJson,
    String? chosenPluginId,
    String? hlsDoneJson,
    String? variantUri,
    int? variantHeight,
    int? variantBandwidth,
    String? variantReason,
    String? audioUri,
  }) =>
      DownloadEntry(
        id: id ?? this.id,
        key: key,
        moduleId: moduleId,
        title: title,
        url: url ?? this.url,
        kind: kind ?? this.kind,
        quality: quality ?? this.quality,
        status: status ?? this.status,
        bytesDone: bytesDone ?? this.bytesDone,
        bytesTotal: bytesTotal ?? this.bytesTotal,
        totalIsEstimate: totalIsEstimate ?? this.totalIsEstimate,
        speedBps: speedBps ?? this.speedBps,
        debugLog: debugLog ?? this.debugLog,
        resumeToken: resumeToken ?? this.resumeToken,
        localPath: localPath ?? this.localPath,
        error: error ?? this.error,
        headers: headers ?? this.headers,
        payload: payload ?? this.payload,
        itemId: itemId ?? this.itemId,
        episodeId: episodeId ?? this.episodeId,
        season: season ?? this.season,
        episodeNumber: episodeNumber ?? this.episodeNumber,
        audio: audio ?? this.audio,
        createdAt: createdAt,
        wifiOnly: wifiOnly ?? this.wifiOnly,
        directory: directory ?? this.directory,
        poster: poster ?? this.poster,
        thumbnail: thumbnail ?? this.thumbnail,
        resumeSegment: resumeSegment ?? this.resumeSegment,
        resumeOffset: resumeOffset ?? this.resumeOffset,
        subtitlesJson: subtitlesJson ?? this.subtitlesJson,
        subtitleError: subtitleError ?? this.subtitleError,
        altSourcesJson: altSourcesJson ?? this.altSourcesJson,
        chosenPluginId: chosenPluginId ?? this.chosenPluginId,
        hlsDoneJson: hlsDoneJson ?? this.hlsDoneJson,
        variantUri: variantUri ?? this.variantUri,
        variantHeight: variantHeight ?? this.variantHeight,
        variantBandwidth: variantBandwidth ?? this.variantBandwidth,
        variantReason: variantReason ?? this.variantReason,
        audioUri: audioUri ?? this.audioUri,
      );

  Map<String, Object?> toRow() => {
        if (id != null) 'id': id,
        'item_key': key,
        'module_id': moduleId,
        'title': title,
        'url': url,
        'kind': kind,
        'quality': quality,
        'status': status,
        'bytes_done': bytesDone,
        'bytes_total': bytesTotal,
        'total_is_estimate': totalIsEstimate ? 1 : 0,
        'speed_bps': speedBps,
        'debug_log': debugLog,
        'resume_token': resumeToken,
        'local_path': localPath,
        'error': error,
        'headers': headers.entries
            .map((e) => '${e.key}\u0001${e.value}')
            .join('\u0002'),
        'created_at': createdAt.millisecondsSinceEpoch,
        'wifi_only': wifiOnly ? 1 : 0,
        'directory': directory,
        'poster': poster,
        'thumbnail': thumbnail,
        'payload': payload,
        'item_id': itemId,
        'episode_id': episodeId,
        'season': season,
        'episode_number': episodeNumber,
        'audio': audio,
        'resume_segment': resumeSegment,
        'resume_offset': resumeOffset,
        'subtitles_json': subtitlesJson,
        'subtitle_error': subtitleError,
        'alt_sources_json': altSourcesJson,
        'chosen_plugin_id': chosenPluginId,
        'hls_done_json': hlsDoneJson,
        'variant_uri': variantUri,
        'variant_height': variantHeight,
        'variant_bandwidth': variantBandwidth,
        'variant_reason': variantReason,
        'audio_uri': audioUri,
      };

  factory DownloadEntry.fromRow(Map<String, Object?> row) {
    final rawHeaders = (row['headers'] as String?) ?? '';
    final headers = <String, String>{};
    for (final pair in rawHeaders.split('\u0002')) {
      final bits = pair.split('\u0001');
      if (bits.length == 2) headers[bits[0]] = bits[1];
    }
    return DownloadEntry(
      id: row['id'] as int?,
      key: (row['item_key'] as String?) ?? '',
      moduleId: (row['module_id'] as String?) ?? '',
      title: (row['title'] as String?) ?? '',
      url: (row['url'] as String?) ?? '',
      kind: (row['kind'] as String?) ?? 'file',
      quality: (row['quality'] as String?) ?? 'auto',
      status: (row['status'] as String?) ?? 'queued',
      bytesDone: (row['bytes_done'] as int?) ?? 0,
      bytesTotal: (row['bytes_total'] as int?) ?? 0,
      totalIsEstimate: (row['total_is_estimate'] as int?) == 1,
      speedBps: (row['speed_bps'] as int?) ?? 0,
      debugLog: row['debug_log'] as String?,
      resumeToken: row['resume_token'] as String?,
      localPath: row['local_path'] as String?,
      error: row['error'] as String?,
      headers: headers,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as int?) ?? 0,
      ),
      wifiOnly: (row['wifi_only'] as int?) == 1,
      directory: row['directory'] as String?,
      poster: row['poster'] as String?,
      thumbnail: row['thumbnail'] as String?,
      payload: (row['payload'] as String?) ?? '{}',
      itemId: (row['item_id'] as String?) ?? '',
      episodeId: (row['episode_id'] as String?) ?? '',
      season: (row['season'] as num?)?.toInt(),
      episodeNumber: (row['episode_number'] as num?)?.toInt(),
      audio: (row['audio'] as String?) ?? '',
      resumeSegment: (row['resume_segment'] as int?) ?? 0,
      resumeOffset: (row['resume_offset'] as int?) ?? 0,
      subtitlesJson: row['subtitles_json'] as String?,
      subtitleError: row['subtitle_error'] as String?,
      altSourcesJson: row['alt_sources_json'] as String?,
      chosenPluginId: row['chosen_plugin_id'] as String?,
      hlsDoneJson: row['hls_done_json'] as String?,
      variantUri: row['variant_uri'] as String?,
      variantHeight: (row['variant_height'] as num?)?.toInt(),
      variantBandwidth: (row['variant_bandwidth'] as num?)?.toInt(),
      variantReason: row['variant_reason'] as String?,
      audioUri: row['audio_uri'] as String?,
    );
  }
}

/// One file, five tables. Raw SQL rather than drift so the project compiles
/// without a code-generation step; see README.
class AppDatabase {
  AppDatabase._();

  static final AppDatabase instance = AppDatabase._();

  Database? _db;

  Future<Database> get db async {
    final existing = _db;
    if (existing != null) return existing;
    final path = await getDatabasesPath();
    final opened = await openDatabase(
      p.join(path, 'synthetiq.db'),
      version: 20,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    _db = opened;
    return opened;
  }

  Future<void> _onCreate(Database d, int version) async {
    await d.execute('''
      CREATE TABLE modules (
        module_id TEXT PRIMARY KEY,
        family_id TEXT,
        name TEXT,
        version TEXT,
        category TEXT,
        icon_url TEXT,
        site_url TEXT,
        content_type TEXT,
        install_path TEXT,
        sha256 TEXT,
        enabled INTEGER NOT NULL DEFAULT 1,
        pinned INTEGER NOT NULL DEFAULT 0,
        rollback_version TEXT,
        rollback_path TEXT,
        pinned_version TEXT,
        installed_at INTEGER NOT NULL
      )
    ''');
    await d.execute('''
      CREATE TABLE library (
        item_key TEXT PRIMARY KEY,
        module_id TEXT,
        title TEXT,
        poster TEXT,
        payload TEXT,
        added_at INTEGER NOT NULL
      )
    ''');
    await d.execute('''
      CREATE TABLE progress (
        item_key TEXT PRIMARY KEY,
        position_ms INTEGER NOT NULL,
        duration_ms INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        module_id TEXT,
        item_id TEXT,
        episode_id TEXT,
        title TEXT,
        subtitle TEXT,
        poster TEXT,
        payload TEXT,
        episode_json TEXT,
        season INTEGER,
        episode_number INTEGER,
        last_quality TEXT,
        thumb_url TEXT,
        audio_lang TEXT,
        subtitle_lang TEXT,
        hidden INTEGER DEFAULT 0,
        completed INTEGER DEFAULT 0
      )
    ''');
    await d.execute('''
      CREATE TABLE downloads (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        item_key TEXT,
        module_id TEXT,
        title TEXT,
        url TEXT,
        kind TEXT,
        quality TEXT,
        status TEXT,
        bytes_done INTEGER DEFAULT 0,
        bytes_total INTEGER DEFAULT 0,
        total_is_estimate INTEGER DEFAULT 0,
        speed_bps INTEGER DEFAULT 0,
        debug_log TEXT,
        resume_token TEXT,
        local_path TEXT,
        error TEXT,
        headers TEXT,
        created_at INTEGER NOT NULL,
        wifi_only INTEGER DEFAULT 0,
        directory TEXT,
        poster TEXT,
        thumbnail TEXT,
        payload TEXT,
        resume_segment INTEGER DEFAULT 0,
        resume_offset INTEGER DEFAULT 0,
        subtitles_json TEXT,
        subtitle_error TEXT,
        alt_sources_json TEXT,
        chosen_plugin_id TEXT,
        hls_done_json TEXT,
        variant_uri TEXT,
        variant_height INTEGER,
        variant_bandwidth INTEGER,
        variant_reason TEXT,
        audio_uri TEXT,
        item_id TEXT,
        episode_id TEXT,
        season INTEGER,
        episode_number INTEGER,
        audio TEXT
      )
    ''');
    await d.execute('''
      CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT)
    ''');
    await d.execute('''
      CREATE TABLE search_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        query TEXT NOT NULL,
        normalized_query TEXT,
        searched_at INTEGER NOT NULL,
        use_count INTEGER DEFAULT 1,
        cache_key TEXT
      )
    ''');
    await d.execute('''
      CREATE TABLE IF NOT EXISTS cloudflare_clearance (
        host TEXT PRIMARY KEY,
        cookies TEXT NOT NULL,
        user_agent TEXT,
        saved_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      )
    ''');
  }

  Future<void> _onUpgrade(Database d, int oldVersion, int newVersion) async {
    if (oldVersion < 20) {
      try {
        await d.execute('ALTER TABLE modules ADD COLUMN site_url TEXT');
      } on Object {
        // Column may already exist; ignore.
      }
    }
    if (oldVersion < 19) {
      try {
        await d.execute('''
          CREATE TABLE IF NOT EXISTS cloudflare_clearance (
            host TEXT PRIMARY KEY,
            cookies TEXT NOT NULL,
            user_agent TEXT,
            saved_at INTEGER NOT NULL,
            expires_at INTEGER NOT NULL
          )
        ''');
      } on Object {
        // Table may already exist; ignore.
      }
    }
    if (oldVersion < 18) {
      for (final col in [
        'ALTER TABLE downloads ADD COLUMN item_id TEXT',
        'ALTER TABLE downloads ADD COLUMN episode_id TEXT',
        'ALTER TABLE downloads ADD COLUMN season INTEGER',
        'ALTER TABLE downloads ADD COLUMN episode_number INTEGER',
        'ALTER TABLE downloads ADD COLUMN audio TEXT',
      ]) {
        try {
          await d.execute(col);
        } on Object {
          // Column may already exist; ignore.
        }
      }
    }
    if (oldVersion < 17) {
      try {
        await d.execute('ALTER TABLE downloads ADD COLUMN audio_uri TEXT');
      } on Object {
        // Column may already exist; ignore.
      }
    }
    if (oldVersion < 16) {
      for (final col in [
        'ALTER TABLE downloads ADD COLUMN variant_uri TEXT',
        'ALTER TABLE downloads ADD COLUMN variant_height INTEGER',
        'ALTER TABLE downloads ADD COLUMN variant_bandwidth INTEGER',
        'ALTER TABLE downloads ADD COLUMN variant_reason TEXT',
      ]) {
        try {
          await d.execute(col);
        } on Object {
          // Column may already exist; ignore.
        }
      }
    }
    if (oldVersion < 15) {
      try {
        await d.execute('ALTER TABLE downloads ADD COLUMN subtitle_error TEXT');
      } on Object {
        // Column may already exist; ignore.
      }
    }
    if (oldVersion < 14) {
      try {
        await d.execute('ALTER TABLE downloads ADD COLUMN hls_done_json TEXT');
      } on Object {
        // Column may already exist; ignore.
      }
    }
    if (oldVersion < 13) {
      try {
        await d
            .execute('ALTER TABLE downloads ADD COLUMN chosen_plugin_id TEXT');
      } on Object {
        // Column may already exist; ignore.
      }
    }
    if (oldVersion < 11) {
      try {
        await d
            .execute('ALTER TABLE downloads ADD COLUMN alt_sources_json TEXT');
      } on Object {
        // Column may already exist; ignore.
      }
    }
    if (oldVersion < 12) {
      for (final col in [
        'ALTER TABLE modules ADD COLUMN rollback_version TEXT',
        'ALTER TABLE modules ADD COLUMN rollback_path TEXT',
        'ALTER TABLE modules ADD COLUMN pinned_version TEXT',
      ]) {
        try {
          await d.execute(col);
        } on Object {
          // Column may already exist; ignore.
        }
      }
    }
    if (oldVersion < 10) {
      for (final col in [
        'ALTER TABLE progress ADD COLUMN thumb_url TEXT',
        'ALTER TABLE progress ADD COLUMN audio_lang TEXT',
        'ALTER TABLE progress ADD COLUMN subtitle_lang TEXT',
      ]) {
        try {
          await d.execute(col);
        } on Object {
          // Column may already exist; ignore.
        }
      }
    }
    if (oldVersion < 9) {
      try {
        await d.execute('ALTER TABLE downloads ADD COLUMN subtitles_json TEXT');
      } on Object {
        // Column may already exist; ignore.
      }
    }
    if (oldVersion < 8) {
      for (final col in [
        'ALTER TABLE downloads ADD COLUMN resume_segment INTEGER DEFAULT 0',
        'ALTER TABLE downloads ADD COLUMN resume_offset INTEGER DEFAULT 0',
      ]) {
        try {
          await d.execute(col);
        } on Object {
          // Column may already exist; ignore.
        }
      }
    }
    if (oldVersion < 2) {
      try {
        await d.execute(
            'ALTER TABLE modules ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0');
      } on Object {
        // Column may already exist; ignore.
      }
      await d.execute('''
        CREATE TABLE IF NOT EXISTS search_history (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          query TEXT NOT NULL,
          searched_at INTEGER NOT NULL,
          cache_key TEXT
        )
      ''');
    }
    if (oldVersion < 7) {
      // Search history gains a normalized key and a use counter. Additive only:
      // existing rows and their timestamps are kept.
      await d.execute('''
        CREATE TABLE IF NOT EXISTS search_history (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          query TEXT NOT NULL,
          normalized_query TEXT,
          searched_at INTEGER NOT NULL,
          use_count INTEGER DEFAULT 1,
          cache_key TEXT
        )
      ''');
      for (final col in [
        'ALTER TABLE search_history ADD COLUMN normalized_query TEXT',
        'ALTER TABLE search_history ADD COLUMN use_count INTEGER DEFAULT 1',
        'ALTER TABLE search_history ADD COLUMN cache_key TEXT',
      ]) {
        try {
          await d.execute(col);
        } on Object {
          // Column may already exist; ignore.
        }
      }
      try {
        // Backfill a usable key for rows saved before this upgrade.
        await d.execute(
          "UPDATE search_history SET normalized_query = lower(trim(query)) "
          'WHERE normalized_query IS NULL OR normalized_query = \'\'',
        );
        await d.execute(
          'UPDATE search_history SET use_count = 1 WHERE use_count IS NULL',
        );
      } on Object {
        // A partially upgraded table still works; matching falls back to query.
      }
    }
    if (oldVersion < 5) {
      try {
        await d.execute('ALTER TABLE downloads ADD COLUMN resume_token TEXT');
      } on Object {
        // Column may already exist; ignore.
      }
    }
    if (oldVersion < 6) {
      try {
        await d.execute('ALTER TABLE downloads ADD COLUMN payload TEXT');
      } on Object {
        // Column may already exist; ignore.
      }
    }
    if (oldVersion < 4) {
      for (final col in [
        'ALTER TABLE downloads ADD COLUMN total_is_estimate INTEGER DEFAULT 0',
        'ALTER TABLE downloads ADD COLUMN speed_bps INTEGER DEFAULT 0',
        'ALTER TABLE downloads ADD COLUMN debug_log TEXT',
      ]) {
        try {
          await d.execute(col);
        } on Object {
          // Column may already exist; ignore.
        }
      }
    }
    if (oldVersion < 3) {
      for (final col in [
        'ALTER TABLE downloads ADD COLUMN wifi_only INTEGER DEFAULT 0',
        'ALTER TABLE downloads ADD COLUMN directory TEXT',
        'ALTER TABLE downloads ADD COLUMN poster TEXT',
        'ALTER TABLE downloads ADD COLUMN thumbnail TEXT',
      ]) {
        try {
          await d.execute(col);
        } on Object {
          // Column may already exist; ignore.
        }
      }
      for (final col in [
        'ALTER TABLE progress ADD COLUMN module_id TEXT',
        'ALTER TABLE progress ADD COLUMN item_id TEXT',
        'ALTER TABLE progress ADD COLUMN episode_id TEXT',
        'ALTER TABLE progress ADD COLUMN title TEXT',
        'ALTER TABLE progress ADD COLUMN subtitle TEXT',
        'ALTER TABLE progress ADD COLUMN poster TEXT',
        'ALTER TABLE progress ADD COLUMN payload TEXT',
        'ALTER TABLE progress ADD COLUMN episode_json TEXT',
        'ALTER TABLE progress ADD COLUMN season INTEGER',
        'ALTER TABLE progress ADD COLUMN episode_number INTEGER',
        'ALTER TABLE progress ADD COLUMN last_quality TEXT',
        'ALTER TABLE progress ADD COLUMN hidden INTEGER DEFAULT 0',
        'ALTER TABLE progress ADD COLUMN completed INTEGER DEFAULT 0',
      ]) {
        try {
          await d.execute(col);
        } on Object {
          // Column may already exist; ignore.
        }
      }
    }
  }

  Future<List<InstalledModule>> installedModules() async {
    final rows =
        await (await db).query('modules', orderBy: 'name COLLATE NOCASE');
    return rows.map(InstalledModule.fromRow).toList(growable: false);
  }

  Future<InstalledModule?> module(String moduleId) async {
    final rows = await (await db).query('modules',
        where: 'module_id = ?', whereArgs: [moduleId], limit: 1);
    return rows.isEmpty ? null : InstalledModule.fromRow(rows.first);
  }

  Future<void> upsertModule(InstalledModule module) async {
    await (await db).insert(
      'modules',
      module.toRow(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> setModuleEnabled(String moduleId, bool enabled) async {
    await (await db).update(
      'modules',
      {'enabled': enabled ? 1 : 0},
      where: 'module_id = ?',
      whereArgs: [moduleId],
    );
  }

  Future<void> deleteModule(String moduleId) async {
    await (await db)
        .delete('modules', where: 'module_id = ?', whereArgs: [moduleId]);
  }

  Future<List<SavedItem>> savedItems() async {
    final rows = await (await db).query('library', orderBy: 'added_at DESC');
    return rows.map(SavedItem.fromRow).toList(growable: false);
  }

  Future<void> saveItem({
    required String key,
    required String moduleId,
    required String title,
    required String payload,
    String? poster,
  }) async {
    await (await db).insert(
      'library',
      {
        'item_key': key,
        'module_id': moduleId,
        'title': title,
        'poster': poster,
        'payload': payload,
        'added_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> unsaveItem(String key) async {
    await (await db).delete('library', where: 'item_key = ?', whereArgs: [key]);
  }

  Future<void> saveProgress(
    String key,
    int positionMs,
    int durationMs, {
    String? moduleId,
    String? itemId,
    String? episodeId,
    String? title,
    String? subtitle,
    String? poster,
    String? payload,
    String? episodeJson,
    int? season,
    int? episodeNumber,
    String? lastQuality,
    String? thumbUrl,
    String? audioLang,
    String? subtitleLang,
    bool hidden = false,
    bool completed = false,
  }) async {
    await (await db).insert(
      'progress',
      {
        'item_key': key,
        'position_ms': positionMs,
        'duration_ms': durationMs,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
        'module_id': moduleId,
        'item_id': itemId,
        'episode_id': episodeId,
        'title': title,
        'subtitle': subtitle,
        'poster': poster,
        'payload': payload,
        'episode_json': episodeJson,
        'season': season,
        'episode_number': episodeNumber,
        'last_quality': lastQuality,
        'thumb_url': thumbUrl,
        'audio_lang': audioLang,
        'subtitle_lang': subtitleLang,
        'hidden': hidden ? 1 : 0,
        'completed': completed ? 1 : 0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<int?> resumePosition(String key) async {
    final rows = await (await db).query(
      'progress',
      where: 'item_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['position_ms'] as int?;
  }

  /// Rows eligible for the Continue Watching row: hidden=0, completed=0,
  /// with at least 30 s or 2% watched and less than 95% watched.
  Future<List<ContinueWatchingEntry>> continueWatching({int limit = 20}) async {
    final rows = await (await db).query(
      'progress',
      where: 'hidden = 0 AND completed = 0',
      orderBy: 'updated_at DESC',
    );
    final result = <ContinueWatchingEntry>[];
    final seen = <String>{};
    for (final row in rows) {
      final entry = ContinueWatchingEntry.fromRow(row);
      if (entry.moduleId.isEmpty || entry.itemId.isEmpty) continue;
      if (entry.title.isEmpty) continue;
      final seriesKey = '${entry.moduleId}:${entry.itemId}';
      if (seen.contains(seriesKey)) continue;
      seen.add(seriesKey);
      final pos = entry.positionMs;
      final dur = entry.durationMs;
      if (dur <= 0) continue;
      // Rule: watched more than 5s and not finished.
      if (pos <= 5000) continue;
      // Hide when 95%+ watched or <90s remain.
      if (pos >= (dur * 0.95).round()) continue;
      if (dur - pos < 90000) continue;
      result.add(entry);
      if (result.length >= limit) break;
    }
    return result;
  }

  /// All progress rows (continue-watching, completed and hidden) for backup.
  Future<List<ContinueWatchingEntry>> allProgress() async {
    final rows = await (await db).query('progress', orderBy: 'updated_at DESC');
    return rows.map(ContinueWatchingEntry.fromRow).toList();
  }

  Future<void> hideFromContinueWatching(String key) async {
    await (await db).update(
      'progress',
      {'hidden': 1},
      where: 'item_key = ?',
      whereArgs: [key],
    );
  }

  Future<void> markWatched(String key) async {
    await (await db).update(
      'progress',
      {'completed': 1},
      where: 'item_key = ?',
      whereArgs: [key],
    );
  }

  Future<int> enqueueDownload(DownloadEntry entry) async {
    final row = Map<String, Object?>.from(entry.toRow())..remove('id');
    return (await db).insert('downloads', row);
  }

  Future<void> updateDownload(DownloadEntry entry) async {
    final id = entry.id;
    if (id == null) return;
    final row = Map<String, Object?>.from(entry.toRow())..remove('id');
    await (await db).update('downloads', row, where: 'id = ?', whereArgs: [id]);
  }

  Future<List<DownloadEntry>> downloads() async {
    final rows =
        await (await db).query('downloads', orderBy: 'created_at DESC');
    return rows.map(DownloadEntry.fromRow).toList(growable: false);
  }

  Future<DownloadEntry?> nextQueued() async {
    final rows = await (await db).query(
      'downloads',
      where: 'status = ?',
      whereArgs: ['queued'],
      orderBy: 'created_at ASC',
      limit: 1,
    );
    return rows.isEmpty ? null : DownloadEntry.fromRow(rows.first);
  }

  Future<void> deleteDownload(int id) async {
    await (await db).delete('downloads', where: 'id = ?', whereArgs: [id]);
  }

  Future<String?> setting(String key) async {
    final rows = await (await db)
        .query('kv', where: 'k = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : rows.first['v'] as String?;
  }

  Future<void> setSetting(String key, String value) async {
    await (await db).insert(
      'kv',
      {'k': key, 'v': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Map<String, String>> allSettings() async {
    final rows = await (await db).query('kv');
    return {
      for (final row in rows) (row['k'] as String): (row['v'] as String?) ?? '',
    };
  }

  /// Records a query that was actually run. Re-running the same text bumps its
  /// timestamp and counter instead of adding a duplicate row.
  Future<void> addSearchHistory(String query, {String? cacheKey}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final normalized = normalizeSearchText(trimmed);
    final now = DateTime.now().millisecondsSinceEpoch;
    final d = await db;
    final rows = await d.query(
      'search_history',
      where: 'normalized_query = ? OR lower(trim(query)) = ?',
      whereArgs: [normalized, trimmed.toLowerCase()],
      limit: 1,
    );
    try {
      if (rows.isNotEmpty) {
        final id = rows.first['id'];
        await d.rawUpdate(
          'UPDATE search_history SET query = ?, normalized_query = ?, '
          'searched_at = ?, use_count = COALESCE(use_count, 1) + 1, '
          'cache_key = COALESCE(?, cache_key) WHERE id = ?',
          [trimmed, normalized, now, cacheKey, id],
        );
      } else {
        await d.insert('search_history', {
          'query': trimmed,
          'normalized_query': normalized,
          'searched_at': now,
          'use_count': 1,
          'cache_key': cacheKey,
        });
      }
    } on Object {
      // Older schema without the new columns: fall back to the old insert.
      await d.insert('search_history', {
        'query': trimmed,
        'searched_at': now,
        'cache_key': cacheKey,
      });
    }
    // Keep newest 50.
    await d.rawDelete(
      'DELETE FROM search_history WHERE id NOT IN (SELECT id FROM search_history ORDER BY searched_at DESC LIMIT 50)',
    );
  }

  Future<List<({String query, DateTime time, String? key})>>
      searchHistory() async {
    final rows =
        await (await db).query('search_history', orderBy: 'searched_at DESC');
    return rows
        .map((r) => (
              query: (r['query'] as String?) ?? '',
              time: DateTime.fromMillisecondsSinceEpoch(
                  (r['searched_at'] as int?) ?? 0),
              key: r['cache_key'] as String?,
            ))
        .toList(growable: false);
  }

  /// History with the normalized key and use count the suggestions rank on.
  Future<List<SearchHistoryEntry>> searchHistoryEntries() async {
    final rows =
        await (await db).query('search_history', orderBy: 'searched_at DESC');
    return rows.map(SearchHistoryEntry.fromRow).toList(growable: false);
  }

  Future<void> deleteSearchHistory(String query) async {
    await (await db)
        .delete('search_history', where: 'query = ?', whereArgs: [query]);
  }

  Future<void> clearSearchHistory() async {
    await (await db).delete('search_history');
  }

  Future<Map<String, Object?>?> cloudflareClearance(String host) async {
    final rows = await (await db).query(
      'cloudflare_clearance',
      where: 'host = ?',
      whereArgs: [host],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> saveCloudflareClearance({
    required String host,
    required String cookies,
    String? userAgent,
    required int savedAt,
    required int expiresAt,
  }) async {
    await (await db).insert(
      'cloudflare_clearance',
      {
        'host': host,
        'cookies': cookies,
        'user_agent': userAgent,
        'saved_at': savedAt,
        'expires_at': expiresAt,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteCloudflareClearance(String host) async {
    await (await db)
        .delete('cloudflare_clearance', where: 'host = ?', whereArgs: [host]);
  }

  Future<List<String>> cloudflareClearanceHosts() async {
    final rows = await (await db).query('cloudflare_clearance');
    return rows
        .map((r) => (r['host'] as String?) ?? '')
        .where((h) => h.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}
