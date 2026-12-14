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

## Signing key

The published APK is currently signed with the key in `android_debug.keystore`.
That key is public: anyone can sign a file that Android accepts as an update
for this package id. It cannot be swapped without breaking updates for people
who already installed the app, because Android refuses a package whose signer
changed.

To move to a private key, add these repository secrets (Settings → Secrets and
variables → Actions):

| secret | value |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | the `.jks` file, base64 encoded (`base64 -w0 release.jks`) |
| `ANDROID_KEYSTORE_PASSWORD` | the keystore password |
| `ANDROID_KEY_ALIAS` | the key alias |
| `ANDROID_KEY_PASSWORD` | the key password |
| `ANDROID_SIGNING_FINGERPRINT` | the new certificate's SHA-256, lower case, no colons |

When the first four are set, the workflow signs with that key. When they are
absent, it keeps using the current key so existing installs keep updating.
The verification step compares the APK's signer with
`ANDROID_SIGNING_FINGERPRINT`, or with `docs/SIGNING_FINGERPRINT.txt` when the
secret is not set. A new key only works on a fresh install or a new app id.