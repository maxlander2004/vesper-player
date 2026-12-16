# Device checks

Some behaviour cannot be proved without a phone. This list is the check to run
after an install. Mark each one only after you see it.

## Crash report

If the app closes by itself:

1. Open Vesper Player again.
2. Go to Settings → Crash log.
3. Tap Copy text, and send the text.

A native crash (Java or Kotlin) is now written to the same log by the Android
activity. The log also shows it after a restart.

If the app will not open at all, connect the phone by USB and run:

```
adb logcat -s flutter AndroidRuntime AppLog VesperWebView
```

Start the command first, then open the app and repeat the crash.

Send these details with the log:

- Phone model
- Android version
- What you did before the crash

## Downloads

1. Download an episode of a show. Open the picker for a second episode of the
   same show. The two sizes must be different. Neither size may change while
   you watch.
2. Finish a 720p download, then open the picker for the same episode. The 720p
   size must show without a new probe and without `~`.
3. Pause a download at 50%, close the app, then open it again. The row must not
   keep that size as an exact number.
4. Start a download that needs more space than the phone has free. The row must
   fail with "Not enough free space: X free, Y needed". No partial file may be
   written.
5. Download one video with two subtitle tracks, one good and one that returns
   404. The video must finish. The row must show "Subtitle failed: 404" and the
   good file must sit next to the video as `Episode 1.en.srt`.
6. A download row shows only the bytes reached (for example `552.8 MB`), with no
   total. The progress bar must only move forward.
7. Start an HLS download on a slow or unstable network. A stalled piece must
   show "Retrying piece N" and then continue. If the link is refused, the row
   must try again with a fresh link or another server before it fails. Pause a
   download and open Settings → Crash log: no `paused by user` entry may appear.

## Player

7. Play a video, then press Home. The position must be saved when the app goes
   to the background. Open the video again: it resumes near where you left it,
   not 10 seconds earlier.
8. Live TV: open a channel. There must be no seek bar, no resume point and no
   autoplay-next. A dead source must fail over to the next one.

## Modules and WebView

9. Open a module with a device that has no usable Android WebView. The app must
   say so in one sentence, not show an empty screen.
10. If Home or the live list stays empty, open Settings → Crash log. The log must
    name the module call that failed.
