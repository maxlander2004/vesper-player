# Stremio Protocol Integration Kit

Vesper speaks the Stremio JSON add-on protocol in a path that is separate from
signed `.zip` modules. `module_signature.dart`, `module_installer.dart` and all
`module_signature_*_test.dart` checks are unchanged.

## Source hierarchy

| Role | Sources | Home rows |
| --- | --- | --- |
| Primary Home | TorrentClaw, CineTorrent, Mico Leao Dublado | Yes, in this order |
| Secondary Home | Streaming Catalogs (default URL), TMDB | Yes, after primary; can be hidden |
| Stream only | AIOStreams, MediaFusion, Comet | No; stream resolver only |
| Optional / paid | Torrentio and debrid add-ons | No; off by default |
| Direct HTTP | user-supplied manifest slots | No; off by default |

Sample slot files: `docs/stremio/priority-sources.json`,
`docs/stremio/repository.json`, `docs/stremio/catalogue.json`.

## What the adapter does

- `lib/core/plugin/stremio_client.dart`: `manifest.json`, `catalog/{type}/{id}.json`,
  `search=...`, `meta/{type}/{id}.json`, `stream/{type}/{id}.json` over Dio with
  8-second timeouts.
- `lib/core/plugin/stremio_service.dart`: Home rows only for Home-capable
  sources. Skips search-only catalogs, `showInHome: false`, required `extra`
  params without a default, and empty catalogs. Sources load in parallel with
  a 12-second overall deadline per source, so a dead add-on never blanks Home.
- `lib/core/plugin/stremio_quality.dart`: reads quality from `name`, `title`
  and `description`; keeps 480p–1080p by default; the opt-in Settings switch
  also shows below 480p and above 1080p. Source labels show the range, e.g.
  `TorrentClaw 480p-1080p`.
- `lib/core/plugin/stremio_runtime.dart`: implements `ModuleRuntime` for Stremio
  titles, so the existing detail, player and download flows work unchanged.
- `lib/core/plugin/stremio_plugin.dart` + `plugin_manager.dart`: Home add-ons
  appear as plugins; `plugin_router.dart` falls back to enabled stream add-ons.
- Headers: `behaviorHints.proxyHeaders.request` becomes `StreamSource.headers`,
  enters `HeaderLadder.buildProfiles`, the player and `download_service.dart`.
- Downloads: direct files resume with Range; 401/403 re-queries `/stream` once
  and resumes from the saved byte offset; HLS picks variants through
  `hls_variant_choice.dart`.

## Known edge cases

- Torrent-only streams (`infoHash`, no HTTP `url`) are skipped because Vesper
  has no torrent engine. Live probes on 2026-12-27 showed TorrentClaw and Mico
  Leao Dublado return `infoHash` entries without a direct URL for sampled
  titles, and CineTorrent returned no streams for the sampled movie.
- HLS variants outside 480p–1080p are hidden when the opt-in is off, unless
  every variant is outside the window; then the source's own best variant is
  still offered so the title stays playable.
- A source that returns an empty catalog row is skipped rather than shown blank.
