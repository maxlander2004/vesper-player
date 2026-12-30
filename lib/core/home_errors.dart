/// Maps a module's raw Home failure into one short reason the user can read.
///
/// The wording is fixed on purpose so the Home screen, the debug line and the
/// module logs all agree:
/// * timeout / no answer      -> "The server is too slow"
/// * 403 / blocked / rate limit -> "Provider is busy, try again."
/// * missing metadata / empty -> "This provider has no Home data"
/// * bad answer               -> "Bad answer from provider"
String shortHomeReason(Object? error, {int? status}) {
  final raw = error?.toString() ?? '';
  final lower = raw.toLowerCase();
  final code = status ?? _statusFromText(lower);
  if (code == 401 ||
      code == 403 ||
      code == 429 ||
      code == 451 ||
      lower.contains('forbidden') ||
      lower.contains('blocked') ||
      lower.contains('rate limit') ||
      lower.contains('too many requests') ||
      lower.contains('cloudflare') ||
      lower.contains('just a moment') ||
      lower.contains('busy') ||
      lower.contains('unauthorized')) {
    return 'Provider is busy, try again.';
  }
  if (lower.contains('metadata') ||
      lower.contains('no home') ||
      lower.contains('no such title') ||
      lower.contains('has no home data') ||
      lower.contains('empty feed')) {
    return 'This provider has no Home data';
  }
  if (lower.contains('timeout') ||
      lower.contains('timed out') ||
      lower.contains('too slow') ||
      lower.contains('taking too long') ||
      lower.contains('did not answer') ||
      lower.contains('http 0') ||
      lower.contains('cannot reach') ||
      lower.contains('unreachable') ||
      lower.contains('host lookup') ||
      lower.contains('network') ||
      lower.contains('connection') ||
      lower.contains('socket') ||
      lower.contains('transport') ||
      code == 408 ||
      code == 504) {
    return 'The server is too slow';
  }
  if (lower.contains('json') ||
      lower.contains('invalid') ||
      lower.contains('bad answer') ||
      lower.contains('not be read') ||
      lower.contains('parse') ||
      lower.contains('unexpected') ||
      lower.contains('malformed')) {
    return 'Bad answer from provider';
  }
  return 'Bad answer from provider';
}

int? _statusFromText(String lower) {
  final match = RegExp(r'(?:http|status)\s*[: ]?\s*(\d{3})\b').firstMatch(lower);
  if (match == null) return null;
  final value = int.tryParse(match.group(1) ?? '');
  return value == null || value == 0 ? null : value;
}
