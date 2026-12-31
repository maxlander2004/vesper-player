# Next batch notes

- Port Vega's HttpDownloadModule.kt engine into lib/core/downloads/download_service.dart: multi-connection range download with saved ranges, ETag/Last-Modified validator, backoff, connection lowering on 429/503, Range 0-0 probe, same-quality server fallback, and source refresh that asks the module again for the same server and quality. Retry must continue from the saved byte, never restart at zero.
- Cross-module English audio pairing: when the source has no audio in the user's language, search other installed modules for the same title, year, type and episode with that audio, fetch it, pair it with the video (local dual-audio mux or synced second track), and label it "English audio from <Module>". Never pair a wrong title. If nothing is found, say "No English audio found for this title."
- Native player still needs PiP, lock screen and notification controls, background playback, next-episode prefetch, and full header/proxy handling on the Media3 screen.
EOF