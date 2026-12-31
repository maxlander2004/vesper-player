/// Normalises a language code or name to a lower-case two-letter code when
/// possible, otherwise returns the trimmed lower-case value.
String normalizeAudioLanguage(String? value) {
  final v = (value ?? '').trim().toLowerCase();
  if (v.isEmpty) return '';
  if (v.length >= 2) return v.substring(0, 2);
  return v;
}

/// True when the stream already carries the user's default language.
bool streamHasDefaultLanguage({
  required String? streamLanguage,
  required String? audio,
  required String defaultLanguage,
}) {
  final def = normalizeAudioLanguage(defaultLanguage);
  if (def.isEmpty) return false;
  final lang = normalizeAudioLanguage(streamLanguage);
  if (lang.isNotEmpty && lang == def) return true;
  if (def == 'en' && (audio ?? '').toLowerCase() == 'dub') return true;
  return false;
}

/// True when an extra audio track should be offered or asked for.
bool shouldOfferExtraAudio({
  required String? streamLanguage,
  String? originalLanguage,
  required String defaultLanguage,
  String? audio,
}) {
  if (streamHasDefaultLanguage(
    streamLanguage: streamLanguage,
    audio: audio,
    defaultLanguage: defaultLanguage,
  )) {
    return false;
  }
  final def = normalizeAudioLanguage(defaultLanguage);
  final original = normalizeAudioLanguage(originalLanguage);
  if (original.isNotEmpty && original == def) return false;
  return true;
}

bool needsExtraAudio({
  required String? streamLanguage,
  String? originalLanguage,
  required String defaultLanguage,
  String? audio,
}) =>
    shouldOfferExtraAudio(
      streamLanguage: streamLanguage,
      originalLanguage: originalLanguage,
      defaultLanguage: defaultLanguage,
      audio: audio,
    );

bool shouldAddEnglishAudio({
  required String? streamLanguage,
  String? originalLanguage,
  required String defaultLanguage,
  String? audio,
}) =>
    shouldOfferExtraAudio(
      streamLanguage: streamLanguage,
      originalLanguage: originalLanguage,
      defaultLanguage: defaultLanguage,
      audio: audio,
    );
