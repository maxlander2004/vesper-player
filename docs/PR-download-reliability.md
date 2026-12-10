# Downloads, player, live TV, modules and home: audit and fixes

Base branch: `main`. No database schema change, no force-push, no history rewrite.

## Phase 1 — audit

The full table (area, file:line, problem, severity, how it was confirmed) is in
[`audit-phase1.md`](audit-phase1.md). Summary of the rows that led to a fix:

| Area | Problem | Severity | Status |
|------|---------|----------|--------|
| Size memory | Host + path key without the query let episodes share a size | blocker | fixed |
| Size memory | A size could be stored for an unfinished run | blocker | fixed |
| Probe | The picker could read a URL-keyed remembered size | high | fixed |
| Free space | No space check before an item, though the docs claim one | high | fixed |
| Picker | A requested quality was stored when the height was unknown | high | fixed |
| Subtitles | Sidecar name depended on the job hash, not the video stem | high | fixed |
| Subtitle selection | The player did not pick the sidecar for the chosen language | high | fixed |
| Errors | 38 empty `catch` blocks in the download, player and app-state paths | medium | fixed in the touched files |
| Settings | Legacy active-plugin migration reads a key that looks like a constant name | medium | deferred |
| CI | `flutter test` is not part of CI | medium | deferred |

## Phase 2 — one commit per fix

### `Log caught errors with their step instead of swallowing them`
`lib/core/log.dart` adds `AppLog.caught(step, error, stack)`. The empty `catch`
blocks in the download service, size probe, header ladder, notifications,
subtitle helpers, player and app state now call it with the step name.
Behaviour is unchanged; only the run log gains the reason.
Changelog: Log every caught error with the step name instead of dropping it silently.
Status: fixed. `flutter analyze` shows no errors or warnings.

### `Stop a download that would not fit on the device`
`free_space.dart` gains `spaceShortfall(free, needed)` with a 200 MB floor; the
pump checks it before an item starts and marks the row failed with the free and
needed bytes. An unknown size or unknown free space never blocks a download.
Changelog: Refuse a download that would not fit, with the free and needed space in the row error.
Status: fixed, covered by `test/free_space_test.dart`.

Earlier commits already on `main` and part of this work:

- Download sizes are identity-keyed (`moduleId + itemId + episodeId + quality + audio`),
  version 2 of the stored format, old entries ignored, remembered only when the file
  is complete, and one stored total per row that the picker, queue, list and totals
  all read. Status: fixed.
- Quality ladder, `unverified` reporting in the bulk path and in `_expandForQuality`,
  and height-based `_isDefaultQuality`. Status: fixed.
- Subtitle sidecars are named `<video stem>.<lang>.<ext>`, a failed rename is
  reported on the row, and existing files are never renamed. Status: fixed.
- Downloads group by show title across plugins; a single movie stays one flat row.
  Status: fixed.
- A download update re-checks for a newer release before and inside the first 10%.
  Status: fixed.

## Phase 3 — verification

- `flutter pub get`: pass.
- `flutter analyze --no-pub`: no errors, no warnings. The 40 remaining items are
  pre-existing deprecation infos (`package:flutter/material.dart`, `Radio.groupValue`,
  `ReorderableListView.onReorder`).
- `flutter test`: 121 tests pass.

### Needs a device check (not done here)

No Android device or emulator, no Linux desktop SDK and no display are available
in this environment, so these are listed, not marked done:

1. Download an episode, then open the picker for a second episode of the same
   show. The two sizes must differ, and neither may change while you watch.
2. Finish a 720p download, then pick 720p for the same episode: the size shows
   without a new probe, and is not marked with `~`.
3. Pause a download at 50%, kill the app, reopen: the row must not remember that
   size as exact.
4. Download with subtitles in two languages; check the names are
   `Episode 1.en.srt` and `Episode 1.ja.srt`, and that the player selects the one
   that matches the subtitle language setting.
5. Start a download with less free space than it needs; the row must fail with
   "Not enough free space: X free, Y needed" and no partial file must be written.
6. Live TV: channel opens, no seek bar, no resume point, no autoplay-next, and a
   dead source fails over to the next one.
