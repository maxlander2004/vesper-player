import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/free_space.dart';

void main() {
  const mb = 1024 * 1024;

  test('a file that fits with the floor free is allowed', () {
    expect(spaceShortfall(1000 * mb, 500 * mb), isNull);
  });

  test('a file that would leave less than the floor free is refused', () {
    final reason = spaceShortfall(500 * mb, 400 * mb);
    expect(reason, isNotNull);
    expect(reason, contains('Not enough free space'));
  });

  test('an unknown free space or size never blocks a download', () {
    expect(spaceShortfall(null, 500 * mb), isNull);
    expect(spaceShortfall(10 * mb, 0), isNull);
  });
}
