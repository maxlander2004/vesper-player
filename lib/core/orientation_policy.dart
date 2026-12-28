import 'package:flutter/services.dart';

/// Method channel used to read the device's current side and to restore
/// portrait-follows-auto-rotate on Home. The native side lives in MainActivity.
const MethodChannel _orientationChannel = MethodChannel('vesper/orientation');

Future<DeviceSide> readCurrentDeviceSide() async {
  try {
    final value = await _orientationChannel.invokeMethod<String>('currentSide');
    return deviceSideFromString(value);
  } on Object {
    return DeviceSide.portraitUp;
  }
}

Future<void> setHomePortraitAuto() async {
  try {
    await _orientationChannel.invokeMethod<void>('setPortraitAuto');
  } on Object {
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
  }
}

Future<void> lockCurrentOrientation() async {
  try {
    await _orientationChannel.invokeMethod<void>('lockCurrent');
  } on Object {
    // Best effort: keep whatever is already set.
  }
}

/// Which physical way the device is currently held. Used by the player to
/// pick a single landscape side and stay on it.
enum DeviceSide { portraitUp, portraitDown, landscapeLeft, landscapeRight }

/// Pure decision: which orientations the player may use.
///
/// * With auto-rotate OFF the player never turns the phone's own rotation
///   on: it locks to the single landscape side the phone is in at open time
///   (defaulting to [DeviceOrientation.landscapeLeft] when the phone is not
///   in landscape).
/// * With auto-rotate ON portrait (both ways) is allowed, but landscape is
///   still locked to that one side so the picture never flips to the
///   opposite side.
List<DeviceOrientation> preferredOrientationsForPlayer({
  required DeviceSide currentSide,
  required bool autoRotate,
}) {
  final DeviceOrientation chosenLandscape;
  switch (currentSide) {
    case DeviceSide.landscapeLeft:
      chosenLandscape = DeviceOrientation.landscapeLeft;
      break;
    case DeviceSide.landscapeRight:
      chosenLandscape = DeviceOrientation.landscapeRight;
      break;
    case DeviceSide.portraitUp:
    case DeviceSide.portraitDown:
      chosenLandscape = DeviceOrientation.landscapeLeft;
      break;
  }
  if (!autoRotate) {
    return <DeviceOrientation>[chosenLandscape];
  }
  return <DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
    chosenLandscape,
  ];
}

DeviceSide deviceSideFromString(String? value) {
  switch (value) {
    case 'portraitDown':
      return DeviceSide.portraitDown;
    case 'landscapeLeft':
      return DeviceSide.landscapeLeft;
    case 'landscapeRight':
      return DeviceSide.landscapeRight;
    case 'portraitUp':
    default:
      return DeviceSide.portraitUp;
  }
}