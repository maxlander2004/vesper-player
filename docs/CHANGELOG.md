# Changelog

One line per change. Newest first.

- Retry each failed HLS piece with backoff, so a timeout or a dropped connection recovers and the download resumes from the last written piece.
- Try other header profiles on a 400 answer and refresh an expired link once before a download fails.
- Stop a pause or a failed piece from writing worker errors to the crash log.
- Keep a subtitle failure on the download row when the video finishes, instead of writing back the copy from before the subtitles ran.
- Record native Android crashes in the in-app crash log.
- Log update-check and update-download failures instead of dropping them.
- Log why a module home feed or live list stays empty.
- Save the player position when the app goes to the background, so an app kill does not lose the last few seconds.
- Run the unit and widget tests in the Android release workflow before the build.
- Remove the dead active-plugin migration that read a constant name as a key.
- Use theme colours for the busy scrim, the poster fade and the error tint, and tighten the golden tolerance to 0.5%.
- Add `docs/DEVICE-CHECKS.md` with the checks that need a phone.
- Show only the bytes a download has reached in the Downloads row, with no total, and drop the queued total from the storage strip.
- Decode download thumbnails at thumb size, so a long download list no longer holds a full poster per row in memory.
- Show the app before the catalogue finishes loading, and time out slow catalogue metadata requests quickly, so a bad network can no longer freeze the launch screen.
- Time out the WebView probe instead of letting a silent platform reply hang every module call.
- Turn off Impeller in the Android build: emulators and Windows Subsystem for Android draw with the CPU and the screen glitched there.
- Say clearly when a device has no usable Android WebView, instead of showing an empty module screen.
- Add the Vesper launcher icon: a slate play mark with a crescent and one star on a soft warm field, with an adaptive Android icon.
- Measure an HLS download's real size before the picker shows it, so the number the user approves is the number the download writes.
- Keep the approved total on the download row instead of letting it grow while the download runs.
- Log every caught error with the step name instead of dropping it silently.
- Refuse a download that would not fit, with the free and needed space in the row error.
- Document the Phase 1 audit and the PR description for the download reliability work.
