/// Use the single HLS variant choice rule for picker, size, enqueue and run.
/// Default ON once tests pass.
const bool kHlsVariantV2 = true;

/// New downloads screen layout. Default ON.
const bool kNewDownloadsScreen = true;

/// The compact downloads layout (storage strip, grouped episodes, one action
/// per row). Default ON; Settings → Downloads can flip it back per device so
/// the previous screen stays reachable without a rebuild.
const bool kDownloadsV2 = true;

/// The rebuilt search screen (suggestions, history, grouped results). Default
/// ON; Settings → Search can flip it back to the previous screen per device.
const bool kSearchV2 = true;

/// Every download produces one playable file (HLS segments are concatenated
/// and remuxed into a single .mp4). Default ON; flag kept so the previous
/// segmented behaviour stays reachable.
const bool kSingleFileDownloads = true;

/// Multi-select on the Downloads screen. Default ON.
const bool kDownloadsMultiSelect = true;
const bool kPlayerResilience = true;
const bool kUpdateProgressUI = true;
const bool kPlayerControlsV2 = true;
const bool kDownloadBadges = true;
const bool kUpdateIndicator = true;

/// Never throw away a partial download on a network failure or a stale link:
/// resume from disk instead. Default ON.
const bool kSafeResume = true;
const bool kDetailsV2 = true;
const bool kPlayerTrackSheet = true;
const bool kSizeEstimateV2 = true;
const bool kAutoSubtitles = true;
const bool kHlsHeaderLadder = true;
const bool kSourceDiagnostics = true;
const bool kSearchRows = true;
const bool kContinueWatchingRow = true;
const bool kNewPlayerScreen = true;

/// Fast, non-blocking download start: the picker probes every source once
/// through a shared cached service, enqueue never waits on the network, and the
/// download runner probes/prepares in its own stage with alternate-server
/// fallback. Default ON; flip to false for the previous behaviour.
const bool kDownloadStartV2 = true;

/// Piece-level HLS recovery: record the exact piece and HTTP status that
/// stopped a download, resume from the piece list instead of zero, and
/// re-resolve an expired/refused link once for the same episode. Default ON;
/// flip to false for the previous whole-file retry behaviour.
const bool kHlsRecoveryV2 = true;

/// Home renders each plugin's persisted rows immediately on switch and
/// refreshes in the background. Default ON.
const bool kHomeCacheV2 = true;

/// One resolved stream list per (plugin, title, episode, quality) shared by
/// Play and Download, with a 10-minute TTL. Default ON.
const bool kResolveOnceV2 = true;

/// When the active plugin cannot produce a stream, Play tries the backup
/// plugins in the user's priority order and says which one answered. ON.
const bool kPlaybackRoutingV2 = true;

/// Watch the first 6 s of playback: re-open once with vid=auto when the stream
/// has no video track, then fall back to software decoding once. ON.
const bool kPlayerBlackScreenFix = true;

/// Hide the Picture-in-Picture button on devices/builds without the native
/// handler instead of letting it throw. ON.
const bool kPlayerPipGuard = true;

/// Keep module subtitle objects `{url, language, label, format}` typed all the
/// way to the download row and the player instead of flattening them to text.
/// ON; off restores the old string path.
const bool kSubtitleObjectsV2 = true;

/// Group sources into Original/English dub rows and let bulk downloads pick an
/// audio version (original, dub, or both). ON.
const bool kDownloadAudioV2 = true;

/// Load sidecar subtitles and sibling dub files for downloaded episodes. ON.
const bool kPlayerSidecarV2 = true;

/// Inject sibling dub/original files as switchable audio tracks for downloaded
/// episodes. OFF by default: mpv cannot switch to an external audio file via
/// setAudioTrack, so enabling it played both the embedded and external audio
/// at once (doubled Japanese+English). Re-enable only once playback swaps the
/// whole media source instead of overlaying tracks.
const bool kPlayerSiblingAudioV2 = false;

/// One awaited orientation decision: landscape on open unless the user turned
/// on Auto-rotate; portrait fallback layout when the phone stays upright. ON.
const bool kPlayerOrientationV2 = true;

/// Show quality choices directly for single-episode downloads instead of the
/// server list. OFF restores the old "Choose a source" sheet.
const bool kDirectQualityPicker = true;

/// Show the in-player queue sheet for episodes and live channels.
const bool kPlayerQueueSheet = true;

/// Enable live TV discovery, home, search and playback rules.
const bool kLiveTvV1 = true;
