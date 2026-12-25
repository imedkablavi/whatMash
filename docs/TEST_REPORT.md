# WhatMash — Test Report (`v2.1.0+7`)

**Date:** 2026-12-25  
**Version:** `2.1.0+7` (`com.whatmash.app`)  
**Flutter / Dart:** Flutter `3.44.2` (stable) / Dart `3.12.2`  
**Database Schema:** `v6` (36 tables)

## Automated Verification Summary

| Command | Result |
|---|---|
| `dart format --output=none --set-exit-if-changed .` | **PASS** — `132 files (0 changed)` |
| `flutter analyze` | **PASS** — `No issues found! (ran in 9.0s)` |
| `flutter test -r compact` | **PASS** — **`225 passed, 1 skipped, 0 failed`** (the 1 skipped test is the opt-in `WHATMASH_LOCAL_ZIRAAT_DIR` private-workbook check) |
| `node --test scripts/lan-diagnostics-bridge/test-bridge.mjs` | **PASS** — **`5 passed, 0 failed`** |
| `flutter build apk --release` | **PASS** — `build/app/outputs/flutter-apk/app-release.apk` (`85,735,197 bytes` / `85.7 MB`, SHA-256 `4344e6140b27475ced7424bf6b78d11722434c98fbe027387d5ece34488cdc9e`) |
| `apksigner verify --verbose` | **PASS** — APK Signature Scheme v2: `true`, 1 signer |
| `sign-manifest.mjs` Ed25519 Publish | **PASS** — `dist/lan-updates/channels/lan_dev/manifest.json` (`dbSchemaVersion: 6`) |

## Test Suite Breakdown (18 Dart Files + 1 Node.js Bridge Suite)

| File | Tests | Result | Coverage |
|---|---|---|---|
| `test/database_and_integrity_test.dart` | 19 | **19 passed** | Core banks, accounts, TRY/USD, income/expense/edit/delete, transfers, debts/installments/collections, categories |
| `test/reports_and_backup_test.dart` | 7 | **7 passed** | Reports, filters, plain & AES-256-GCM backups, v1–v6 migration log, restart persistence |
| `test/monitoring_and_notifications_test.dart` | 11 | **11 passed** | Notifications, Kotlin payload decoding, Turkish/Arabic bank parsing, dedupe, approve/reject |
| `test/recurring_finance_test.dart` | 14 | **14 passed** | Recurring income/expenses, auto vs confirmation, month-end/leap-year clamping |
| `test/subscriptions_test.dart` | 9 | **9 passed** | 6 frequencies, strict TRY/USD, paused/cancelled exclusion, duplicate guard |
| `test/widget_and_migration_test.dart` | 9 | **9 passed** | Widget snapshot, sync, deep links, real temp-file `v1→v6` migration (`_addColumnIfMissing`), backup compatibility |
| `test/lan_update_test.dart` | 31 | **31 passed** | RFC-1918 allowlist, NSD discovery, Ed25519, downgrade/replay guard, cert pinning, live Node.js HTTPS test |
| `test/statement_import_test.dart` | 23 | **23 passed** | Multi-bank statement scenarios, direction safety, reconciliation, atomic rollback, `v2→v6` migration |
| `test/todo_test.dart` | 14 | **14 passed** | Todo lifecycle, templates, reminders, `v3→v6` migration, Backup compatibility |
| `test/budgets_and_splits_test.dart` | 15 | **15 passed** | Budgets (TRY/USD, exclusions, thresholds, rollover) + Split transactions (exact sum, split-aware reports) |
| `test/calendar_and_savings_test.dart` | 13 | **13 passed** | Calendar (month-end/leap-year, read-only, Todo 7-day stats) + Savings (virtual vs linked transfer) |
| `test/insights_and_review_test.dart` | 14 | **14 passed** | 9 deterministic insights + Monthly Review (staleness invalidation, CSV/XLSX/PDF exports) |
| `test/receipts_and_migration_v5_test.dart` | 10 | **10 passed** | Receipts (15 MB, SHA-256, orphan cleanup) + `v4→v6` migration + Backup attachments/path-traversal |
| `test/widget_smoke_test.dart` | 3 | **3 passed** | AR RTL + TR LTR across all 5 tabs, Todo, statements, updater, 7 v5 routes, `/settings/diagnostics`, `/exchange-rates` |
| `test/performance_regression_test.dart` | 5 | **5 passed** | 20-cycle 12-route nav RSS, 5,000-tx/500-split stress (`904 KB`), 2,000-row CSV, receipts/Backup v6, `v4→v6` migration (`23 ms`) |
| `test/ziraat_golden_import_test.dart` | 8 | **7 passed, 1 skipped** | All 5 sanitized Ziraat XLSX fixtures (404 rows, 0 chain mismatches, `1,537.78 TRY` latest, `7,036.60 TRY` inferred open, 49 Virman pairs = `0.00 TRY`, 37 multi-Fiş-No fee groups intact, 404/404 dedupe, rollback); optional private-workbook test skips cleanly unless `WHATMASH_LOCAL_ZIRAAT_DIR` is set |
| `test/balance_and_account_safety_test.dart` | 8 | **8 passed** | `28.00 TRY` opening-balance anchor & effective date, Dashboard/Account/Report/Widget parity, Archive/Restore, deletion impact, void/reversal |
| `test/lan_diagnostics_and_exchange_test.dart` | 13 | **13 passed** | Real local HTTPS `LanDiagnosticService` (all 11 tools, zero PII, TLS pinning, replay/expiry/revocation/403/429), `ExchangeRateService` (TCMB XML, `BigInt`, manual override, stale warning), real temp-file `v5→v6` migration, Backup v6 + legacy v5 |
| `scripts/lan-diagnostics-bridge/test-bridge.mjs` | 5 | **5 passed** | URI validation, TLS pin mismatch (zero HTTP bytes sent), one-time pair & replay guard, CLI `list-tools`, MCP stdio protocol |

**Total:** **225 Dart tests passed, 1 opt-in skipped + 5 Node.js bridge tests passed (0 failures)**.

## On-Device / Emulator Status
- **No physical Android device or emulator attached (`adb devices` empty).**
- Real Android hardware tests (physical Wi-Fi LAN diagnostics pairing, real TCMB network fetch on phone, launcher widget drag/clicks, `PackageInstaller` dialog, camera capture, biometrics, SMS/Notification Listener) are explicitly **NOT TESTED**.
