# WhatMash — Test Report (`v2.1.1+8`)

**Date:** 2026-12-25  
**Version:** `2.1.1+8` (`com.whatmash.app`)  
**Flutter / Dart:** Flutter `3.44.2` (stable) / Dart `3.12.2`  
**Database Schema:** `v6` (`36` tables)

## Automated Verification Summary

| Command | Result |
|---|---|
| `dart format --output=none --set-exit-if-changed .` | **PASS** — `136 files (0 changed)` |
| `flutter analyze` | **PASS** — `No issues found! (ran in 2.9s)` |
| `flutter test -r compact` | **PASS** — **`264 passed, 1 skipped, 0 failed`** (skipped test is opt-in `WHATMASH_LOCAL_ZIRAAT_DIR`) |
| `node --test scripts/lan-diagnostics-bridge/test-bridge.mjs` | **PASS** — **`5 passed, 0 failed`** |
| `node --test scripts/lan-update-server/*.test.mjs` | **PASS** — **`12 passed, 0 failed`** (`6` Ed25519 key continuity + `6` server startup verification) |
| `./scripts/build-and-publish-lan.sh` | **PASS** — all 7 stages green including live pinned HTTPS verification |
| `flutter build apk --release` | **PASS** — `build/app/outputs/flutter-apk/app-release.apk` (`84,850,457 bytes` / `84.9 MB`, SHA-256 `827aff673d868558f9a306fd48142df213dcc4a2fbc1af66f3722118581a4ce2`) |
| `apksigner verify --verbose --print-certs` | **PASS** — APK Signature Scheme v2: `true`, 1 signer, cert SHA-256 `2ebe242a500eb752a3f88fbe221540a694a1d1508b61d352ad8607f1bb9ccfc7` |

## Phase 1 Remediation Suites Added / Updated

| File | Coverage |
|---|---|
| `test/phase1_import_remediation_test.dart` (`16 passed`) | All 10 internal transfer approval bypass scenarios, reclassification reanalysis (`expense`, `income`, `bank_fee`, `external_transfer`, `internal_transfer`), voided tx duplicate exclusion + SQLite `dedupe_key` release fix |
| `test/parser_security_bounds_test.dart` (`12 passed`) | Adversarial XLSX (>256 entries, 16 MB zip bomb, lying CD header), PDF (zlib bomb, raw-deflate bomb, corrupt), CSV (>20 MB, >50k rows, >128 cols, >16k field), `stageFileBytes` >20 MB rejection |
| `test/phase1_ledger_safety_test.dart` (`9 passed`) | Empty zero-balance delete, `28.00 TRY` opening-only delete block, bank deletion block, dated zero-balance & voided-only & transfer delete blocks, bank reassignment lock (tx, debt, budget, savings), future opening-balance date rejection (local & UTC), 14-point `BalanceService` integrity |
| `test/phase1_lan_retry_and_backup_test.dart` (`2 passed`) | Retryable LAN update state (download fail, cancel, decline, installer fail, version mismatch, real v8 install success) & encrypted atomic pre-restore safety snapshot |
| `test/reports_and_backup_test.dart` (updated) | Verifies pre-restore safety snapshot uses encrypted `whatmash_backup_encrypted_v1` envelope with zero plaintext `"banks"` |
| `scripts/lan-update-server/keygen.test.mjs` (`6 passed`) | Clean bootstrap, matching reuse, missing private key, missing public key, mismatched pair, refuse silent trust-root replacement |
| `scripts/lan-update-server/server-startup.test.mjs` (`6 passed`) | Pinned HTTPS verification & clean shutdown, occupied port, invalid TLS pin, missing APK, tampered manifest, unreachable endpoint |

**Total:** **`264` Dart tests passed, `1` opt-in skipped + `17` Node.js tests passed (`0` failures)**.

## On-Device / Emulator Status
- **BLOCKED — no physical Android device or emulator attached (`adb devices -l` returned empty).**
- Real Android hardware tests (pre-update encrypted phone backup, LAN update install & retry over Wi-Fi, `PackageInstaller` prompt, post-upgrade DB integrity, package-scoped clean-state `pm clear` & first-run QA, widget taps, biometrics, camera `FileProvider`, SMS/Notification Listener, live TCMB fetch) were **NOT executed**.
