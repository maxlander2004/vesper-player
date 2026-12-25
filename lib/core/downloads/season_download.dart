/// Build the ordered list of episode ids in one season.
List<String> seasonEpisodeIds(
  List<Map<String, dynamic>> episodes,
  int season,
) {
  return episodes
      .where((e) => ((e['season'] as num?)?.toInt() ?? 1) == season)
      .map((e) => (e['id'] ?? '').toString())
      .where((id) => id.isNotEmpty)
      .toList(growable: false);
}

/// Progress line for a season download queue.
String seasonDownloadProgressLine(int done, int total) {
  return '$done of $total done';
}
