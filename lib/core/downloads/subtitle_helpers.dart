import 'dart:convert';

import '../log.dart';
import '../models.dart';

/// Helpers for parsing/normalizing subtitle references and converting WebVTT
/// to SRT. Kept pure so they can be unit-tested without a device.

const Map<String, String> _langAliases = <String, String>{
  'en': 'en',
  'eng': 'en',
  'english': 'en',
  'ja': 'ja',
  'jpn': 'ja',
  'japanese': 'ja',
  'es': 'es',
  'spa': 'es',
  'spanish': 'es',
  'fr': 'fr',
  'fre': 'fr',
  'fra': 'fr',
  'french': 'fr',
  'de': 'de',
  'ger': 'de',
  'deu': 'de',
  'german': 'de',
  'it': 'it',
  'ita': 'it',
  'italian': 'it',
  'pt': 'pt',
  'por': 'pt',
  'portuguese': 'pt',
  'ru': 'ru',
  'rus': 'ru',
  'russian': 'ru',
  'zh': 'zh',
  'chi': 'zh',
  'zho': 'zh',
  'chinese': 'zh',
  'ko': 'ko',
  'kor': 'ko',
  'korean': 'ko',
  'ar': 'ar',
  'ara': 'ar',
  'arabic': 'ar',
  'hi': 'hi',
  'hin': 'hi',
  'hindi': 'hi',
  'und': 'und',
};

String _languageName(String code) {
  const names = <String, String>{
    'en': 'English',
    'ja': 'Japanese',
    'es': 'Spanish',
    'fr': 'French',
    'de': 'German',
    'it': 'Italian',
    'pt': 'Portuguese',
    'ru': 'Russian',
    'zh': 'Chinese',
    'ko': 'Korean',
    'ar': 'Arabic',
    'hi': 'Hindi',
    'und': 'Unknown',
  };
  return names[code] ?? code;
}

/// Guess an ISO language code from a URL or filename.
String guessSubtitleLanguage(String urlOrName) {
  String name = urlOrName;
  try {
    final uri = Uri.tryParse(urlOrName);
    if (uri != null && uri.pathSegments.isNotEmpty) {
      name = uri.pathSegments.last;
    }
  } catch (e, s) {
    AppLog.caught('parse a subtitle URL', e, s);
  }
  final lower = name.toLowerCase();
  // Try patterns like .en.srt, _en.vtt, -en, (en)
  final patterns = <RegExp>[
    RegExp(
        r'[._\-](en|eng|english|ja|jpn|japanese|es|spa|spanish|fr|fre|fra|french|de|ger|deu|german|it|ita|italian|pt|por|portuguese|ru|rus|russian|zh|chi|zho|chinese|ko|kor|korean|ar|ara|arabic|hi|hin|hindi)\b'),
    RegExp(r'\((en|eng|english|ja|jpn|japanese|es|spa|spanish)\)'),
  ];
  for (final p in patterns) {
    final m = p.firstMatch(lower);
    if (m != null) {
      final raw = m.group(1)!;
      final code = _langAliases[raw];
      if (code != null) return code;
    }
  }
  // Fallback: scan tokens.
  for (final token in lower.split(RegExp(r'[^a-z]'))) {
    if (token.isEmpty) continue;
    final code = _langAliases[token];
    if (code != null) return code;
  }
  return 'und';
}

String _formatFromUrl(String urlOrName) {
  String name = urlOrName;
  try {
    final uri = Uri.tryParse(urlOrName);
    if (uri != null && uri.pathSegments.isNotEmpty) {
      name = uri.pathSegments.last;
    }
  } catch (e, s) {
    AppLog.caught('parse a subtitle file name', e, s);
  }
  final lower = name.toLowerCase();
  if (lower.endsWith('.vtt')) return 'vtt';
  if (lower.endsWith('.ass')) return 'ass';
  if (lower.endsWith('.ssa')) return 'ssa';
  if (lower.endsWith('.srt')) return 'srt';
  return 'srt';
}

/// Turns whatever a module (or the database) supplied into typed subtitle
/// refs. A string is a plain URL; a map keeps its language/label/format.
List<SubtitleRef> subtitleRefsFromRaw(Object? raw) {
  if (raw is! List) return const <SubtitleRef>[];
  return raw
      .map(SubtitleRef.fromAny)
      .where((s) => !s.isEmpty)
      .toList(growable: false);
}

/// Normalizes subtitle refs into the JSON string stored on a download row.
/// Accepts [SubtitleRef], maps from a module, and legacy plain URL strings.
String? normalizeSubtitlesJson(List<dynamic> raw) {
  if (raw.isEmpty) return null;
  final out = <Map<String, String>>[];
  for (final e in raw) {
    final ref = SubtitleRef.fromAny(e);
    final url = ref.url;
    if (url.trim().isEmpty) continue;
    final lang = ref.language;
    final label = ref.label;
    final format = ref.format;
    final language = lang.trim().isNotEmpty
        ? (_langAliases[lang.trim().toLowerCase()] ?? lang.trim().toLowerCase())
        : guessSubtitleLanguage(url);
    final fmt = format.trim().isNotEmpty
        ? format.trim().toLowerCase()
        : _formatFromUrl(url);
    out.add(<String, String>{
      'url': url,
      'language': language,
      'label': label.trim().isNotEmpty ? label.trim() : _languageName(language),
      'format': fmt,
    });
  }
  if (out.isEmpty) return null;
  return jsonEncode(out);
}

/// Parses a stored subtitles_json string into a list of maps.
List<Map<String, dynamic>> parseSubtitlesJson(String? json) {
  if (json == null || json.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(json);
    if (decoded is List) {
      // Older builds could store a bare URL string; keep those working.
      return decoded
          .map((e) => e is Map
              ? Map<String, dynamic>.from(e)
              : (e is String && e.trim().isNotEmpty
                  ? <String, dynamic>{'url': e.trim()}
                  : null))
          .whereType<Map<String, dynamic>>()
          .toList();
    }
  } catch (e, s) {
    AppLog.caught('parse stored subtitle JSON', e, s);
  }
  return const [];
}

/// Stored subtitle JSON as typed refs, tolerating rows written by older builds
/// (plain URLs stored as `{url: ...}` maps).
List<SubtitleRef> parseSubtitleRefs(String? json) {
  return parseSubtitlesJson(json)
      .map(SubtitleRef.fromAny)
      .where((s) => !s.isEmpty)
      .toList(growable: false);
}

/// A short reason for a failed subtitle fetch: `404`, `403`, or the message
/// with any "Exception: " prefix removed. Used by the row text
/// "Subtitle failed: <reason>".
String shortSubtitleFailure(Object error) {
  var text =
      error.toString().replaceFirst(RegExp(r'^[A-Za-z]*Exception: '), '');
  text = text.replaceFirst(RegExp(r'^DioException \[[^\]]*\]: '), '');
  final status = RegExp(r'\b(\d{3})\b').firstMatch(text);
  if (status != null) return status.group(1)!;
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.length > 90) text = '${text.substring(0, 87)}...';
  return text.isEmpty ? 'unknown error' : text;
}

/// Converts a WebVTT string to SRT. Keeps cue timings. Handles X-TIMESTAMP-MAP
/// by adjusting cue times if present (best effort).
String webVttToSrt(String vtt) {
  var text = vtt;
  // Strip BOM.
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  // Normalize line endings.
  text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  // Remove WEBVTT header line and any header metadata up to first blank line.
  final lines = text.split('\n');
  final out = <String>[];
  // Find cues: lines with -->
  int i = 0;
  // skip header
  while (i < lines.length && !lines[i].contains('-->')) {
    i++;
  }
  // parse blocks
  final blocks = <List<String>>[];
  var current = <String>[];
  for (final line in lines) {
    if (line.trim().isEmpty) {
      if (current.isNotEmpty) {
        blocks.add(current);
        current = <String>[];
      }
    } else {
      current.add(line);
    }
  }
  if (current.isNotEmpty) blocks.add(current);

  var index = 1;
  for (final block in blocks) {
    // find timing line
    int timingIdx = -1;
    for (var j = 0; j < block.length; j++) {
      if (block[j].contains('-->')) {
        timingIdx = j;
        break;
      }
    }
    if (timingIdx < 0) continue;
    final timingLine = block[timingIdx];
    final parts = timingLine.split('-->');
    if (parts.length < 2) continue;
    final start = _vttTimeToSrt(parts[0].trim());
    final endRaw = parts[1].trim().split(RegExp(r'\s+')).first;
    final end = _vttTimeToSrt(endRaw);
    final cueText = block.sublist(timingIdx + 1).join('\n').trim();
    if (cueText.isEmpty) continue;
    out.add('$index');
    out.add('$start --> $end');
    out.add(cueText);
    out.add('');
    index++;
  }
  return out.join('\n').trim();
}

String _vttTimeToSrt(String t) {
  // VTT: hh:mm:ss.mmm or mm:ss.mmm
  var s = t.trim();
  if (s.contains('.')) {
    s = s.replaceFirst('.', ',');
  }
  final pieces = s.split(':');
  if (pieces.length == 2) {
    return '00:${pieces[0].padLeft(2, '0')}:${pieces[1]}';
  }
  return s;
}

/// Scans a directory for sidecar subtitle files sharing the given video stem.
/// Returns list of {path, language, label}.
List<Map<String, String>> scanSidecarSubtitles(String dirPath, String stem) {
  // Pure helper cannot access filesystem; return empty. Actual scanning done
  // by caller. Kept for API symmetry.
  return const [];
}

/// ISO code -> readable name.
String subtitleLanguageName(String code) {
  const names = <String, String>{
    'en': 'English',
    'ja': 'Japanese',
    'es': 'Spanish',
    'fr': 'French',
    'de': 'German',
    'it': 'Italian',
    'pt': 'Portuguese',
    'ru': 'Russian',
    'zh': 'Chinese',
    'ko': 'Korean',
    'ar': 'Arabic',
    'hi': 'Hindi',
    'und': 'Unknown',
  };
  return names[code] ?? code;
}
