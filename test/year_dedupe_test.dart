import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/media_helpers.dart';

void main() {
  test('appends year when missing', () {
    expect(titleWithYear('Avengers: Doomsday', 2026), 'Avengers: Doomsday (2026)');
  });

  test('does not double year when already present', () {
    expect(titleWithYear('Avengers: Doomsday (2026)', 2026),
        'Avengers: Doomsday (2026)');
  });

  test('returns title unchanged when year is null', () {
    expect(titleWithYear('Avatar', null), 'Avatar');
  });

  test('titleAlreadyHasYear', () {
    expect(titleAlreadyHasYear('Avatar (2009)', 2009), isTrue);
    expect(titleAlreadyHasYear('Avatar', 2009), isFalse);
  });
}
