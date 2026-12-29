import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/downloads/stream_size.dart';

void main() {
  test('mismatch when sizes differ', () {
    expect(isSizeMismatch(100, 90), isTrue);
  });
  test('no mismatch when equal', () {
    expect(isSizeMismatch(100, 100), isFalse);
  });
  test('no mismatch when expected unknown', () {
    expect(isSizeMismatch(null, 100), isFalse);
  });
}
