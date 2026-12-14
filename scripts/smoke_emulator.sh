#!/usr/bin/env bash
# Runs on the emulator started by reactivecircus/android-emulator-runner.
#
# That action splits its `script` input into single lines and runs each line
# with `sh -c`, so a multi-line if/fi there breaks with exit code 2. The whole
# run lives here instead, and the workflow only calls this file.
set -euo pipefail

PACKAGE_ID="${PACKAGE_ID:-com.synthetiq.vesper_player}"
BUILD_NUMBER=$((10000 + ${GITHUB_RUN_NUMBER:-0}))

annotate() {
  local title="$1" line="$2"
  echo "::error title=${title}::$(printf '%.900s' "$line")"
}

on_error() {
  local rc=$?
  echo "::error::The smoke run stopped with exit code $rc."
  exit "$rc"
}
trap on_error ERR

# The release APK is checked first so a failing behavioural test cannot hide
# whether the artifact users install even launches.
echo "=== release APK ==="
if ! flutter build apk --release --build-number="$BUILD_NUMBER" > release-build.log 2>&1; then
  echo '::error::The release APK failed to build.'
  tail -80 release-build.log
  while IFS= read -r line; do
    annotate Gradle "$line"
  done < <(grep -E 'error|Error|FAILURE|failed|Caused by|What went wrong|Exception' release-build.log | tail -6)
  exit 1
fi
tail -20 release-build.log

APK="build/app/outputs/flutter-apk/app-release.apk"
test -f "$APK"
adb uninstall "$PACKAGE_ID" || true
adb install -r "$APK"

adb logcat -c
adb shell am start -W -n "$PACKAGE_ID/.MainActivity" > launch.log 2>&1 || true
cat launch.log
sleep 20

adb shell pidof "$PACKAGE_ID" > pid.txt || true
cat pid.txt
test -s pid.txt

adb exec-out screencap -p > launch.png
adb logcat -d > logcat.txt
if grep -q "FATAL EXCEPTION" logcat.txt; then
  echo "::error::The release APK crashed on launch; see logcat.txt."
  grep -A 30 "FATAL EXCEPTION" logcat.txt || true
  exit 1
fi
echo "Release APK launched and stayed up."

# flutter test installs its own debug build, which uses a different signer than
# the release APK above.
adb uninstall "$PACKAGE_ID" || true
echo "=== integration test on $(adb devices | sed -n 2p) ==="
set +e
flutter test integration_test/smoke_test.dart -d emulator-5554 --no-pub > smoke.log 2>&1
TEST_RC=$?
set -e
tail -60 smoke.log
if [ "$TEST_RC" -ne 0 ]; then
  echo '::error::The integration smoke test failed.'
  while IFS= read -r line; do
    annotate "Smoke test" "$line"
  done < <(grep -E 'EXCEPTION|Exception|failed|Error' smoke.log | tail -6)
  exit "$TEST_RC"
fi
echo "Smoke test passed."
