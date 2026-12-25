# WhatMash — Phase 5C Security & Privacy Audit

- **Audit Date:** 2026-12-25
- **Scope:** repository root (Dart `lib/`, Kotlin `android/app/src/main/kotlin/`, `AndroidManifest.xml`, Android XML configs, `android/app/build.gradle.kts`, `pubspec.yaml`, `.gitignore`, and Node LAN update server scripts in `scripts/`)
- **App Version:** `2.1.1+8` (`com.whatmash.app`, `minSdk = 24`, `targetSdk = 35`, `compileSdk = 36`, Drift schema `v6` / 36 tables)
- **Phase 1 Remediation Update (`2026-12-25`):** Findings **H-1** (bounded XLSX/PDF/CSV extraction + sequential picker), **M-2 (safety snapshot)** (AES-256-GCM atomic `whatmash_pre_restore_safety.whatmash.enc`), and **I-1** (retryable `highestInstalledVersionCode` update state) were remediated and verified in `v2.1.1+8`. Remaining open items: Hardware Keystore wrapping for `SharedPreferences` local recovery keys (`M-2` key storage), removal of optional `--http` mode (`M-4`), receipt magic-byte inspection (`M-5`), and App Lock PIN backoff (`M-6`).
- **Mode:** Read-only, evidence-based static code audit. **No Dart, Kotlin, XML, or JS production files were modified.** No secret/keystore/private-key file contents were read or printed.

---

## Executive Summary

WhatMash demonstrates strong offline-first architecture, solid Android manifest hardening, verified Ed25519 + TLS-pinned LAN update verification, clean backup cryptography (AES-256-GCM + PBKDF2-HMAC-SHA256), and strict opt-in privacy controls for bank SMS/notification monitoring.

The primary real security gaps identified are **unbounded decompression / missing file-size limits in statement parsers (XLSX/PDF/CSV)**, **unbounded PBKDF2 iteration count during untrusted backup decryption**, **plaintext storage of the pre-restore safety snapshot and pre-update backup key inside app-private storage**, and **cleartext HTTP fallback support in the LAN update path (which bypasses Android's `network_security_config.xml` when using `dart:io` `HttpClient`)**.

| Severity | Count | Summary |
| :--- | :---: | :--- |
| **Critical** | **0** | None found |
| **High** | **1** | H-1: Unbounded ZIP/zlib decompression & missing file-size limits in statement parsers (OOM/DoS) |
| **Medium** | **6** | M-1: Unbounded PBKDF2 iterations on backup import; M-2: Plaintext pre-restore safety snapshot & `SharedPreferences` pre-update backup key; M-3: Backup `_validateSafeRelativePath` & `_restoreAttachments` edge cases; M-4: Optional cleartext HTTP mode in LAN update server/client; M-5: Missing receipt magic-byte check & `ApkInstallerManager` sandbox path check; M-6: App Lock PIN lacks failed-attempt rate limiting / backoff |
| **Low** | **4** | L-1: Exported widget custom refresh broadcast action; L-2: `MonitoringStorage` substring SMS sender match & non-TR IBAN regex discrepancy; L-3: Minimum backup password length (6 chars); L-4: Uncleaned temp file in `exportToTempFileAndShare` |
| **Informational** | **2** | I-1: `highestVerifiedVersionCode` persisted prior to APK install completion; I-2: Workspace is not a git repo (historical secret-tracking check N/A) |

---

## 1. Honest Encryption & Data-at-Rest Disclosure

This section accurately reflects what the source code actually does (no overstated claims):

| Data Store / Artifact | Mechanism | Encrypted Individually at Rest? | Evidence |
| :--- | :--- | :---: | :--- |
| **SQLite database (`whatmash.db`)** | Standard Drift `NativeDatabase.createInBackground(file)` in app-private `getApplicationDocumentsDirectory()`. **No SQLCipher** is present in `pubspec.yaml` or `app_database.dart`. | **NO** (relies on Android OS app-private sandbox + device FBE) | [`lib/data/database/app_database.dart:356-362`](../lib/data/database/app_database.dart#L356-L362), [`pubspec.yaml:18-19`](../pubspec.yaml#L18-L19) |
| **Receipt binaries & thumbnails (`<baseDir>/receipts/`)** | Stored as raw files inside app-private documents directory; code explicitly declares `static const bool filesEncryptedAtRest = false;`. | **NO** (relies on Android OS app-private sandbox + device FBE) | [`lib/services/receipt_service.dart:33-47`](../lib/services/receipt_service.dart#L33-L47) |
| **Pre-restore safety snapshot (`whatmash_pre_restore_safety.json`)** | Written as plaintext JSON (including base64 attachments) when restoring via UI, even if restoring an encrypted backup. | **NO** (relies on Android OS app-private sandbox) | [`lib/services/backup_service.dart:534-539`](../lib/services/backup_service.dart#L534-L539), [`lib/ui/screens/settings/backup_restore_screen.dart:182-191`](../lib/ui/screens/settings/backup_restore_screen.dart#L182-L191) |
| **Android `SharedPreferences` (monitoring queue, widget snapshot, app-lock hash, pre-update backup key)** | Standard `MODE_PRIVATE` `SharedPreferences` (not `EncryptedSharedPreferences`). Note: App Lock stores salted PBKDF2-HMAC-SHA256 hash (50,000 iterations), never raw PIN. | **NO** (relies on Android OS app-private sandbox) | [`MonitoringStorage.kt:61-62`](../android/app/src/main/kotlin/com/whatmash/app/MonitoringStorage.kt#L61-L62), [`WidgetSnapshotStorage.kt:47-48`](../android/app/src/main/kotlin/com/whatmash/app/WidgetSnapshotStorage.kt#L47-L48), [`lib/services/app_lock_service.dart:26-64`](../lib/services/app_lock_service.dart#L26-L64), [`lib/services/lan_update_service.dart:1180-1192`](../lib/services/lan_update_service.dart#L1180-L1192) |
| **User-controlled encrypted backups (`whatmash_backup_encrypted_v1`)** | **AES-256-GCM** (`AesGcm.with256bits()`), random 16-byte salt, random 12-byte nonce (`Random.secure()`), **PBKDF2-HMAC-SHA256 (100,000 iterations)**, authenticated GCM tag (`SecretBoxAuthenticationError` on tamper/wrong password), inner SHA-256 payload checksum, and per-attachment SHA-256 verification. | **YES** (authenticated encryption) | [`lib/services/backup_service.dart:43-46`](../lib/services/backup_service.dart#L43-L46), [`179-199`](../lib/services/backup_service.dart#L179-L199), [`266-321`](../lib/services/backup_service.dart#L266-L321), [`444-500`](../lib/services/backup_service.dart#L444-L500), [`2870-2909`](../lib/services/backup_service.dart#L2870-L2909) |
| **Pre-update automated backups (`pre_update_*.whatmash.enc`)** | Encrypted via `BackupService.exportToJsonString(password: backupKey)` using AES-256-GCM + PBKDF2-HMAC-SHA256 (100,000 iterations) and verified via `validateAndDecodeBackup`. **Caveat:** the auto-generated 256-bit key is persisted in plaintext `SharedPreferences` (see M-2). | **YES** (file encrypted; key co-located in sandbox prefs) | [`lib/services/lan_update_service.dart:1134-1192`](../lib/services/lan_update_service.dart#L1134-L1192) |

---

## 2. Detailed Findings & Recommended Fixes

### [HIGH] H-1 — Unbounded Decompression & Missing Input Size Limits in Statement Parsers (DoS / OOM)
- **Locations:**
  - [`lib/core/statements/generic_excel_statement_parser.dart:70-118`](../lib/core/statements/generic_excel_statement_parser.dart#L70-L118), [`267`](../lib/core/statements/generic_excel_statement_parser.dart#L267), [`297`](../lib/core/statements/generic_excel_statement_parser.dart#L297), [`319`](../lib/core/statements/generic_excel_statement_parser.dart#L319), [`358`](../lib/core/statements/generic_excel_statement_parser.dart#L358)
  - [`lib/core/statements/pdf_statement_parser.dart:142-240`](../lib/core/statements/pdf_statement_parser.dart#L142-L240)
  - [`lib/core/statements/generic_csv_statement_parser.dart:48-60`](../lib/core/statements/generic_csv_statement_parser.dart#L48-L60)
  - [`lib/ui/screens/statements/statement_import_wizard_screen.dart:115-140`](../lib/ui/screens/statements/statement_import_wizard_screen.dart#L115-L140)
  - [`lib/services/statements/statement_import_service.dart:249-290`](../lib/services/statements/statement_import_service.dart#L249-L290)
- **Evidence:**
  1. **XLSX:** `ZipDecoder().decodeBytes(bytes, verify: false)` and `entry.readBytes()` have **no** compressed input cap, **no** entry count cap, **no** max uncompressed byte cap, and **no** compression-ratio (zip bomb) guard. `XmlDocument.parse(...)` parses extracted XML without size limits. (Dart `package:xml` does not resolve external entities by default, so classic XXE is not triggered, but memory exhaustion from oversized XML or zip bombs is unguarded.)
  2. **PDF:** `_tryFlateDecode` invokes `zlib.decode(data)` and `ZLibCodec(raw: true).decode(data)` with **no** output byte limit, stream count limit, or decompression ratio cap (classic zlib bomb OOM vector). `_extractLinesFromPdf` and `_parseContentStreamText` run synchronously with no fragment count cap.
  3. **CSV:** `parse(...)` accepts arbitrary-sized `bytes` with no byte limit or row count limit.
  4. **Caller/Picker:** `FilePicker.platform.pickFiles(..., withData: true)` and `stageFileBytes(...)` load the entire statement into RAM without checking file length first.
- **Recommended Fix:**
  - Enforce a strict compressed/raw file size cap (e.g., 15 MB) in both the file picker/service (`stageFileBytes`) and individual parsers.
  - For XLSX: inspect ZIP entry count (e.g., `<= 256`), reject unreasonable compression ratios (e.g., `> 100:1`), track cumulative decompressed bytes (e.g., `<= 50 MB`), and cap XML part size and row count before calling `XmlDocument.parse`.
  - For PDF: cap total streams inspected, use chunked/bounded zlib decompression that aborts immediately past a per-stream and cumulative output cap (e.g., 10 MB/stream, 30 MB total), and cap extracted text fragments/lines.
  - For CSV: enforce max byte size and max row count (e.g., 50,000 rows).

### [MEDIUM] M-1 — Unbounded PBKDF2 Iteration Count & Input Size on Encrypted Backup Import (CPU/RAM DoS)
- **Location:** [`lib/services/backup_service.dart:213-229`](../lib/services/backup_service.dart#L213-L229), [`276-298`](../lib/services/backup_service.dart#L276-L298)
- **Evidence:** On decrypt, `iterations` from the untrusted JSON envelope is checked only for `iterations == null || iterations <= 0`. A malicious backup file specifying a huge `iterations` value (e.g., `2_000_000_000`) can stall the isolate indefinitely. Likewise, `pickBackupFileContent()` loads files via `withData: true` without an overall size cap before `jsonDecode`.
- **Recommended Fix:** Enforce a strict allowed range on `iterations` (e.g., `10_000 <= iterations <= 1_000_000`) and enforce a maximum raw backup file size before loading into memory and decoding JSON.

### [MEDIUM] M-2 — Plaintext Pre-Restore Safety Snapshot & `SharedPreferences` Storage of Pre-Update Backup Key
- **Locations:**
  - [`lib/services/backup_service.dart:534-539`](../lib/services/backup_service.dart#L534-L539)
  - [`lib/ui/screens/settings/backup_restore_screen.dart:182-191`](../lib/ui/screens/settings/backup_restore_screen.dart#L182-L191)
  - [`lib/services/lan_update_service.dart:1180-1192`](../lib/services/lan_update_service.dart#L1180-L1192)
- **Evidence:**
  - `whatmash_pre_restore_safety.json` is written as unencrypted plaintext JSON inside `getApplicationDocumentsDirectory()` even when restoring an encrypted backup, and persists until replaced.
  - `_getOrCreatePreUpdateBackupKey()` stores the 256-bit random passphrase for `pre_update_*.whatmash.enc` in plaintext `SharedPreferences` (`lan_update_pre_update_backup_key`) inside the same app sandbox as the encrypted files. On a rooted device or full app-sandbox extraction, the key sits beside the backups.
- **Recommended Fix:**
  - Encrypt `whatmash_pre_restore_safety.json` (or prompt the user to delete it after confirming the restore succeeded) and protect `_prefPreUpdateBackupKey` using Android Keystore-backed storage (e.g., `EncryptedSharedPreferences` / Keystore AES-GCM key-wrapping via a Kotlin MethodChannel).

### [MEDIUM] M-3 — Backup `_validateSafeRelativePath` & `_restoreAttachments` Hardening Gaps
- **Locations:** [`lib/services/backup_service.dart:483-489`](../lib/services/backup_service.dart#L483-L489), [`661-666`](../lib/services/backup_service.dart#L661-L666), [`2138-2149`](../lib/services/backup_service.dart#L2138-L2149), [`2200-2223`](../lib/services/backup_service.dart#L2200-L2223)
- **Evidence:**
  - `_validateSafeRelativePath` checks empty, leading `/`, `..`, and `:`, but does not explicitly reject null bytes (`\x00`), control characters, or `.` segments (contrast with `ReceiptService._resolveSafePath` at [`receipt_service.dart:578-608`](../lib/services/receipt_service.dart#L578-L608)).
  - `_restoreAttachments` validates containment with lexical `p.normalize(target.absolute.path)` rather than resolving symlinks on existing parent/target paths before writing.
  - `_restoreAttachments` executes *after* the SQLite restore transaction commits (lines 661–666); if writing an attachment fails mid-way, DB rows remain committed with missing files.
  - The 50 MB total attachment cap is checked *after* `base64Decode(bytesB64)` for each entry rather than pre-checking encoded length first.
- **Recommended Fix:** Reuse strict segment/null-byte/symlink validation matching `ReceiptService`, pre-check base64 string length before decoding (e.g., `(len * 3) ~/ 4`), and consider staging attachment writes before DB commit (or cleaning up / surfacing partial-restore status explicitly).

### [MEDIUM] M-4 — Optional Cleartext HTTP Mode in LAN Update Server & Client
- **Locations:**
  - [`scripts/lan-update-server/server.mjs:41`](../scripts/lan-update-server/server.mjs#L41), [`61`](../scripts/lan-update-server/server.mjs#L61), [`240`](../scripts/lan-update-server/server.mjs#L240)
  - [`lib/core/updates/update_models.dart:155-165`](../lib/core/updates/update_models.dart#L155-L165), [`588-615`](../lib/core/updates/update_models.dart#L588-L615)
  - [`lib/services/lan_update_service.dart:338-350`](../lib/services/lan_update_service.dart#L338-L350)
- **Evidence:** HTTPS with TLS 1.2+ and SHA-256 certificate pinning is the default. However, `--http` is still supported on the server, and the client accepts `protocol: 'http'` from manual entry or mDNS TXT records. **Important nuance:** Android's `network_security_config.xml` (`cleartextTrafficPermitted="false"`) blocks OS-level Java/WebView cleartext HTTP, **but Dart's `dart:io` `HttpClient` does not enforce `network_security_config.xml` on Android.** Because Ed25519 manifest signing, SHA-256 digest matching, and APK signing-certificate checks remain mandatory even over HTTP, unsigned code execution is prevented — but LAN observers can observe update traffic metadata and perform MITM downgrade/availability disruption on `--http`.
- **Recommended Fix:** Reject `http://` in production builds (restrict to `_allowLoopbackForTesting` only) or require an explicit user confirmation warning when manually enabling HTTP.

### [MEDIUM] M-5 — Missing Receipt Magic-Byte Inspection & Missing Sandbox Path Check in `ApkInstallerManager`
- **Locations:**
  - [`lib/services/receipt_service.dart:109-111`](../lib/services/receipt_service.dart#L109-L111), [`160-162`](../lib/services/receipt_service.dart#L160-L162), [`639-655`](../lib/services/receipt_service.dart#L639-L655)
  - [`android/app/src/main/kotlin/com/whatmash/app/ApkInstallerManager.kt:42-60`](../android/app/src/main/kotlin/com/whatmash/app/ApkInstallerManager.kt#L42-L60), [`157-168`](../android/app/src/main/kotlin/com/whatmash/app/ApkInstallerManager.kt#L157-L168)
- **Evidence:**
  - `ReceiptService` validates extensions against `{'jpg', 'jpeg', 'png', 'webp', 'pdf'}` and maps MIME types from the extension without inspecting file header magic bytes. (Risk is limited because files stay in app-private storage under generated random stems and decoders fail safely on malformed images.)
  - `ApkInstallerManager.verifyApkArchive` and `installApkWithPackageInstaller` accept `apkPath` over the in-process MethodChannel without verifying canonical containment inside app-private storage (unlike `MainActivity.generateThumbnailInternal`). APK signature matching still prevents installing foreign APKs.
- **Recommended Fix:** Verify header magic bytes (JPEG `FF D8 FF`, PNG `89 50 4E 47`, WebP `RIFF....WEBP`, PDF `%PDF-`) in `ReceiptService.attachFromBytes`, and add an `isInsideAppSandbox(apkFile)` canonical check in `ApkInstallerManager` for defense-in-depth parity with `MainActivity`.

### [MEDIUM] M-6 — App Lock PIN Lacks Failed-Attempt Rate Limiting / Exponential Backoff
- **Location:** [`lib/services/app_lock_service.dart:66-92`](../lib/services/app_lock_service.dart#L66-L92)
- **Evidence:** `AppLockService.verifyPin` properly uses salted PBKDF2-HMAC-SHA256 (50,000 iterations) and constant-time comparison, and rejects non-4..6-digit input. However, there is **no** failed-attempt counter, cooldown timer, or lockout window persisted across attempts.
- **Recommended Fix:** Track failed attempts and enforce exponential backoff (e.g., 5 consecutive failures → 30 s cooldown, doubling up to a cap) inside `AppLockService`.

### [LOW] L-1 — Exported Widget Receiver Accepts Unprotected Custom Refresh Action
- **Location:** [`android/app/src/main/AndroidManifest.xml:79-93`](../android/app/src/main/AndroidManifest.xml#L79-L93)
- **Evidence:** `WhatMashSummaryWidgetProvider` must be `exported="true"` for system `APPWIDGET_UPDATE`, and also lists `com.whatmash.app.ACTION_WIDGET_REFRESH` in its intent-filter without a sender permission. Any local app could broadcast that action to trigger a harmless, read-only widget redraw.
- **Recommended Fix:** Optional — remove `ACTION_WIDGET_REFRESH` from the exported manifest `<intent-filter>` so only the widget's explicit internal `PendingIntent` triggers it (verify behavior across OEM launchers).

### [LOW] L-2 — `MonitoringStorage` Substring Sender Match & Non-TR IBAN Regex Gap
- **Locations:**
  - [`android/app/src/main/kotlin/com/whatmash/app/MonitoringStorage.kt:101-110`](../android/app/src/main/kotlin/com/whatmash/app/MonitoringStorage.kt#L101-L110)
  - [`lib/core/parsers/bank_message_parser.dart:53-55`](../lib/core/parsers/bank_message_parser.dart#L53-L55)
- **Evidence:**
  - `isSmsSenderAllowed` checks `normalizedSender.contains(entry)`. If a user creates a very short custom allowlist rule (e.g., 2–3 chars), unrelated SMS senders containing that substring could match.
  - `BankMessageParser._ibanRegex` only matches Turkish `TR` IBANs (whereas Kotlin `MonitoringStorage.kt:40-47` masks both Turkish and generic IBANs).
- **Recommended Fix:** Enforce a minimum length (e.g., `>= 4` chars) or exact/word-boundary matching on SMS sender allowlist rules, and mirror `genericIbanRegex` in `BankMessageParser`.

### [LOW] L-3 — Backup Password Minimum Length (6 Characters)
- **Location:** [`lib/services/backup_service.dart:151-156`](../lib/services/backup_service.dart#L151-L156)
- **Evidence:** Encrypted exports accept passwords as short as 6 characters. Even with 100,000 PBKDF2-HMAC-SHA256 iterations, short passwords are weak against offline cracking if an exported backup leaves the device.
- **Recommended Fix:** Raise the minimum password length for *new* exports to 10–12 characters (keeping backward compatibility for decrypting older 6+ char backups) and show a password-strength indicator in the export dialog.

### [LOW] L-4 — Temporary Backup File Not Cleaned After Share Sheet Returns
- **Location:** [`lib/services/backup_service.dart:202-221`](../lib/services/backup_service.dart#L202-L221)
- **Evidence:** `exportToTempFileAndShare` writes `whatmash_backup_<ts>.json` (potentially plaintext if user chose unencrypted export) into `getTemporaryDirectory()` and never schedules deletion after sharing completes.
- **Recommended Fix:** Clean up stale `whatmash_backup_*` temp files on app startup or after a short grace window (remembering Android share targets read the URI asynchronously).

### [INFO] I-1 — `highestVerifiedVersionCode` Updated Prior to Download/Install Completion
- **Location:** [`lib/services/lan_update_service.dart:632-640`](../lib/services/lan_update_service.dart#L632-L640)
- **Evidence:** Persisting `highestVerifiedVersionCode` right after Ed25519 manifest verification strongly blocks replay/rollback attacks. Operationally, if a developer aborts after checking version `N` without installing, re-serving version `N` will return `replay_rejected` until `N+1` is published.

### [INFO] I-2 — Git Tracking Verification Not Available
- **Evidence:** Prior to repository publication, the workspace was not initialized as a git repository. Hardened `.gitignore` rules and staged secret/PII scans were applied before publishing on branch `chore/prepare-github-review`.

---

## 3. Verified Security & Privacy Controls Matrix

### A. File Handling, Limits & LAN Update Server
- **`lib/services/receipt_service.dart`**:
  - 15 MB cap enforced before read and on bytes ([`L50`](../lib/services/receipt_service.dart#L50), [`L102-L108`](../lib/services/receipt_service.dart#L102-L108), [`L153-L158`](../lib/services/receipt_service.dart#L153-L158)).
  - Extension allowlist `{'jpg', 'jpeg', 'png', 'webp', 'pdf'}` ([`L53-L59`](../lib/services/receipt_service.dart#L53-L59)).
  - Strict canonical & symlink traversal checks rejecting `\x00`, `\`, leading `/`, absolute paths, `.`/`..` segments, and symlink escapes via `resolveSymbolicLinksSync()` + `p.isWithin` ([`L578-L624`](../lib/services/receipt_service.dart#L578-L624)).
  - Atomic writes via `.$storedName.tmp` + `flush: true` + `rename` with rollback cleanup on DB insert failure ([`L176-L264`](../lib/services/receipt_service.dart#L176-L264)).
  - Linked-delete protection throws `ValidationException(code: 'receipt_linked')` unless `confirmLinkedDeletion == true` ([`L319-L324`](../lib/services/receipt_service.dart#L319-L324)).
  - SHA-256 computed on attach and verified via streaming `verifyIntegrity` ([`L179`](../lib/services/receipt_service.dart#L179), [`L272-L297`](../lib/services/receipt_service.dart#L272-L297)).
- **`lib/services/backup_service.dart`**:
  - 50 MB total attachment cap enforced on export and import ([`L45`](../lib/services/backup_service.dart#L45), [`L483-L489`](../lib/services/backup_service.dart#L483-L489), [`L2184-L2190`](../lib/services/backup_service.dart#L2184-L2190)).
  - Per-attachment SHA-256 digest verification ([`L490-L496`](../lib/services/backup_service.dart#L490-L496)) and full inner canonical-JSON SHA-256 checksum verification ([`L444-L450`](../lib/services/backup_service.dart#L444-L450)).
  - AES-256-GCM + PBKDF2-HMAC-SHA256 (100,000 iterations) ([`L46`](../lib/services/backup_service.dart#L46), [`L179-L199`](../lib/services/backup_service.dart#L179-L199)).
  - Atomic DB replacement inside a single `_db.transaction(...)` with `PRAGMA foreign_key_check` before commit ([`L543-L659`](../lib/services/backup_service.dart#L543-L659)).
  - Full referential and business integrity validation runs before touching live DB ([`L528-L531`](../lib/services/backup_service.dart#L528-L531)).
- **`scripts/lan-update-server/server.mjs`**:
  - Refuses to bind to `0.0.0.0` or public IPs; strictly RFC-1918 IPv4 or loopback ([`L26-L29`](../scripts/lan-update-server/server.mjs#L26-L29), [`L132-L138`](../scripts/lan-update-server/server.mjs#L132-L138)).
  - Read-only: `GET` and `HEAD` only; HTTP `405` for all other methods ([`L151-L160`](../scripts/lan-update-server/server.mjs#L151-L160)).
  - Rejects `\0`, `..`, `\` ([`L171`](../scripts/lan-update-server/server.mjs#L171)); `safeJoinChannel` enforces regex allowlists and `resolved.startsWith(baseDir + path.sep)` ([`L103-L112`](../scripts/lan-update-server/server.mjs#L103-L112)).
  - Serves only `manifest.json` and `*.apk` from `dist/lan-updates/channels/<channel>/` — never exposes `keys/` or `android/keystore/` ([`L204-L207`](../scripts/lan-update-server/server.mjs#L204-L207)).
  - HTTPS with `minVersion: 'TLSv1.2'` by default, `X-Content-Type-Options: nosniff`, `Cache-Control: no-store` ([`L120-L121`](../scripts/lan-update-server/server.mjs#L120-L121), [`L252-L259`](../scripts/lan-update-server/server.mjs#L252-L259)).

### B. Android Native, Manifest & Build Hardening
- `android:allowBackup="false"` ([`AndroidManifest.xml:31`](../android/app/src/main/AndroidManifest.xml#L31)).
- `android:networkSecurityConfig="@xml/network_security_config"` ([`AndroidManifest.xml:32`](../android/app/src/main/AndroidManifest.xml#L32)) with `<base-config cleartextTrafficPermitted="false" />` ([`network_security_config.xml:6`](../android/app/src/main/res/xml/network_security_config.xml#L6)).
- `NEARBY_WIFI_DEVICES` carries `android:usesPermissionFlags="neverForLocation"` ([`AndroidManifest.xml:23-25`](../android/app/src/main/AndroidManifest.xml#L23-L25)).
- `FileProvider` is `exported="false"`, `grantUriPermissions="true"`, unique authority `${applicationId}.whatmash.fileprovider` ([`AndroidManifest.xml:101-109`](../android/app/src/main/AndroidManifest.xml#L101-L109)), scoped strictly to `cache/camera/` and `files/receipts/` ([`file_paths.xml:3-4`](../android/app/src/main/res/xml/file_paths.xml#L3-L4)).
- `UpdateInstallResultReceiver` and all three `flutter_local_notifications` receivers are `exported="false"` ([`AndroidManifest.xml:96-98`](../android/app/src/main/AndroidManifest.xml#L96-L98), [`L112-L127`](../android/app/src/main/AndroidManifest.xml#L112-L127)).
- `BankSmsReceiver` requires `android.permission.BROADCAST_SMS`; `BankNotificationListenerService` requires `android.permission.BIND_NOTIFICATION_LISTENER_SERVICE` ([`AndroidManifest.xml:57-76`](../android/app/src/main/AndroidManifest.xml#L57-L76)).
- `MainActivity.kt`:
  - `generateThumbnailInternal` enforces `isInsideAppSandbox` via `canonicalPath`, `maxDim.coerceIn(64, 1024)`, power-of-two `inSampleSize` downsampling against OOM, `OutOfMemoryError` handling, and atomic `.tmp` + rename ([`MainActivity.kt:498-599`](../android/app/src/main/kotlin/com/whatmash/app/MainActivity.kt#L498-L599)).
  - `handleCaptureReceiptPhoto` writes temp files in `cacheDir/camera`, shares via `FileProvider`, attaches `ClipData.newUri` with scoped `READ`/`WRITE` URI grant flags, and cleans up on cancel/error ([`MainActivity.kt:422-492`](../android/app/src/main/kotlin/com/whatmash/app/MainActivity.kt#L422-L492)).
  - `extractWidgetRoute` strictly allowlists `{"/", "/income", "/expenses", "/subscriptions"}` ([`MainActivity.kt:714-723`](../android/app/src/main/kotlin/com/whatmash/app/MainActivity.kt#L714-L723)).
- `PendingIntent` flags:
  - `WhatMashSummaryWidgetProvider.kt`: all 5 `PendingIntent`s use `FLAG_UPDATE_CURRENT or FLAG_IMMUTABLE` ([`L207-L238`](../android/app/src/main/kotlin/com/whatmash/app/WhatMashSummaryWidgetProvider.kt#L207-L238)).
  - `UpdateInstallResultReceiver.kt`: notification `PendingIntent` uses `FLAG_UPDATE_CURRENT or FLAG_IMMUTABLE` ([`L124-L129`](../android/app/src/main/kotlin/com/whatmash/app/UpdateInstallResultReceiver.kt#L124-L129)).
  - `MonitoringStorage.kt`: suggestion notification `PendingIntent` uses `FLAG_UPDATE_CURRENT or FLAG_IMMUTABLE` ([`L253-L258`](../android/app/src/main/kotlin/com/whatmash/app/MonitoringStorage.kt#L253-L258)).
  - `ApkInstallerManager.kt`: `PackageInstaller` commit status `PendingIntent` uses `FLAG_MUTABLE` on API 31+ **strictly** targeting explicit non-exported `UpdateInstallResultReceiver` (required by Android `PackageInstaller` API to deliver status extras) ([`L195-L208`](../android/app/src/main/kotlin/com/whatmash/app/ApkInstallerManager.kt#L195-L208)).
- **Widget privacy:** `WidgetSnapshotStorage.kt` and `lib/services/widget_sync_service.dart` store strictly pre-formatted aggregate totals (`TRY`/`USD`), period label, updated time, and locale (`MAX_FIELD_LENGTH = 48`) — zero raw transactions, account numbers, IBANs, or SMS content.
- **`LanDiscoveryManager.kt`**:
  - Strictly enforces RFC-1918 IPv4 (`10/8`, `172.16/12`, `192.168/16`), IPv6 link-local (`fe80::/10`), and ULA (`fc00::/7`); rejects public, loopback, unspecified, and multicast addresses including IPv4-mapped IPv6 ([`L727-L763`](../android/app/src/main/kotlin/com/whatmash/app/LanDiscoveryManager.kt#L727-L763)).
  - Bounded discovery with timeout + automatic `MulticastLock` release; SHA-256 Wi-Fi fingerprint uses network handle/link properties without SSID/BSSID/location permissions ([`L795-L844`](../android/app/src/main/kotlin/com/whatmash/app/LanDiscoveryManager.kt#L795-L844)).
- **Release build hardening (`android/app/build.gradle.kts`)**: `isMinifyEnabled = true`, `isShrinkResources = true`, and Gradle aborts release tasks if `android/key.properties` or the release keystore is missing (debug-signing fallback disabled) ([`L54-L93`](../android/app/build.gradle.kts#L54-L93)).

### C. Offline-First & Privacy Hygiene
- **Zero telemetry / analytics / cloud AI:** `pubspec.yaml` and source scans across `lib/` and `android/app/src/main/` found zero Firebase, Sentry, Crashlytics, Mixpanel, Amplitude, OpenAI, Gemini, Anthropic, or analytics SDKs/endpoints. The only `dart:io` `HttpClient` consumer in the app is `LanUpdateService`. (The sole `openai` hit is a local merchant classification keyword in `lib/services/statements/statement_classifier.dart:101`; the only `http://` hits are XML namespace URIs and doc-comment examples.)
- **LAN updates default-OFF & verified:**
  - `UpdateChannel.fromWire` defaults to `UpdateChannel.disabled`; `autoCheckOnOpen = false`, `autoDownloadOnWifi = false` ([`update_models.dart:16`](../lib/core/updates/update_models.dart#L16), [`L257-L260`](../lib/core/updates/update_models.dart#L257-L260)).
  - `ManifestVerifier` verifies canonical JSON Ed25519 signature, `packageId`, `channel`, downgrade protection (`versionCode < installedVersionCode`), replay rejection (`versionCode <= highestVerifiedVersionCode`), `minCompatibleVersionCode`, SHA-256 hex, and safe `apkFilename`/`apkEndpoint` ([`manifest_verifier.dart:91-192`](../lib/core/updates/manifest_verifier.dart#L91-L192)).
  - `LanUpdateService` enforces TLS SHA-256 pinning with constant-time compare + RFC-1918 check in `badCertificateCallback`, `followRedirects = false`, 256 KB manifest cap, streaming SHA-256 + exact size check, native APK archive + package + versionCode + constant-time signing cert match (`MessageDigest.isEqual`), `USER_ACTION_REQUIRED` install confirmation, and post-update DB integrity check ([`lan_update_service.dart:132-161`](../lib/services/lan_update_service.dart#L132-L161), [`L688`](../lib/services/lan_update_service.dart#L688), [`L851`](../lib/services/lan_update_service.dart#L851), [`L946-L995`](../lib/services/lan_update_service.dart#L946-L995), [`ApkInstallerManager.kt:103-106`](../android/app/src/main/kotlin/com/whatmash/app/ApkInstallerManager.kt#L103-L106), [`L177`](../android/app/src/main/kotlin/com/whatmash/app/ApkInstallerManager.kt#L177)).
  - `lib/core/updates/update_public_key.dart` contains **only** the public Ed25519 key.
- **Bank monitoring default-OFF & privacy-minimized:**
  - SMS and notification monitoring default `false` in both Dart and Kotlin; all seeded sender presets default `isEnabled: false` ([`bank_monitoring_service.dart:80`](../lib/services/bank_monitoring_service.dart#L80), [`L191`](../lib/services/bank_monitoring_service.dart#L191), [`L198`](../lib/services/bank_monitoring_service.dart#L198), [`MonitoringStorage.kt:64-68`](../android/app/src/main/kotlin/com/whatmash/app/MonitoringStorage.kt#L64-L68)).
  - Allowlist-only filtering happens natively before queuing; OTP/verification messages are dropped in both Kotlin and Dart; IBANs and 6+ digit runs are masked; snippets are truncated (140 chars native / 110 chars Dart); no credentials are collected; events always land in a `pending` review queue (never auto-post).
- **Review export & insights:**
  - `ReviewExporter.exportCsv` emits UTF-8 BOM, RFC-4180 quote doubling, and formula-injection neutralization (`=`/`+`/`@`/`\t`/`\r` and non-numeric `-` prefixed with `'`) ([`review_exporter.dart:189-208`](../lib/core/export/review_exporter.dart#L189-L208)). XLSX writes cells using `t="inlineStr"` (Excel does not evaluate formulas in `inlineStr` cells) and strips invalid XML characters ([`review_exporter.dart:881-927`](../lib/core/export/review_exporter.dart#L881-L927)).
  - `InsightsService` is 100% offline and deterministic, strictly separates `TRY` and `USD`, cites supporting IDs/formulas/date ranges, and explicitly states subscription insights do **not** measure actual usage ([`insights_service.dart:54-62`](../lib/services/insights_service.dart#L54-L62), [`L853-L856`](../lib/services/insights_service.dart#L853-L856)).

### D. Keystore & Secret Hygiene
- `.gitignore` excludes `android/key.properties` (`L48`), `android/keystore/` (`L49`), `*.jks` (`L50`), `*.keystore` (`L51`), `scripts/lan-update-server/keys/ed25519-private.pem` (`L54`), `scripts/lan-update-server/keys/lan-server-key.pem` (`L55`), and `dist/lan-updates/` (`L56`).
- Filesystem metadata inspection (`ls -la`, contents **never** read) verified `0600` (`-rw-------`) permissions on `android/key.properties`, `android/keystore/whatmash-release.jks`, `scripts/lan-update-server/keys/ed25519-private.pem`, and `scripts/lan-update-server/keys/lan-server-key.pem`.
- `scripts/build-and-publish-lan.sh` refuses to publish if `android/key.properties` is missing and verifies release APK signatures with `apksigner` before publishing ([`L74-L77`](../scripts/build-and-publish-lan.sh#L74-L77), [`L99-L116`](../scripts/build-and-publish-lan.sh#L99-L116)).

---

## Post-Audit Remediations Applied (`v2.0.0+6`)

Before building the `v2.0.0+6` release APK, the following targeted hardening fixes were applied and verified via `flutter analyze` (0 issues):

| Finding | File(s) Modified | Fix Applied |
|---|---|---|
| **H-1** | `lib/core/statements/generic_excel_statement_parser.dart` | Enforced `maxFileBytes = 20 MB`, `maxArchiveEntries = 256`, and `maxUncompressedBytes = 50 MB` prior to XML extraction. |
| **H-1** | `lib/core/statements/pdf_statement_parser.dart` | Enforced `maxPdfFileBytes = 25 MB` and `maxDecompressedStreamBytes = 20 MB` on `/FlateDecode` zlib decompression. |
| **H-1** | `lib/core/statements/generic_csv_statement_parser.dart` | Enforced `maxFileBytes = 20 MB` before text decoding/CSV tokenization. |
| **M-1** | `lib/services/backup_service.dart` | Bounded PBKDF2 `iterations` strictly to `[10000, 500000]` to prevent CPU DoS on crafted backup envelopes. |
| **M-3** | `lib/services/backup_service.dart` | Added pre-decode estimated base64 length check before calling `base64Decode` (50 MB cap) and strengthened `_validateSafeRelativePath` to reject control chars (`< 0x20`, `0x7F`) and `.` / empty path segments. |

Remaining Medium/Low/Informational items remain honestly documented above for future iterations.
