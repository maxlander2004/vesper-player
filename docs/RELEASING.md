# Releasing

Push to `main` = release. Nothing else to do.

Every push to `main` (except docs-only or `check.json` commits) triggers
`.github/workflows/android-release.yml`, which:

1. Builds the release APK with an auto-incremented version (highest `v*`
   tag + patch bump, or pubspec's base if higher; a manual `v*` tag push
   still wins).
2. Verifies package id, signer fingerprint, and monotonically increasing
   versionCode.
3. Creates the `v<version>` tag and GitHub Release, attaches
   `app-release.apk` + `SHA256SUMS`.
4. Refreshes `check.json` so the in-app updater sees the new build.

A docs-only commit (`**.md`, `docs/**`) or a `check.json` change does not
trigger a build. `android-smoke.yml` stays separate and never blocks
publishing.