# WhatMash — Test Report (`v2.1.4+11`)

**Date:** 2026-12-25
**Version:** `2.1.4+11` (`com.whatmash.app`)
**Flutter / Dart:** Flutter `3.44.2` (stable) / Dart `3.12.2`
**Database Schema:** `v6` (`36` tables)

## Automated Verification Summary

| Command | Result |
|---|---|
| `dart format --output=none --set-exit-if-changed .` | **PASS** — `146 files (0 changed)` |
| `flutter analyze` | **PASS** — `No issues found!` |
| `flutter test -r compact` | **PASS** — **`378 passed, 1 skipped, 0 failed`** (skipped test is opt-in `WHATMASH_LOCAL_ZIRAAT_DIR`) |
| `node --test scripts/lan-update-server/*.test.mjs scripts/lan-diagnostics-bridge/test-bridge.mjs` | **PASS** — **`17 passed, 0 failed`** (`6` Ed25519 key continuity + `6` server startup + `5` diagnostics bridge) |
| `(cd android && JAVA_HOME=/home/linuxbrew/.linuxbrew/opt/openjdk@17 ./gradlew :app:compileReleaseKotlin)` | **PASS** — `BUILD SUCCESSFUL` (no `junit` JVM unit-test harness configured/cached) |
| `./scripts/build-and-publish-lan.sh --channel lan_dev --host 192.168.1.108 --port 8443 ...` + live `verify-live-server.mjs` | **PASS** — all 7 build/publish stages + live pinned HTTPS verification |
| `flutter build apk --release` | **PASS** — `build/app/outputs/flutter-apk/app-release.apk` (`85,260,653 bytes` / `85.3 MB`, SHA-256 `678127c70297ef3729a3f20fb1ca9cd197f3fec2090f0d6b9f8a6ee4c6d1d65c`) |
| `apksigner verify --verbose --print-certs` | **PASS** — APK Signature Scheme v2: `true`, 1 signer, cert SHA-256 `2ebe242a500eb752a3f88fbe221540a694a1d1508b61d352ad8607f1bb9ccfc7` |

## Financial Ledger Reconciliation Suites (`v2.1.4+11`)

| File | Coverage |
|---|---|
| `test/financial_ledger_reconciliation_test.dart` | Bank active child sum == bank group total (TRY/USD separated), overall available excludes inactive/archived accounts & inactive banks, opening-balance date anchor & same-day inclusion, voided exclusion, future separation & `asOf`, `LanDiagnosticService` matching `BalanceService` with zero PII, 6 unmatched transfers blocked from commit, pending non-duplicate row blocked from commit |
| `test/dashboard_balance_semantics_test.dart` | Dashboard labels current balance as current (`Şu an`), keeps current balance unchanged when changing date filter, and shows separate historical period-end balance (`Dönem Sonu Bakiyesi`) |

## Rescue Release Replay Recovery Suite (`v2.1.3+10`)

| File | Coverage |
|---|---|
| `test/lan_update_replay_recovery_test.dart` | Exact replay/pending rules (`7→10`, `9→9`, `9+pending10→10`, `9+pending10→11`, `9+pending10→8`, `highestInstalled=9+pending9`), download/hash/cert/cancel/install/post-install failure isolation, process restart recovery, legacy `highest_verified=9` migration, missing/stale install event ID rejection, fail-closed missing expected version/cert/sessionId & double-tap guard, API 33 vs 34/35 status `8` guard |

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

**Total:** **`378` Dart tests passed, `1` opt-in skipped + `17` Node.js tests passed (`0` failures)**.

## On-Device / Emulator Status
- **BLOCKED — no physical Android device or emulator attached (`adb devices -l` returned empty).**
- Real Android hardware tests (pre-update encrypted phone backup, LAN update install & retry over Wi-Fi, `PackageInstaller` prompt, post-upgrade DB integrity, package-scoped clean-state `pm clear` & first-run QA, widget taps, biometrics, camera `FileProvider`, SMS/Notification Listener, live TCMB fetch) were **NOT executed**.
