# WhatMash — LAN Update Troubleshooting Guide (`v2.1.3+10`)

## Legacy `2.1.0+7` Replay Rejection (`Version replay/rollback rejected: 9 <= 9`)
- **Root cause:** In `2.1.0+7` (`chore/prepare-github-review`), `LanUpdateService.checkForUpdate()` persisted `lan_update_highest_verified_version_code = manifest.versionCode` immediately on manifest discovery (before download or install). Discovering `2.1.2+9` saved `9`, blocking later retries with `9 <= 9`.
- **Recovery:** Shipped forward-only rescue release **`2.1.3+10`** (`versionCode = 10 > 9`) signed with the same release certificate, Ed25519 key, and TLS pin. No app data clearing is required.
- **Permanent fix in `2.1.3+10`:**
  - `highestInstalledVersionCode` never advances until post-install package ID, exact `versionCode`, signing certificate, and DB integrity checks pass.
  - `pendingVersionCode` only authorizes retrying that exact version against legacy high-water marks (never against `highestInstalledVersionCode`).
  - `pendingInstallAttemptId`, `pendingInstallSessionId`, and `trustedSigningCertSha256` persist safely across process restarts; missing/stale event IDs and missing certs/versions fail closed.
  - `ApkInstallerManager.mapNativeStatusForApi(status, sdkInt)` and `PackageInstallerStatusMapper.fromNativeStatus(..., androidSdkInt: ...)` classify status `8` as `STATUS_FAILURE_TIMEOUT` **only** on Android API 34+, and as `STATUS_UNKNOWN_8` / `update_install_failed` on API `< 34`.

## What Was Numeric Rejection Code `8`?
On Android API 34+ (`targetSdk = 35`), **`PackageInstaller.STATUS_FAILURE_TIMEOUT = 8`**.
Previously:
- `UpdateInstallResultReceiver.kt` forwarded `PackageInstaller.EXTRA_STATUS` as `"status" to 8`.
- `LanUpdateService.handleUpdateEvent` converted it via `status.toString()`, placing raw `"8"` into semantic `errorCode` — colliding visually with `versionCode 8` (`2.1.1+8`).
- `ApkInstallerManager.kt` reused a fixed `PendingIntent` request code (`9101`) and returned a plain `Boolean` without per-session correlation.

### Fixed in `v2.1.2+9`
- **Kotlin (`ApkInstallerManager.kt`, `UpdateInstallResultReceiver.kt`, `MainActivity.kt`):**
  - Canonical app-sandbox path check before archive inspection and session write.
  - Typed launch result (`launched`, `sessionId`, `attemptId`, `errorCode`, `nativeStatusCode`, `nativeStatusName`, `nativeStatusMessage`, `phase`).
  - Unique per-session `PendingIntent` identity (`requestCode`, `action`, `data` URI) and unique notification request code.
  - Real `PackageInstaller.STATUS_*` mapping with `Build.VERSION_CODES.UPSIDE_DOWN_CAKE` guard for `STATUS_FAILURE_TIMEOUT = 8`.
  - Bounded FIFO event buffer (max 20) in `MainActivity` across activity/engine recreation (cleared on `cleanUpFlutterEngine`).
- **Dart (`lan_update_service.dart`, `manifest_verifier.dart`, `developer_updates_screen.dart`):**
  - Fail-closed `_isStaleInstallEvent()` requiring matching `attemptId` & `sessionId` while active and rejecting late events when no install attempt is active.
  - Configurable bounded installer timeout timer (`3 min` default) mapping cleanly to `update_install_timeout` (`nativeStatusCode: 8`, `retryable: true`).
  - `authorizedPendingVersionCode` allows retrying an unfinished pending update without weakening anti-downgrade or replay protection.
  - `DiagnosticErrorCard` shows AR/TR explanation, retry button when safe, and expandable technical details.

## Common Update Errors & Recovery
- **`update_install_timeout` (Native `8` — `STATUS_FAILURE_TIMEOUT`):** User confirmation or Android package scan timed out. Keep the downloaded APK and tap **Retry**; confirm the Android prompt promptly while keeping the app open.
- **`update_install_user_cancelled` (Native `3` — `STATUS_FAILURE_ABORTED`):** Installation dismissed. Tap **Retry** whenever ready.
- **`update_install_storage_failure` (Native `6` — `STATUS_FAILURE_STORAGE`):** Free device storage and retry.
- **`update_install_conflict` (Native `5` — `STATUS_FAILURE_CONFLICT`):** Package conflict (e.g., different signing certificate on the installed APK). Never uninstall blindly — export an encrypted backup first.
- **`update_tls_pin_failed`:** Re-check the TLS SHA-256 pin printed by `scripts/lan-update-server/server.mjs` (`0e577c4f035c7cf5e24546fc0c501497ecca245d5eb3476989f3e7f991a494b6`).
- **`update_post_install_version_mismatch`:** Installer reported success but the installed `versionCode` did not advance to the expected build. `highestInstalledVersionCode` is NOT advanced, so the update remains retryable.

## Physical-Device Verification Status
- **BLOCKED:** No Android device or emulator was attached to this workstation (`adb devices -l` empty; `emulator` not installed). Re-test live `PackageInstaller` timeout/retry on physical hardware when connected.
