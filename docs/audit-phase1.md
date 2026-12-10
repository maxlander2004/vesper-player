# Phase 1 audit — downloads, player, live TV, modules, home, settings, errors, CI

How each row was confirmed is stated in the last column. "Code reading" means the
file was read; "test" means a unit or widget test covers it; "device" means it was
seen on a real device (none of these rows were).

Severity: blocker = data loss or a wrong number the user acts on; high = the user
sees a broken or misleading result; medium = a failure is hidden or recoverable
with effort; low = cosmetic or conservative.

| # | Area | File:line | Problem | Severity | Confirmed |
|---|------|-----------|---------|----------|-----------|
| 1 | Downloads / size memory | `lib/core/downloads/size_memory.dart:26,102` | Key was host + path + quality; the query was dropped, so two episodes of the same show on the same host could share one remembered size. | blocker | Code reading, `test/size_memory_test.dart` |
| 2 | Downloads / size memory | `lib/core/downloads/download_service.dart:1262` | A size could be stored for a run that did not finish. | blocker | Code reading, `test/download_size_test.dart` |
| 3 | Downloads / probe | `lib/core/downloads/size_probe.dart:1292` | The picker could answer from a URL-keyed remembered size. | high | Code reading, `test/source_info_service_test.dart` |
| 4 | Downloads / free space | `lib/core/downloads/download_service.dart:676` | No free-space check before an item, although `docs/ARCHITECTURE.md:49` says the worker checks. A full disk failed the file halfway. | high | Code reading, fixed in `e585861`, `test/free_space_test.dart` |
| 5 | Downloads / subtitles | `lib/core/downloads/subtitle_helpers.dart:78,110,174` and `download_service.dart:1310` | Failures while parsing or saving a sidecar were swallowed. | medium | Code reading, fixed in `9f6980a` |
| 6 | Downloads / cleanup | `download_service.dart:1815,2131,2701,2707` | Deleting a stale part or HLS piece could fail with no trace. | low | Code reading, now logged in `9f6980a` |
| 7 | Downloads / notifications | `download_notifications.dart:134,141` | A failed notification update was invisible. | low | Code reading, now logged in `9f6980a` |
| 8 | Download UI / picker | `lib/ui/detail_screen.dart:689` | Free space and the estimated size are shown, and a download that would not fit asks first. | — | Code reading, no problem |
| 9 | Download UI / picker colours | `detail_screen.dart:1411,1553,2047,1781,3389` | Five hard-coded colours remain: a poster scrim, a fade and an error tint. They are deliberately outside the theme. | low | Code reading, deferred |
| 10 | Download UI / bulk download | `detail_screen.dart:2399` | A requested quality was stored when the variant height was unknown. | high | Code reading, fixed before this phase |
| 11 | Download UI / totals | `lib/ui/downloads_screen.dart:286` | "Used" reads the bytes on disk; "Total queued" sums the stored row totals. | — | Code reading, `test/download_presentation_test.dart` |
| 12 | Player / tracks | `lib/ui/player_screen.dart:243,263,967` | Selecting an audio or subtitle track could throw with no trace. | medium | Code reading, now logged in `9f6980a` |
| 13 | Player / subtitles | `player_screen.dart:739` | The sidecar had to be found by name to be auto-selected. | high | Code reading, fixed before this phase |
| 14 | Player / progress | `player_screen.dart:1331` | The last progress save on dispose is fire-and-forget. | medium | Code reading, deferred — needs a device check of the last 10 s |
| 15 | Live TV | `lib/core/live_playback.dart:1`, `app_state.dart:998` | Live items skip progress, autoplay-next, the seek bar and the duration; failed hosts are remembered. No problem found in the rules. | — | Code reading; playback needs a device check |
| 16 | Modules and runtime | `lib/core/module/`, `lib/core/plugin/`, `app_state.dart:358` | Repository sources load with per-source status and one warning per failing source. No blocker found in the code paths read. | — | Code reading, deferred (deep review not finished) |
| 17 | Home and search | `lib/ui/home_screen.dart`, `lib/ui/search_screen.dart`, `lib/core/plugin/home_cache.dart` | Home cache key is versioned; no blocker found. | — | Code reading, `test/home_cache_test.dart` |
| 18 | Settings / migration | `app_state.dart:395` | The legacy active-plugin migration reads `prefs.getString('_kActivePlugin')`, which looks like a constant name used as a key. The old key name is not recorded anywhere in this repo. | medium | Code reading, deferred — guessing the key could migrate the wrong plugin |
| 19 | Error handling | `lib/core/update/update_controller.dart:142,203,237,…` (15 sites), `update_checker.dart:217,282,345` | Update check and download failures are still swallowed. | medium | Code reading, deferred — outside the download/player scope of this phase |
| 20 | Tests and CI | `.github/workflows/android-release.yml:241` | CI runs `flutter analyze` and the device smoke test, but never `flutter test`, so the 121 unit and widget tests only run locally. | medium | Code reading, deferred — a release-workflow change needs the owner's approval |
| 21 | Goldens | `test/download_sheet_golden_test.dart:92` | The golden comparator allows a 2% difference, so font differences do not fail CI. | — | Code reading |

## What this audit does not cover

- No Android device or emulator and no Linux desktop SDK are available in this
  environment. Picture, PiP, live playback, sidecar loading and real download
  sizes are listed as device checks in the PR description, not as done.
- The module runtime, catalogue client and search engine were read only at their
  entry points. A deeper review is deferred and listed in row 16.
