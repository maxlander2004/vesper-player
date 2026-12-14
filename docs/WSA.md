# Running on Windows Subsystem for Android (WSA)

WSA is a test target. It has no graphics card, no Google Play and no phone
storage, so treat everything you see there as a smoke check, not as proof that
the app works on a phone.

## Install

1. Open **Windows Subsystem for Android** settings.
2. Turn on **Developer mode**. Note the `127.0.0.1:58526` address it shows.
3. On Windows, install the Android platform tools, then run:

   ```bat
   adb connect 127.0.0.1:58526
   adb install -r app-release.apk
   ```

4. Open **Vesper** from the WSA app list.

Use **`app-release-emulator.apk`** from the release. It is the same app as
`app-release.apk`, with one difference: it keeps the stable Skia renderer.
Both files contain the emulator's native code (`x86_64` mpv and FFmpeg).

## The screen is glitchy

Emulators draw with the CPU, and Flutter's newer renderer (Impeller) expects a
real graphics card. The build turns Impeller off for this reason, so the app
uses the older, stable Skia renderer.

The normal `app-release.apk` keeps Flutter's newer renderer (Impeller) for real
phones. If you build the APK yourself for an emulator, add this line inside
`<application>` in `android/app/src/main/AndroidManifest.xml`:

```xml
<meta-data android:name="io.flutter.embedding.android.EnableImpeller"
    android:value="false" />
```

## Modules show nothing, or a movie page never opens

Modules run in Android's **WebView**. A WSA image without it cannot run any
module. The app now says so on screen instead of showing an empty page.

- Check **Settings → Apps → Android System WebView** in WSA.
- If it is missing or very old, install or update "Android System WebView".
- Then open Vesper again.

## Video stutters or has no sound

WSA has no hardware video decoder and its sound device is virtual. Playback
there is a test only. Use a phone to judge playback quality.

## Downloads

Pick a folder with the app's own folder picker. WSA shares Windows folders
under `/sdcard`. If a download fails with a permission error, give Vesper
**All files access** in WSA settings, or pick a folder under `/sdcard/Download`.

## Get the reason for a failure

```bat
adb logcat -s flutter AndroidRuntime AppLog
```

`AppLog` lines name the step that failed, for example
`[AppLog] create the Android WebView failed: ...`.
