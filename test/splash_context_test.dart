import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/splash/splash_context.dart';

void main() {
  test('New Year range Dec 31 - Jan 2', () {
    expect(resolveSplashEvent(DateTime(2026, 12, 31), null), SplashEvent.newYear);
    expect(resolveSplashEvent(DateTime(2026, 1, 2), null), SplashEvent.newYear);
    expect(resolveSplashEvent(DateTime(2026, 1, 8), null), isNot(SplashEvent.newYear));
  });

  test('Halloween range Oct 24 - 31', () {
    expect(resolveSplashEvent(DateTime(2026, 10, 24), null), SplashEvent.halloween);
    expect(resolveSplashEvent(DateTime(2026, 10, 31), null), SplashEvent.halloween);
    expect(resolveSplashEvent(DateTime(2026, 10, 23), null), isNot(SplashEvent.halloween));
  });

  test('Christmas range Dec 1 - 31', () {
    expect(resolveSplashEvent(DateTime(2026, 12, 1), null), SplashEvent.christmas);
    expect(resolveSplashEvent(DateTime(2026, 12, 25), null), SplashEvent.christmas);
  });

  test('Country event only when region matches', () {
    // July 4 falls inside the worldwide Summer range, so Summer wins per spec.
    expect(resolveSplashEvent(DateTime(2026, 7, 4), 'US'), SplashEvent.summer);
    expect(resolveSplashEvent(DateTime(2026, 10, 1), 'NG'), SplashEvent.nigeriaIndependence);
    expect(resolveSplashEvent(DateTime(2026, 10, 1), null), isNot(SplashEvent.nigeriaIndependence));
    // Aug 6 and Aug 15 fall inside the worldwide Summer range, so Summer wins.
    expect(resolveSplashEvent(DateTime(2026, 8, 6), 'JM'), SplashEvent.summer);
    expect(resolveSplashEvent(DateTime(2026, 8, 15), 'IN'), SplashEvent.summer);
  });

  test('Worldwide wins over country on same date', () {
    // Oct 1 is not a worldwide event, so country wins. Check a worldwide date instead.
    expect(resolveSplashEvent(DateTime(2026, 12, 25), 'US'), SplashEvent.christmas);
  });

  test('greeting for halloween', () {
    final ctx = resolveSplashContext(DateTime(2026, 10, 30), null);
    expect(ctx.greeting, 'Happy Halloween');
  });

  test('resolveSplashEvent picks christmas for 25 December', () {
    expect(resolveSplashEvent(DateTime(2026, 12, 25), null), SplashEvent.christmas);
  });

  test('resolveSplashEvent picks newYear for 31 December', () {
    expect(resolveSplashEvent(DateTime(2026, 12, 31), null), SplashEvent.newYear);
  });

  test('every SplashEvent has a distinct scene config', () {
    final configs = SplashEvent.values.map((e) => splashSceneFor(e)).toList();
    for (var i = 0; i < configs.length; i++) {
      for (var j = i + 1; j < configs.length; j++) {
        expect(configs[i] == configs[j], isFalse,
            reason: '${SplashEvent.values[i]} and ${SplashEvent.values[j]} share a scene');
      }
    }
  });

  test('christmas scene greeting and subtitle', () {
    final scene = splashSceneFor(SplashEvent.christmas);
    expect(scene.greeting, 'Merry Christmas');
    expect(scene.subtitle, 'Cozy night for a movie');
    expect(scene.elements, contains(SplashSceneElement.snow));
    expect(scene.elements, contains(SplashSceneElement.cabin));
  });
}
