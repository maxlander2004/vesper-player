import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/orientation_policy.dart';

void main() {
  test('auto-rotate off locks to the current landscape side', () {
    expect(
      preferredOrientationsForPlayer(
        currentSide: DeviceSide.landscapeLeft,
        autoRotate: false,
      ),
      <DeviceOrientation>[DeviceOrientation.landscapeLeft],
    );
    expect(
      preferredOrientationsForPlayer(
        currentSide: DeviceSide.landscapeRight,
        autoRotate: false,
      ),
      <DeviceOrientation>[DeviceOrientation.landscapeRight],
    );
  });

  test('auto-rotate off defaults to landscapeLeft from portrait', () {
    expect(
      preferredOrientationsForPlayer(
        currentSide: DeviceSide.portraitUp,
        autoRotate: false,
      ),
      <DeviceOrientation>[DeviceOrientation.landscapeLeft],
    );
  });

  test('auto-rotate on allows portrait but locks landscape side', () {
    expect(
      preferredOrientationsForPlayer(
        currentSide: DeviceSide.landscapeRight,
        autoRotate: true,
      ),
      <DeviceOrientation>[
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeRight,
      ],
    );
  });

  test('deviceSideFromString parses known values', () {
    expect(deviceSideFromString('landscapeRight'), DeviceSide.landscapeRight);
    expect(deviceSideFromString('nope'), DeviceSide.portraitUp);
  });
}