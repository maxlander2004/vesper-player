import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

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

/// Visual elements a splash scene may contain.
enum SplashSceneElement {
  dots,
  snow,
  pineTrees,
  cabin,
  star,
  lights,
  fireworks,
  confetti,
  hearts,
  glow,
  flowers,
  petals,
  sunrise,
  sun,
  waves,
  palmLeaves,
  pumpkins,
  ghost,
  bat,
  leaves,
  flag,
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

class SplashScene {
  const SplashScene({
    required this.background,
    required this.accent,
    required this.elements,
    required this.greeting,
    this.subtitle,
  });

  final List<Color> background;
  final Color accent;
  final List<SplashSceneElement> elements;
  final String greeting;
  final String? subtitle;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SplashScene) return false;
    if (background.length != other.background.length) return false;
    for (var i = 0; i < background.length; i++) {
      if (background[i] != other.background[i]) return false;
    }
    if (accent != other.accent) return false;
    if (elements.length != other.elements.length) return false;
    for (var i = 0; i < elements.length; i++) {
      if (elements[i] != other.elements[i]) return false;
    }
    if (greeting != other.greeting) return false;
    if (subtitle != other.subtitle) return false;
    return true;
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(background),
        accent,
        Object.hashAll(elements),
        greeting,
        subtitle,
      );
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
  if (_inRange(now, 12, 31, 1, 7)) return SplashEvent.newYear;
  if (_inRange(now, 2, 10, 2, 16)) return SplashEvent.valentine;
  if (_inRange(now, 3, 20, 4, 20)) {
    // Easter week greeting only, but event covers the whole spring range.
    return SplashEvent.easter;
  }
  if (_inRange(now, 6, 1, 8, 31)) return SplashEvent.summer;
  if (_inRange(now, 10, 24, 10, 31)) return SplashEvent.halloween;
  if (_inRange(now, 12, 1, 12, 26)) return SplashEvent.christmas;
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
    case SplashEvent.christmas:
      return 'Merry Christmas';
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

String splashSubtitle(SplashTimeOfDay tod, [SplashEvent event = SplashEvent.none]) {
  switch (event) {
    case SplashEvent.christmas:
      return 'Cozy night for a movie';
    case SplashEvent.newYear:
      return 'Cheers to a new year';
    case SplashEvent.valentine:
      return 'Love is in the air';
    case SplashEvent.easter:
      return 'Spring is in bloom';
    case SplashEvent.summer:
      return 'Sunny days ahead';
    case SplashEvent.halloween:
      return 'Spooky but friendly';
    case SplashEvent.autumn:
      return 'Crisp days, cozy nights';
    case SplashEvent.usIndependence:
    case SplashEvent.nigeriaIndependence:
    case SplashEvent.jamaicaIndependence:
    case SplashEvent.indiaIndependence:
      return 'Celebrating today';
    default:
      break;
  }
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
    subtitle: splashSubtitle(tod, event),
  );
}

bool isEasterWeekIn(DateTime now) {
  return (now.month == 3 && now.day >= 27) || (now.month == 4 && now.day <= 3);
}

// ---------------------------------------------------------------------------
// Scene config (colors, elements, greeting) per event.
// ---------------------------------------------------------------------------

SplashScene _sceneFor(
  SplashEvent event, {
  SplashTimeOfDay timeOfDay = SplashTimeOfDay.night,
}) {
  switch (event) {
    case SplashEvent.christmas:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
        accent: const Color(0xFFFFD700),
        elements: const [
          SplashSceneElement.snow,
          SplashSceneElement.pineTrees,
          SplashSceneElement.cabin,
          SplashSceneElement.star,
          SplashSceneElement.lights,
        ],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.newYear:
      return SplashScene(
        background: const [Color(0xFF050F14), Color(0xFF0A2229)],
        accent: const Color(0xFFFFD700),
        elements: const [
          SplashSceneElement.fireworks,
          SplashSceneElement.confetti,
        ],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.valentine:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF2B0D1F)],
        accent: const Color(0xFFFF6B9D),
        elements: const [
          SplashSceneElement.hearts,
          SplashSceneElement.glow,
        ],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.easter:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF1A2B36)],
        accent: const Color(0xFFFFB7C5),
        elements: const [
          SplashSceneElement.flowers,
          SplashSceneElement.petals,
          SplashSceneElement.sunrise,
        ],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.summer:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF0D3636)],
        accent: const Color(0xFF2EC4F1),
        elements: const [
          SplashSceneElement.sun,
          SplashSceneElement.waves,
          SplashSceneElement.palmLeaves,
        ],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.halloween:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF1A0D2E)],
        accent: const Color(0xFFFF8C42),
        elements: const [
          SplashSceneElement.pumpkins,
          SplashSceneElement.ghost,
          SplashSceneElement.bat,
        ],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.autumn:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF2B1A0D)],
        accent: const Color(0xFFFFB347),
        elements: const [
          SplashSceneElement.leaves,
        ],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.usIndependence:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
        accent: const Color(0xFF2EC4F1),
        elements: const [SplashSceneElement.flag],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.nigeriaIndependence:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
        accent: const Color(0xFF39D2A4),
        elements: const [SplashSceneElement.flag],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.jamaicaIndependence:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
        accent: const Color(0xFFFFD700),
        elements: const [SplashSceneElement.flag],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.indiaIndependence:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
        accent: const Color(0xFFFF9933),
        elements: const [SplashSceneElement.flag],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
    case SplashEvent.none:
      return SplashScene(
        background: const [Color(0xFF0A2229), Color(0xFF0D2B36)],
        accent: const Color(0xFF7FFFD4),
        elements: const [SplashSceneElement.dots],
        greeting: splashGreeting(timeOfDay, event),
        subtitle: splashSubtitle(timeOfDay, event),
      );
  }
}

SplashScene splashSceneFor(SplashEvent event, {SplashTimeOfDay? timeOfDay}) =>
    _sceneFor(event, timeOfDay: timeOfDay ?? SplashTimeOfDay.night);

// Aliases for compatibility with possible test names.
SplashScene splashScene(SplashEvent event, {SplashTimeOfDay? timeOfDay}) =>
    splashSceneFor(event, timeOfDay: timeOfDay);

SplashScene sceneForEvent(SplashEvent event, {SplashTimeOfDay? timeOfDay}) =>
    splashSceneFor(event, timeOfDay: timeOfDay);

SplashScene sceneConfigFor(SplashEvent event, {SplashTimeOfDay? timeOfDay}) =>
    splashSceneFor(event, timeOfDay: timeOfDay);

SplashScene splashSceneConfig(SplashEvent event, {SplashTimeOfDay? timeOfDay}) =>
    splashSceneFor(event, timeOfDay: timeOfDay);

SplashScene sceneFor(SplashEvent event, {SplashTimeOfDay? timeOfDay}) =>
    splashSceneFor(event, timeOfDay: timeOfDay);

typedef SplashSceneConfig = SplashScene;
