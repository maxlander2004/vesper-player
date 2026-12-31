# Native ExoPlayer manual test list

1. Open any title and tap Play. The native player view should mount and start the stream within 3 seconds.
2. Play/pause toggles playback.
3. Seek bar moves with playback; dragging seeks correctly.
4. Skip back 10s / forward 10s works.
5. Quality switch opens the source sheet and switching loads the new URL.
6. Audio and subtitle track sheets list tracks with language names (never codec names).
7. Unknown audio shows "Audio 2 (language not given)".
8. Applying an external subtitle loads it and displays captions.
9. Resume position restores after leaving and reopening.
10. Continue Watching updates after playback.
11. PiP, lock screen and notification controls work.
12. Background playback continues when app is backgrounded.
13. Next-episode prefetch starts the next item.
14. Hosts needing headers/proxy play without 403.
15. Torrents still use media_kit, not native ExoPlayer.
EOF