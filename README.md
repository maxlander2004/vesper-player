# Vesper Player

> A module-driven Android media player. A lean client plus a catalogue of
> content modules — the CloudStream / Stremio shape, built on Flutter.

**Status: builds on CI; not yet run on a phone.** The GitHub Actions workflow
compiles a release APK; nobody has installed it and pressed play yet. Treat
every screen as unverified until the first green build has been tried.

## What it is

Vesper ships no media and hosts nothing. Modules point at third-party sites;
what they return, and whether you may watch it where you live, is on you and
on whoever published the module. CloudStream is GPL-3.0 — copying its source
would make this project GPL-3.0 too. Nothing here is derived from it.

The catalogue is [kas021/Synthetiq-Modules](https://github.com/kas021/Synthetiq-Modules):
install modules, browse and search them, play, download for offline use, and
check for app updates.

## What a module is

A module release is a small zip. Not a DEX, not native code:

```
An1me-1.1.1.zip
  module.json    # contractVersion 4, config.runtime.entry = index.js
  index.js       # the whole module, ~45 KB of plain JavaScript
```

`index.js` assigns six functions on `globalThis`:

| function | returns |
| --- | --- |
| `discoveryHome()` | `{sections: [{items: [{title, href, image}]}]}` |
| `discoveryFeed(feedId, page)` | `{items: [...], hasMore}` |
| `searchResults(query, page)` | `[{title, href, image}]` (page is 0-based) |
| `extractDetails(href)` | `{title, description, image, href}` |
| `extractEpisodes(href)` | `[{number, href, title, image}]` |
| `extractStreamUrl(episodeHref, lang)` | `{servers: [{name, url, headers, streamType}], url, ...}` |

and calls one host function, `fetchv2(url, headers, method, body)`, for every
network request. That is the entire contract this app implements.

## How the app hosts them

Android's own WebView runs `index.js`. `fetchv2` is a `postMessage` round trip
to Dart, where dio performs the request with the headers the module scraped
(User-Agent, Referer) and hands the body back into the page. No native
JavaScript build step, and no plugin that applies the Kotlin Gradle Plugin
itself — which is what broke `flutter_js` on Flutter 3.50 and failed
`:flutter_js:compileReleaseKotlin` on every build.

See [docs/MODULE-RUNTIME.md](docs/MODULE-RUNTIME.md) for the bridge design, and
[docs/WSA.md](docs/WSA.md) to run the app on Windows Subsystem for Android.

## What is not done

- **Key rotation and other publishers.** Every release carries an ECDSA P-256
  `signature` over its release fields and checksum. Install verifies it against
  the pinned key of `kas021/Synthetiq-Modules` and refuses unsigned or invalid
  modules. A module signed by another repository's key needs a new pinned key
  in an app release. SHA-256 against `SHA256SUMS` / `repository.json` is still
  checked as well.
- **Manga and image modules.** The catalogue also ships `contentType: image`
  modules. The runtime loads them, but the UI is built around video.
- **The player on a real device.** media_kit's libmpv playback, the download
  queue and the WebView host have all never run outside CI.

## Stack

| Concern | Choice |
| --- | --- |
| UI + app | Flutter 3.22+, Material 3 |
| Module code | Android WebView (`webview_flutter`) |
| Playback | `media_kit` + libmpv |
| Storage | `sqflite` (see the drift note) |
| Networking | `dio` (Range requests, progress, cancellation) |
| Archive | `archive` (unzip module packages) |

**Deviation from the original plan:** `drift` was dropped for raw `sqflite`.
Drift needs `*.g.dart` files from `build_runner`, which could not be generated
where this was written, so the project would not compile at all. The schema in
`lib/core/db/app_database.dart` ports to drift directly if you want the
type-safe queries back.

## Build

The repository ships no `android/` folder — a Gradle wrapper binary cannot be
authored from here. CI generates it, and so should you:

```bash
flutter create --platforms=android --org com.synthetiq --project-name vesper_player __scaffold
cp -r __scaffold/android . && rm -rf __scaffold
sed -i 's#<application#<uses-permission android:name="android.permission.INTERNET" />\n    <application#' \
  android/app/src/main/AndroidManifest.xml
flutter pub get
flutter build apk --release
```

`.github/workflows/android-release.yml` does exactly that on every push to
`main`, uploads the APKs, and attaches them to a GitHub release on a `v*` tag.
It also copies the committed launcher icon from `assets/icon/android/` into the
generated `res/` folder, so the app shows the Vesper mark. To redraw the icon,
run `python3 assets/icon/make_icon.py` (needs Pillow).

## Releasing

APKs are distributed **only** as GitHub Release assets built by CI. They are
never committed to git (see `.gitignore`). Each release carries two files:
`app-release.apk` for phones, and `app-release-emulator.apk` for emulators and
the Windows Subsystem for Android, which draws with the CPU and needs the older
Skia renderer. The in-app updater always installs `app-release.apk`. See [docs/RELEASING.md](docs/RELEASING.md)
for the full process and `scripts/release.sh` for automation.

## Layout

```
lib/
  main.dart                     entry point, service wiring
  app.dart                      theme + MaterialApp
  core/
    models.dart                 catalogue, module and media models
    app_state.dart              ChangeNotifier that holds everything
    db/app_database.dart        sqflite schema and queries
    catalogue/
      catalogue_client.dart     fetch + parse + checksum the catalogue
      module_installer.dart     download, verify, unzip, register
    module/
      module_runtime.dart       the interface every host implements
      webview_bridge.dart       WebView + JavaScript bridge (fetchv2)
      webview_runtime.dart      Contract V4 JSON -> media models
      package_runtime.dart      inspection of an installed package
    downloads/download_service.dart  queue, HLS, resume, cleanup
    update/update_checker.dart  check.json auto-update
  ui/                           screens + shared widgets
```

## Legal

This app ships no media and hosts nothing. Modules point at third-party sites;
what they return, and whether you may watch it where you live, is on you and on
whoever published the module. CloudStream is GPL-3.0 — copying its source
would make this project GPL-3.0 too. Nothing here is derived from it.
