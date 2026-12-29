import 'dart:io' show Platform;

/// Time-of-day bucket used by the splash screen.
enum SplashTimeOfDay { morning, afternoon, evening, night }

/// Seasonal / holiday event shown on the splash screen.
enum SplashEvent {
  none,
  newYear,
  valentine,
  easter,
  summer,
  halloween,
  christmas,
  autumn,
  // Country events (only when region matches).
  usIndependence,
  nigeriaIndependence,
  jamaicaIndependence,
  indiaIndependence,
}

class SplashContext {
  const SplashContext({
    required this.timeOfDay,
    required this.event,
    required this.greeting,
    required this.subtitle,
  });

  final SplashTimeOfDay timeOfDay;
  final SplashEvent event;
  final String greeting;
  final String subtitle;
}

SplashTimeOfDay splashTimeOfDay(DateTime now) {
  final h = now.hour;
  if (h >= 5 && h <= 11) return SplashTimeOfDay.morning;
  if (h >= 12 && h <= 16) return SplashTimeOfDay.afternoon;
  if (h >= 17 && h <= 20) return SplashTimeOfDay.evening;
  return SplashTimeOfDay.night;
}

/// Reads the phone region (country code) from the device locale. Returns null
/// when it cannot be determined, so only worldwide events are shown.
String? deviceCountryCode() {
  try {
    final locale = Platform.localeName; // e.g. en_US
    final parts = locale.split(RegExp(r'[_-]'));
    if (parts.length >= 2) {
      final code = parts.last.toUpperCase();
      if (code.length == 2) return code;
    }
  } catch (_) {}
  return null;
}

bool _inRange(DateTime d, int sm, int sd, int em, int ed) {
  // Handles ranges that may cross year boundary (sm > em).
  final a = sm * 100 + sd;
  final b = em * 100 + ed;
  final x = d.month * 100 + d.day;
  if (a <= b) return x >= a && x <= b;
  return x >= a || x <= b;
}

/// Resolves the splash event for a given date and country code.
SplashEvent resolveSplashEvent(DateTime now, String? countryCode) {
  // Worldwide events first (they win on date conflicts).
  if (_inRange(now, 12, 31, 1, 2)) return SplashEvent.newYear;
  if (_inRange(now, 2, 10, 2, 16)) return SplashEvent.valentine;
  if (_inRange(now, 3, 20, 4, 20)) {
    // Easter week greeting only, but event covers the whole spring range.
    return SplashEvent.easter;
  }
  if (_inRange(now, 6, 1, 8, 31)) return SplashEvent.summer;
  if (_inRange(now, 10, 24, 10, 31)) return SplashEvent.halloween;
  if (_inRange(now, 12, 1, 12, 31)) return SplashEvent.christmas;
  if (_inRange(now, 11, 1, 11, 30)) return SplashEvent.autumn;

  // Country events only when region matches and no worldwide event active.
  final code = (countryCode ?? '').toUpperCase();
  if (code == 'US' && now.month == 7 && now.day == 4) {
    return SplashEvent.usIndependence;
  }
  if (code == 'NG' && now.month == 10 && now.day == 1) {
    return SplashEvent.nigeriaIndependence;
  }
  if (code == 'JM' && now.month == 8 && now.day == 6) {
    return SplashEvent.jamaicaIndependence;
  }
  if (code == 'IN' && now.month == 8 && now.day == 15) {
    return SplashEvent.indiaIndependence;
  }
  return SplashEvent.none;
}

String splashGreeting(SplashTimeOfDay tod, SplashEvent event) {
  switch (event) {
    case SplashEvent.newYear:
      return 'Happy New Year';
    case SplashEvent.valentine:
      return 'Happy Valentine\u2019s Day';
    case SplashEvent.easter:
      // Easter week only; otherwise spring keeps time-of-day greeting.
      return 'Happy Easter';
    case SplashEvent.halloween:
      return 'Happy Halloween';
    case SplashEvent.usIndependence:
    case SplashEvent.nigeriaIndependence:
    case SplashEvent.jamaicaIndependence:
    case SplashEvent.indiaIndependence:
      return 'Happy Independence Day';
    default:
      break;
  }
  switch (tod) {
    case SplashTimeOfDay.morning:
      return 'Good morning';
    case SplashTimeOfDay.afternoon:
      return 'Good afternoon';
    case SplashTimeOfDay.evening:
      return 'Good evening';
    case SplashTimeOfDay.night:
      return 'Good night';
  }
}

String splashSubtitle(SplashTimeOfDay tod) {
  switch (tod) {
    case SplashTimeOfDay.morning:
      return 'Ready to play?';
    case SplashTimeOfDay.afternoon:
      return 'What are we watching today?';
    case SplashTimeOfDay.evening:
      return 'Ready to play?';
    case SplashTimeOfDay.night:
      return 'What are we watching today?';
  }
}

SplashContext resolveSplashContext(DateTime now, String? countryCode) {
  final tod = splashTimeOfDay(now);
  final event = resolveSplashEvent(now, countryCode);
  SplashEvent greetingEvent = event;
  if (event == SplashEvent.easter && !isEasterWeekIn(now)) {
    greetingEvent = SplashEvent.none;
  }
  return SplashContext(
    timeOfDay: tod,
    event: event,
    greeting: splashGreeting(tod, greetingEvent),
    subtitle: splashSubtitle(tod),
  );
}

bool isEasterWeekIn(DateTime now) {
  return (now.month == 3 && now.day >= 27) || (now.month == 4 && now.day <= 3);
}
