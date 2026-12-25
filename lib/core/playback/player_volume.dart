/// App-volume helpers for the player, kept as pure functions so they can be
/// tested without a device or any Android code.
library;

/// Minimum and maximum app volume in percent.
const double kMinAppVolume = 0.0;
const double kMaxAppVolume = 200.0;
const double kNormalAppVolume = 100.0;

/// Clamps an app volume percent to the allowed range.
double clampAppVolume(double percent) {
  if (percent < kMinAppVolume) return kMinAppVolume;
  if (percent > kMaxAppVolume) return kMaxAppVolume;
  return percent;
}

/// Converts an app volume percent (0..200) to the player gain value passed to
/// libmpv. 100 percent is normal; 200 percent is double.
double appVolumeToPlayerGain(double percent) => clampAppVolume(percent);

/// Whether an app volume percent is boosted above normal.
bool isBoostedAppVolume(double percent) =>
    clampAppVolume(percent) > kNormalAppVolume;

/// Reads a saved app volume percent, falling back to normal when missing or
/// invalid.
double parseAppVolume(String? raw, {double fallback = kNormalAppVolume}) {
  if (raw == null || raw.trim().isEmpty) return clampAppVolume(fallback);
  final parsed = double.tryParse(raw.trim());
  if (parsed == null) return clampAppVolume(fallback);
  return clampAppVolume(parsed);
}

/// Formats an app volume percent for display, e.g. "135%".
String formatAppVolume(double percent) =>
    '${clampAppVolume(percent).round()}%';
