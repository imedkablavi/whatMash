# WhatMash — Test Report (`v2.1.2+9`)

**Date:** 2026-12-25  
**Version:** `2.1.2+9` (`com.whatmash.app`)  
**Flutter / Dart:** Flutter `3.44.2` (stable) / Dart `3.12.2`  
**Database Schema:** `v6` (`36` tables)

## Automated Verification Summary

| Command | Result |
|---|---|
| `dart format --output=none --set-exit-if-changed .` | **PASS** — `143 files (0 changed)` |
| `flutter analyze` | **PASS** — `No issues found! (ran in 2.9s)` |
| `flutter test -r compact` | **PASS** — **`359 passed, 1 skipped, 0 failed`** (skipped test is opt-in `WHATMASH_LOCAL_ZIRAAT_DIR`) |
| `node --test scripts/lan-diagnostics-bridge/test-bridge.mjs` | **PASS** — **`5 passed, 0 failed`** |
| `node --test scripts/lan-update-server/*.test.mjs` | **PASS** — **`12 passed, 0 failed`** (`6` Ed25519 key continuity + `6` server startup verification) |
| `./scripts/build-and-publish-lan.sh --no-server` + live `verify-live-server.mjs` | **PASS** — all 7 build/publish stages + live pinned HTTPS verification |
| `flutter build apk --release` | **PASS** — `build/app/outputs/flutter-apk/app-release.apk` (`85,211,429 bytes` / `85.2 MB`, SHA-256 `cfaa191feafd46457e4b049888985eda67c1534be178c6351ee4bd9a22b0fb64`) |
| `apksigner verify --verbose --print-certs` | **PASS** — APK Signature Scheme v2: `true`, 1 signer, cert SHA-256 `2ebe242a500eb752a3f88fbe221540a694a1d1508b61d352ad8607f1bb9ccfc7` |

## Additional Final QA & Hardening Suites (`v2.1.2+9`)

| File | Coverage |
|---|---|
| `test/error_taxonomy_and_installer_test.dart` | All 10 Android `PackageInstaller` statuses (`-1..8`, status `8` → `update_install_timeout`), `DiagnosticSanitizer`, `WhatMashErrorLocalizer` AR/TR, `DiagnosticErrorCard` widgets, 9 `ManifestVerifier` version scenarios, `ApkInstallLaunchResult.fromRaw` |
| `test/money_parsing_and_dashboard_ux_test.dart` | Full strict `MoneyFormatter.parseDetailed()`/`parseToMinor()` matrix, Dashboard quick-action `accountId` propagation for `5001`, explicit selection & stale-ID warning in `TransactionFormScreen` |
| `test/comprehensive_ledger_and_clean_start_test.dart` | Isolated disk SQLite clean-start, restart persistence, `1,000.00 + 125.50 - 25.25 - 100.00 = 1,000.25 TRY`, edit/void/delete, protected debts, transfers, TRY/USD independence, future-dated separation, cross-surface invariants |
| `test/fault_injection_qa_test.dart` | Database FK/constraint/rollback/corruption, import malformed/oversized/conflict, backup wrong password/corrupt/schema/attachment/FK rollback |
| `test/red_team_regression_test.dart` | Red-Team `H2` fail-closed stale/blank installer callback guard, `H6` sanitizer bypasses, `M1` exact integer formatting, `M2` leading-zero thousands guard |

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

**Total:** **`359` Dart tests passed, `1` opt-in skipped + `17` Node.js tests passed (`0` failures)**.

## On-Device / Emulator Status
- **BLOCKED — no physical Android device or emulator attached (`adb devices -l` returned empty).**
- Real Android hardware tests (pre-update encrypted phone backup, LAN update install & retry over Wi-Fi, `PackageInstaller` prompt, post-upgrade DB integrity, package-scoped clean-state `pm clear` & first-run QA, widget taps, biometrics, camera `FileProvider`, SMS/Notification Listener, live TCMB fetch) were **NOT executed**.
