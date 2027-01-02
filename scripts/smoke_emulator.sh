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
  echo "::error title=Smoke::\`${BASH_COMMAND}\` failed with exit code $rc (line $LINENO)."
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
if [ ! -f "$APK" ]; then
  echo "::error::No release APK was produced at $APK."
  exit 1
fi
adb uninstall "$PACKAGE_ID" > /dev/null 2>&1 || true
if ! adb install -r "$APK" > install.log 2>&1; then
  echo '::error::The release APK did not install on the emulator.'
  tail -40 install.log
  exit 1
fi
tail -5 install.log

adb logcat -c || true
adb shell am start -W -n "$PACKAGE_ID/.MainActivity" > launch.log 2>&1 || true
cat launch.log
sleep 20

adb shell pidof "$PACKAGE_ID" > pid.txt || true
cat pid.txt
if [ ! -s pid.txt ]; then
  echo '::error::The release APK is not running 20 seconds after launch.'
  adb logcat -d | grep -A 30 'FATAL EXCEPTION\|AndroidRuntime' || true
  exit 1
fi

adb exec-out screencap -p > launch.png || true
adb logcat -d > logcat.txt || true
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
# Streamed to the job log as it runs, and capped, so a hang shows where it
# stopped instead of silently using up the whole job.
if timeout 900 flutter test integration_test/smoke_test.dart -r expanded -d emulator-5554 --no-pub --dart-define=VESPER_NO_SPLASH=true 2>&1 | tee smoke.log; then
  tail -20 smoke.log
  echo 'Smoke test passed.'
else
  TEST_RC=$?
  echo "::error::The integration smoke test failed with exit code $TEST_RC."
  while IFS= read -r line; do
    annotate "Smoke test" "$line"
  done < <(grep -E 'Expected|Actual|EXCEPTION|Exception|Error|error|failed|FAILED' smoke.log | tail -8)
  exit "$TEST_RC"
fi
