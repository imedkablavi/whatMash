# Changelog

## 2.1.4+11 — 2026-12-25
### Fixed (Canonical Balance Scope, Dashboard Semantics, Transfer Commit Gate & Canonical Diagnostics)
- **Canonical Balance Breakdown & Inclusion Policy (`balance_service.dart`, `bank_account_repository.dart`, `accounts_screen.dart`):**
  - Extended `AccountBalanceSnapshot` with `postedIncomeMinor`, `postedExpenseMinor`, `transferInMinor`, `transferOutMinor`, `voidedMovementCount`, and `isIncludedInAvailableBalance`.
  - Added canonical static helpers `isActiveNonArchivedAccount`, `isEligibleForAvailableBalance`, `sumAvailableTotals`, and `sumActiveAccountTotals`.
  - Partitioned `BankWithAccounts` into `activeAccounts` vs `inactiveOrArchivedAccounts`, guaranteeing `bank.totals == sum(bank.activeAccounts)` and `sum(activeBanks.totals) == availableTotals`. `AccountsScreen` clearly separates inactive/archived accounts and labels inactive banks as excluded from totals.
- **Dashboard Date-Filter Semantics (`dashboard_screen.dart`, `app_localizations.dart`):**
  - Replaced misleading period badge on the Current Available Balance card with `الآن` / `Şu an`.
  - Added separate historical `periodEndBalance` (`asOf: range.end`) when viewing past periods; enforced `BalanceService.isEligibleForAvailableBalance` on the hero balance.
- **Canonical LAN Diagnostics (`lan_diagnostic_service.dart`):**
  - Replaced independent balance math in `_toolGetMaskedAccountSummary()` with `BalanceService.computeAllSnapshots(asOf: _clock())`, exposing non-PII `bankSummaries` and `activeAvailableTotals`.
  - Enriched `_toolGetLatestImportDiagnostics()` with non-PII per-batch `batches` summary counts and `unmatchedTransfers` details.
- **Strict Transfer Commit Gate (`statement_models.dart`, `statement_import_service.dart`, `statement_import_wizard_screen.dart`, `statement_import_hub_screen.dart`):**
  - Added `_validateBatchRowsReadyForCommit()` blocking `commitBatch()` from silently skipping unresolved internal transfer rows (`unresolved_internal_transfers`) or non-duplicate pending rows (`unresolved_pending_rows`) and keeping the batch editable.
  - Preserved duplicate-pending skipping for re-imports of already-committed statements.
  - Added wizard warning/disable controls and safe hub navigation for legacy committed unmatched transfers.
- **Tests:** Added `test/financial_ledger_reconciliation_test.dart` and `test/dashboard_balance_semantics_test.dart`; updated `test/statement_import_test.dart` and `test/phase1_import_remediation_test.dart` (`378 passed, 1 skipped, 0 failed`).

## 2.1.3+10 — 2026-12-25
### Fixed (Forward-Only LAN Update Recovery & Replay Protection)
- **Forward-Only Rescue Release (`2.1.3+10`):** Recovers devices on `2.1.0+7` that prematurely persisted legacy `lan_update_highest_verified_version_code = 9` (causing `Version replay/rollback rejected: 9 <= 9`) without clearing app data or weakening rollback protection.
- **Strict Installed vs. Pending State (`update_models.dart`, `manifest_verifier.dart`, `lan_update_service.dart`):**
  - `highestInstalledVersionCode` advances **only** after verified `install_success` (or verified cold-restart DB check) confirms package ID, exact expected `versionCode`, trusted signing certificate, and healthy SQLite DB.
  - Pending exception (`authorizedPendingVersionCode`) only bypasses `legacyHighestVerifiedVersionCode` for the exact pending version strictly above the effective installed high-water mark — never bypassing `highestInstalledVersionCode`.
  - Persisted `pendingInstallAttemptId`, `pendingInstallSessionId`, and `trustedSigningCertSha256` across process restarts (with legacy fallback to production cert `2ebe242a500eb752a3f88fbe221540a694a1d1508b61d352ad8607f1bb9ccfc7` for `2.1.0+7` upgrades).
- **Fail-Closed Verification & Session Correlation (`lan_update_service.dart`):** Rejects missing/blank `packageId`, `versionCode`, `signingCertSha256`, `trustedSigningCertSha256`, `sessionId`, `attemptId`, and `expectedVersionCode`; guards `prepareAndInstallUpdate()` against concurrent double-taps; watchdog timer no longer forges native status `8`.
- **Android API-Level Compatibility Guard (`ApkInstallerManager.kt`, `UpdateInstallResultReceiver.kt`, `diagnostic_error.dart`):** Removed `STATUS_FAILURE_TIMEOUT_FALLBACK = 8`; added `mapNativeStatusForApi(status, sdkInt)` and `androidSdkInt` propagation so status `8` is classified as `STATUS_FAILURE_TIMEOUT` only on Android 14+ (API 34+), and `STATUS_UNKNOWN_8` / `update_install_failed` on older API levels.
- **LAN Publisher `--host` Flag (`scripts/build-and-publish-lan.sh`):** Added optional explicit `--host <ip>` override while preserving all key-continuity checks.
- **Tests:** Added `test/lan_update_replay_recovery_test.dart` and updated retry/verifier/migration tests (`372 passed, 1 skipped, 0 failed`).

## 2.1.2+9 — 2026-12-25
### Fixed & Hardened (Final Comprehensive QA & Red-Team Review)
- **Android PackageInstaller Status Mapping (Code `8` = `STATUS_FAILURE_TIMEOUT`):** Replaced raw boolean launch results and numeric `"8"` error codes with typed `ApkInstallLaunchResult`, canonical app-sandbox checks, per-session `PendingIntent` correlation, `UPSIDE_DOWN_CAKE` SDK-guarded `PackageInstaller.STATUS_*` mapping, bounded FIFO event buffering in `MainActivity.kt` (cleared on `cleanUpFlutterEngine`), fail-closed `_isStaleInstallEvent()`, bounded installer timeout timer, and `DiagnosticErrorCard`.
- **Structured Error & Diagnostics Taxonomy (`diagnostic_error.dart`, `diagnostic_error_card.dart`):** Canonical `WhatMashErrorCodes`, `DiagnosticSanitizer` (redacting URL userinfo, `Basic`/`Token`/`Cookie`/`X-API-Key`, JSON-quoted secrets, JWTs, emails, Turkish/generic IBANs, Luhn/grouped 13–19 digit cards preserving `WM-` IDs, stack frames, and app-private paths), and localized AR/TR UI.
- **Dashboard Account Context & Explicit Selection (`dashboard_screen.dart`, `transaction_form_screen.dart`, `transfer_form_screen.dart`):** Quick actions propagate `filter.accountId`; removed silent first-account fallback; added stale-ID warning banner and Bank · Account · Masked · Currency confirmation card; excluded `tx.isVoided` from Dashboard period totals and `_buildMonthlyTrend` (Red-Team `H1`).
- **Strict Money Parsing & Pure-Integer Formatting (`currency.dart`):** `parseDetailed()`/`parseToMinor()` reject ambiguous single-separator 3-digit inputs (`1,250`/`1.250`), leading-zero thousands (`0.123`), and excess precision (`12.3456`) by default; `format()` avoids IEEE-754 double precision loss.
- **Future-Dated Balance Separation (`balance_service.dart`):** Separated post-cutoff entries into `futureScheduledDeltaMinor` / `projectedBalanceMinor` with UTC-to-local normalization.
- **Statement Import Hardening (`statement_import_service.dart`):** Extended `_ensureBatchEditable` across all row-mutation methods and `confirmExceptionalOverride`, blocked `applyInferredOpeningBalanceIfConfirmed` on cancelled/rolled-back batches, hardened `linkUnmatchedTransfer`, and added per-row currency checks in `commitBatch()`.
- **Expanded QA Suites & Reports:** Added `error_taxonomy_and_installer_test.dart`, `money_parsing_and_dashboard_ux_test.dart`, `comprehensive_ledger_and_clean_start_test.dart`, `fault_injection_qa_test.dart`, `red_team_regression_test.dart`, plus `QA_COMPREHENSIVE_REPORT.md`, `ERROR_CATALOG.md`, `LAN_UPDATE_TROUBLESHOOTING.md`, and `FINANCIAL_INTEGRITY_TEST_MATRIX.md`.

## 2.1.1+8 — 2026-12-25
### Fixed (Phase 1 Engineering Remediation — Issue #1)
- **Internal Transfer Approval Bypass (`statement_import_service.dart`):** `commitBatch()` now requires BOTH legs of a `matched_pair` to be explicitly approved, non-excluded, non-reversal, duplicate-resolved, mutually matched, still classified as `internal_transfer`, on valid non-conflicting distinct accounts with matching currency, opposite direction, equal positive amount, and `<= 2` day date difference. Skips safely with audit reason on failure.
- **Reanalyze After Classification Change (`statement_import_service.dart`, `statement_transfer_matcher.dart`):** `updateRowClassification()` rejects non-editable batches, records audit log, and immediately calls `reanalyzeBatch()`. Non-transfer user classifications clear stale `matched_pair` links.
- **Voided Transactions & Duplicate Detection (`statement_duplicate_detector.dart`, `transaction_repository.dart`):** Excluded voided transactions from active duplicate checks AND released the SQLite `UNIQUE` `dedupe_key` slot on `voidTransaction()` (preserving original key suffix `__voided_<id>`) so legitimate re-imports succeed while preserving full audit history.
- **Account & Bank Deletion Protection (`bank_account_repository.dart`, `account_detail_screen.dart`):** Accounts with non-zero opening/current balances, recorded opening dates, or non-manual opening sources (and banks containing them) cannot be ordinarily deleted; deletion dialog displays opening balance, effective date, current balance, and linked record count and defaults to Archive.
- **Bank Reassignment Lock & Future Opening Date Guard (`bank_account_repository.dart`, `account_form_screen.dart`):** Locked bank reassignment once financial history exists; rejected future opening-balance effective dates (local & UTC) in both UI and repository layers.
- **Bounded Statement File Processing (`generic_excel_statement_parser.dart`, `pdf_statement_parser.dart`, `generic_csv_statement_parser.dart`, `csv_tokenizer.dart`, `statement_import_wizard_screen.dart`):** Pre-extraction ZIP central directory + chunked streaming deflate sink (defeating lying ZIP headers), chunked streaming PDF zlib/raw-deflate bounds + stream/line/fragment caps, CSV size/row/column/field limits, and sequential `withData: false` file picking.
- **LAN Update Retry & Version State (`update_models.dart`, `manifest_verifier.dart`, `lan_update_service.dart`):** Replaced premature `highestVerifiedVersionCode` replay blocking with `highestInstalledVersionCode` / `pendingVersionCode` / `lastVerifiedApkSha256`, advancing only after verified `install_success` package/version/cert/DB-integrity checks.
- **Ed25519 Key Continuity (`keygen.mjs`):** Fail-closed verification requiring matching private/public/embedded-Dart keys; refuses silent trust-root replacement; fresh generation requires `--bootstrap-new-trust-root`.
- **Verified LAN Server Startup (`verify-live-server.mjs`, `build-and-publish-lan.sh`):** Checks port conflicts without killing unrelated processes, polls live pinned HTTPS `/status`, verifies Ed25519 manifest signature and APK HEAD/SHA-256 before reporting success.
- **Encrypted Pre-Restore Safety Snapshot (`backup_service.dart`, `backup_restore_screen.dart`):** Atomic AES-256-GCM encrypted `whatmash_pre_restore_safety.whatmash.enc` with verification prior to live DB replacement, auto-cleanup of stale legacy plaintext `.json`, and explicit snapshot delete control.

## 2.1.0+7 — 2026-12-25
### Fixed
- **Real Ziraat Bankası XLSX Import Repair**:
  - Stripped UTF-8 BOM (`\xEF\xBB\xBF`) before XML parsing in `GenericExcelStatementParser` and normalized `t="n"` numeric cells (preserving implicit positional cells and `xl/worksheets/sheet.xml`).
  - Added 5-column Ziraat XLSX header recognition (`Tarih`, `Fiş No`, `Açıklama`, `İşlem Tutarı`, `Bakiye`) + `Hesap Numarası`/`IBAN` metadata extraction.
  - Cleared `missing_currency` uncertainty (only) upon explicit account mapping for currency-less Ziraat exports while preserving currency-conflict blocks.
  - Added newest-first/oldest-first running-balance chain validator (`chainMismatchCount`) and inferred opening balance provenance (`inferred_from_oldest_row`).
  - Added missing Turkish fee keywords (`mesaj ucreti`, `bildirim ucreti`, `sms ucreti`, `iletim ucreti`, `masraf`, `vergi`).
  - Replaced bare `batchId/fileId/rowIndex` dedupe key with deterministic account-scoped composite fingerprint so re-imports match 404/404 without collapsing legitimate shared `Fiş No` fee rows.
  - Excluded `bankFee` from transfer matching and tightened heuristic pairing so all 98 Ziraat Virman rows match into 49 exact 1-to-1 transfers (net `0.00 TRY`, 0 false positives).
- **Idempotent Schema Migrations**: Added `_addColumnIfMissing` checking `PRAGMA table_info` in `AppDatabase.runMigrations` so sequential `v1→v6` upgrades never hit duplicate-column errors.
- **LanDiagnosticsScreen Widget Fix**: Replaced `Container` wrapping `SwitchListTile.adaptive` with `Material`.

### Added
- **Drift Schema v6 (36 tables)** & **Backup v6** (v1–v5 backward compatible): opening-balance anchor/provenance/reconciliation/archive columns on `accounts`, void/reversal columns on `transactions`, chain/rollback columns on `statement_import_files`, plus `exchange_rates` and `diagnostic_session_logs`.
- **Centralized `BalanceService`**: Single source of truth across `BankAccountRepository`, `ReportService`, and `WidgetSyncService`, supporting effective `openingBalanceDate` anchors, voided-tx exclusion, Archive/Restore, deletion impact preview, and atomic `rollbackCommittedBatch`.
- **Secure Wi-Fi LAN Diagnostic Session (`/settings/diagnostics`) & Node.js CLI/MCP Bridge (`scripts/lan-diagnostics-bridge/`)**: OFF-by-default, pure-Dart ECDSA P-256 pinned TLS, single-use pairing secret, TTL auto-expiry, rate limits, 11 allowlisted read-only non-PII tools, and persistent session audit log.
- **Offline-First TRY/USD Reference Exchange Rates (`/exchange-rates`)**: Exact `BigInt` scaled-integer arithmetic (`scale = 10000`), TCMB XML fetch & caching, manual override, honest stale warnings, and informational USD total strip on Dashboard.
- **PII-Sanitized Golden Fixtures** (`test/fixtures/ziraat_sanitized/`, 0 PII leaks) + new reports (`FINANCIAL_AUDIT_ROOT_CAUSE.md`, `ZIRAAT_PARSER_REPORT.md`, `LAN_DIAGNOSTICS_SECURITY.md`, `EXCHANGE_RATE_GUIDE.md`).

## 2.0.0+6 — 2026-12-25
### Added
- **Drift Schema v5** (34 tables, additive migration from v4 with 9 Drift indexes + 2 composite `transactions` indexes): `budgets`, `budget_periods`, `calendar_events`, `savings_goals`, `savings_contributions`, `receipt_attachments`, `transaction_allocations`, `monthly_review_snapshots`.
- **Monthly Budget Management (`/budgets`)**: TRY/USD separated category/account limits, 80%/100% alerts (`13000+`), non-negative rollover, split-aware spending, MoM comparisons.
- **Unified Financial & Personal Calendar (`/calendar`)**: Read-only aggregator across Todo, recurring income/expenses, debt installments, subscriptions, confirmed transactions, and custom recurring events (`14000+`). Month-end & leap-year safe.
- **Savings Goals (`/savings`, `/savings/:id`)**: Virtual allocations (balance untouched) and linked-account internal transfers (never expenses), TRY/USD separated, auto-completion & rollback.
- **Offline Financial Insights (`/insights`)**: 9 deterministic local detectors with AR/TR calculation transparency, baselines, supporting IDs, and factual-only subscription reporting.
- **Receipt & Document Manager (`/receipts`)**: App-private storage (`filesEncryptedAtRest = false`), 15 MB cap, SHA-256 verification, native Kotlin `FileProvider` camera capture & bounded `BitmapFactory` `inSampleSize` thumbnails, orphan cleanup, linked-delete confirmation.
- **Split Transactions (`SplitAllocationSheet`)**: Exact minor-unit multi-category allocations on `expense`/`income` transactions (parent affects balance once); split-aware reports, budgets, insights, and reviews.
- **Monthly Financial Review (`/monthly-review`)**: Read-only monthly snapshots with deterministic SHA-256 staleness invalidation and CSV (UTF-8 BOM + formula guard), XLSX (5-sheet OOXML), and PDF (`%PDF-1.4`) exports.
- **Todo Weekly Stats Polish**: Added `TodoRepository.getCompletionStatistics()` (7-day breakdown & recent completed history) and collapsible stats card in `TodoHomeScreen`.
- **Backup v5**: Exports/restores all 34 tables plus receipt attachments (base64 + SHA-256 verified, 50 MB cap) while remaining backward compatible with v1–v4 backups.
- **Quality & Audit Reports**: Added `performance_regression_test.dart`, `tool/profile_audit.dart`, `PERFORMANCE_AUDIT.md`, `SECURITY_AUDIT.md`, `FEATURE_ACCEPTANCE_REPORT.md`, `DATABASE_MIGRATION_REPORT.md`, `MASTER_ROADMAP.md`.

### Security & Hardening
- Added explicit file-size, archive entry count, and uncompressed/decompressed byte caps to XLSX, PDF, and CSV statement parsers (rem. **H-1**).
- Bounded PBKDF2 iterations (`10,000–500,000`), added pre-decode base64 size checks, and tightened `_validateSafeRelativePath` against control characters and `.` segments in `BackupService` (rem. **M-1**, **M-3**).
- Added `RejectedExecutionException` guards around `updateIoExecutor` and cleared all pending permission results in `MainActivity.cleanUpFlutterEngine`.

## 1.4.0+5 — 2026-12-25
### Added
- **Todo — مهامي (Görevlerim) Personal Task Management Module**:
  - Drift schema **v4** migration adding `todo_categories` (10 built-in bilingual categories + unlimited custom categories), indexed `todo_tasks` (`idx_todo_tasks_status_due`, `idx_todo_tasks_category`), and singleton `todo_notification_settings`.
  - Bilingual reusable quick-add suggestions (`lib/core/todo/todo_templates.dart`) plus user-saved custom templates — never auto-creates tasks.
  - Full task lifecycle: custom tasks, descriptions, notes, priority (`low`/`medium`/`high`), 5 statuses (`pending`/`in_progress`/`completed`/`postponed`/`cancelled`), due dates, reminders, quick filters (`today`/`tomorrow`/`thisWeek`/`upcoming`/`all`/`completed`), sorting (`priority`/`dueDate`/`createdAt`), and category archiving preserving history.
  - Local Todo notifications on dedicated channel `whatmash_todo` (IDs `10000`–`12899`): exact reminder, upcoming lead-time, overdue daily reminder, duplicate prevention, auto-cancel on complete/cancel, and deep-link tap opening `/todo/:id`.
  - 5 dedicated Arabic RTL / Turkish LTR Material 3 screens (`/todo`, `/todo/new`, `/todo/:id/edit`, `/todo/:id`, `/todo/categories`, `/todo/settings`).
  - Dashboard **Todo Summary Card** + AppBar checklist shortcut + Settings link — preserving the 5-tab bottom bar, the 3 financial indicators, and the Android home-screen financial widget untouched.
  - `BackupService` v4 exporting all 25 data tables with Todo record validation and backward-compatible restore for v1, v2, and v3 backups.
  - Updated `scripts/build-and-publish-lan.sh` default `DB_SCHEMA_VERSION=4`.

## 1.3.0+4 — 2026-12-25
- Multi-Bank, Multi-Account Statement Import & Financial Reconciliation (Drift v3, 8 modular parsers, duplicate/transfer/reconciliation/pattern engines, 6-step wizard, Backup v3).

## 1.2.0+3 — 2026-12-25
- Secure LAN Auto-Update System (one-command publisher, read-only pinned HTTPS LAN server, mDNS/NSD discovery, Ed25519 manifest signing, `PackageInstaller`, `Settings → Developer Updates`).

## 1.1.0+2 — 2026-12-25
- Three Separate Financial Indicators, recurring income/expenses, subscription management, Drift v2, Android Home Screen Summary Widget.

## 1.0.0+1 — 2026-12-25
- Initial offline-first personal finance & debt management Android app (`com.whatmash.app`).
