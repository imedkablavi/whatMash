# WhatMash — Feature Acceptance Report (`v2.0.0+6`)

**Date:** 2026-12-25  
**Package:** `com.whatmash.app`  
**Version:** `2.0.0+6` | **Database Schema:** `v5` (34 tables)  
**Test Results:** `flutter analyze` → **0 issues** | `flutter test` → **196/196 passed** (15 test files, 0 failures)

## 1. Eight Approved Expansion Modules

| # | Module | DB Tables | Core Engine | UI Route(s) | Key Invariants Verified | Automated Tests |
|---|---|---|---|---|---|---|
| 1 | Todo & Personal Tasks | `todo_categories`, `todo_tasks`, `todo_notification_settings` | `TodoRepository` (incl. `getCompletionStatistics`) | `/todo`, `/todo/new`, `/todo/:id`, `/todo/categories`, `/todo/settings` | Isolated from finance; completed/cancelled suppress notifications; 7-day stats & history | `todo_test.dart` (14), `calendar_and_savings_test.dart` |
| 2 | Monthly Budgets | `budgets`, `budget_periods` | `BudgetRepository` | `/budgets` | Planning limit only; confirmed expenses only; excludes transfers/debt/unconfirmed recurring; split-aware; 80%/100% thresholds; non-negative rollover; TRY/USD separated | `budgets_and_splits_test.dart` (10) |
| 3 | Unified Calendar | `calendar_events` | `CalendarService` | `/calendar` | Read-only aggregator across Todo, Recurring, Debts, Subscriptions, Confirmed Txs, Custom Events; month-end & leap-year safe; deduplicated against confirmed records | `calendar_and_savings_test.dart` (7) |
| 4 | Savings Goals | `savings_goals`, `savings_contributions` | `SavingsRepository` | `/savings`, `/savings/:id` | NEVER creates an expense tx; virtual keeps bank balance unchanged; linked_account uses atomic internal transfer; auto-completion & rollback; TRY/USD separated | `calendar_and_savings_test.dart` (6) |
| 5 | Offline Financial Insights | — (read-only) | `InsightsService` | `/insights` | 100% local deterministic rules; cites supporting tx IDs, formulas, date range, baseline, confidence & coverage; never claims a subscription is unused | `insights_and_review_test.dart` (8) |
| 6 | Receipt & Document Manager | `receipt_attachments` | `ReceiptService` + Kotlin `FileProvider` | `/receipts` + `TransactionFormScreen` attach | 15 MB cap; allowed ext; SHA-256 verify; canonical sandbox traversal check; bounded `cacheWidth: 240` + background `inSampleSize` thumbnail; orphan cleanup; linked-delete confirm; honest `filesEncryptedAtRest = false` | `receipts_and_migration_v5_test.dart` (6) |
| 7 | Split Transactions | `transaction_allocations` | `SplitTransactionRepository` | `SplitAllocationSheet` in `TransactionFormScreen` | One authoritative parent affecting balance once; exact minor-unit sum validation; rejects debt repayment/collection; split-aware reports/budgets/insights/reviews | `budgets_and_splits_test.dart` (5) |
| 8 | Monthly Financial Review | `monthly_review_snapshots` | `MonthlyReviewService` + `ReviewExporter` + `SimplePdfDocument` | `/monthly-review` | Read-only; deterministic SHA-256 staleness invalidation; TRY/USD separated; CSV (UTF-8 BOM + formula guard), XLSX (5-sheet OOXML), PDF (`%PDF-1.4`) export | `insights_and_review_test.dart` (6) |

## 2. Regression Coverage (Existing `v1.0.0–v1.4.0` Capabilities)

- **Core Banks, Accounts, Transactions, Transfers, Debts, Installments:** `database_and_integrity_test.dart` (19/19 passed)
- **Reports, Migrations & Encrypted Backup:** `reports_and_backup_test.dart` (7/7 passed)
- **Monitoring & Local Notifications:** `monitoring_and_notifications_test.dart` (11/11 passed)
- **Recurring Income & Expenses:** `recurring_finance_test.dart` (14/14 passed)
- **Subscriptions:** `subscriptions_test.dart` (9/9 passed)
- **Widget Sync & v1→v2 Migration:** `widget_and_migration_test.dart` (9/9 passed)
- **Secure LAN Auto-Update System:** `lan_update_test.dart` (31/31 passed)
- **Multi-Bank Statement Import & Reconciliation:** `statement_import_test.dart` (23/23 passed)
- **Widget Smoke (AR RTL + TR LTR, all routes):** `widget_smoke_test.dart` (2/2 passed)
- **Performance & Memory Regression Harness:** `performance_regression_test.dart` (5/5 passed)

## 3. Audit & Security Hardening Status

- **Static Dart & Kotlin Lifecycle Audit:** 0 missing `dispose()`/`cancel()` across 50 UI files (55 State classes, 75 resource fields); defensive Kotlin hardening applied in `MainActivity.kt` (`RejectedExecutionException` guards + clearing pending results in `cleanUpFlutterEngine`). See [PERFORMANCE_AUDIT.md](PERFORMANCE_AUDIT.md).
- **Security & Privacy Audit:** 0 Critical findings. High finding **H-1** (statement parser size/decompression limits) and Medium findings **M-1** (PBKDF2 iterations cap) & **M-3** (pre-decode base64 cap + strict control-char/`.` path validation) remediated immediately post-audit. See [SECURITY_AUDIT.md](SECURITY_AUDIT.md).

## 4. Honest Platform Limitations

- **No Physical Android Device or Emulator Attached:** Hardware-level tests (`adb shell dumpsys meminfo/gfxinfo/batterystats`, launcher widget drag/tap, real camera intent capture, on-device LAN update install prompt) are **NOT TESTED**.
- **At-Rest File Encryption:** `whatmash.db` and `receipts/` files rely on Android app-private sandbox storage; AES-256-GCM authenticated encryption applies to user-controlled encrypted backups.
- **PDF Non-Latin Glyphs:** Pure-Dart PDF 1.4 export uses standard Type1 Helvetica (ASCII-safe transliteration for Turkish characters, `?` fallback for Arabic glyphs). CSV (UTF-8 BOM) and XLSX (`inlineStr`) preserve full Arabic & Turkish UTF-8 text.
