class ContinueWatchingCardData {
  const ContinueWatchingCardData({
    required this.title,
    required this.episodeLabel,
    required this.percent,
    required this.timeLeft,
    required this.imageUrl,
  });

  final String title;
  final String episodeLabel;
  final double percent;
  final String timeLeft;
  final String? imageUrl;
}

ContinueWatchingCardData continueWatchingCardData({
  required String title,
  String? subtitle,
  int? season,
  int? episodeNumber,
  int positionMs = 0,
  int durationMs = 0,
  String? thumbUrl,
  String? poster,
}) {
  final seasonLabel = (season != null && season > 0) ? 'S$season' : '';
  final episodeLabelPart =
      (episodeNumber != null && episodeNumber > 0) ? 'E${episodeNumber.toString().padLeft(2, '0')}' : '';
  final se = [seasonLabel, episodeLabelPart].where((s) => s.isNotEmpty).join(' ');
  // Avoid repeating the season/episode code when the subtitle already carries
  // it (e.g. subtitle "S1:E01" with se "S1 E01").
  final cleanSubtitle = subtitle?.trim() ?? '';
  final sameCode = cleanSubtitle.isNotEmpty &&
      cleanSubtitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '') ==
          se.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  final label = cleanSubtitle.isNotEmpty && !sameCode
      ? (se.isEmpty ? cleanSubtitle : '$se · $cleanSubtitle')
      : se;
  final percent = durationMs <= 0
      ? 0.0
      : (positionMs / durationMs).clamp(0.0, 1.0);
  final remainingMs = (durationMs - positionMs).clamp(0, durationMs);
  final remainingMin = (remainingMs / 60000).ceil();
  final timeLeft = remainingMin <= 0 ? 'Finished' : '$remainingMin min left';
  return ContinueWatchingCardData(
    title: title,
    episodeLabel: label,
    percent: percent,
    timeLeft: timeLeft,
    imageUrl: (thumbUrl != null && thumbUrl.trim().isNotEmpty)
        ? thumbUrl.trim()
        : ((poster != null && poster.trim().isNotEmpty) ? poster.trim() : null),
  );
}
