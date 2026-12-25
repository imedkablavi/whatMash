# WhatMash — Master Expansion Roadmap (`v1.0.0` → `v2.1.2`)

**Package:** `com.whatmash.app`  
**Current Release:** `v2.1.2+9`  
**Current Database Schema:** `v6` (36 tables, additive migrations `v1 → v2 → v3 → v4 → v5 → v6`)  
**Offline Status:** Core application 100% offline-first; zero cloud backend, zero analytics, zero remote AI APIs.

## Completed Feature Programs

| Phase / Version | Schema | Module | Status |
|---|---|---|---|
| `v1.0.0+1` | v1 (13 tables) | Core Banks, Multi-Account, TRY/USD Minor Units, Income/Expense/Transfer, Debts & Installments, Spending Groups, Reports, Notifications, Opt-in SMS/Notification Listener, Encrypted Backup, App Lock, AR RTL + TR LTR | **Complete** |
| `v1.1.0+2` | v2 (18 tables) | Three Financial Indicators (`Income`, `Outcome`, `Subscriptions`), Recurring Income/Expense Engine, Subscription Manager, Real Android Home Screen Widget (`4×2` & `2×2`, 3 independent `PendingIntent`s) | **Complete** |
| `v1.2.0+3` | v2 (18 tables) | Secure LAN Auto-Update System (mDNS/NSD, Ed25519 Manifest Signing, TLS Pinning, APK Cert Matching, `PackageInstaller`, Atomic Publisher) | **Complete** |
| `v1.3.0+4` | v3 (23 tables) | Multi-Bank / Multi-Account Statement Import & Financial Reconciliation (8 offline parsers, staging tables, duplicate detection, internal transfer matching, balance reconciliation, atomic commit) | **Complete** |
| `v1.4.0+5` | v4 (26 tables) | Module #1: Todo & Personal Task Management (`todo_categories`, `todo_tasks`, `todo_notification_settings`, reminders IDs `10000–12899`) | **Complete** |
| `v2.0.0+6` | v5 (34 tables) | Modules #2–#8: Monthly Budgets, Unified Calendar, Savings Goals, Offline Financial Insights, Receipt & Document Manager, Split Transactions, Monthly Financial Review + Todo weekly stats + Android native camera/thumbnail `FileProvider` + Performance/Memory/Security Audits | **Complete** |
| `v2.1.0+7` | v6 (36 tables) | Ziraat Bankası XLSX import repair (UTF-8 BOM, implicit cells, Virman pairs, composite dedupe), centralized `BalanceService`, Archive/Restore/Void/Reversal, Secure LAN Diagnostics & Node.js bridge, TRY/USD Exchange Rates (`TCMB`) | **Complete** |
| `v2.1.1+8` | v6 (36 tables) | Phase 1 Engineering Remediation: transfer approval bypass guard, opening-balance deletion protection & bank reassignment lock, future opening-balance date validation, voided duplicate & SQLite `dedupe_key` release fix, bounded XLSX/PDF/CSV parsers & sequential picker, retryable LAN update state, fail-closed Ed25519 key continuity, live HTTPS server startup verification, encrypted atomic pre-restore safety snapshot | **Complete** |
| `v2.1.2+9` | v6 (36 tables) | Final Comprehensive QA & System Hardening: Android `PackageInstaller.STATUS_*` mapping (`STATUS_FAILURE_TIMEOUT = 8`), structured `AppDiagnosticError` & `DiagnosticErrorCard`, Dashboard account context & voided-total fix, strict `MoneyFormatter`, `BalanceService` future-dated separation, Red-Team `H1`–`H6`/`M1`–`M6` fixes | **Complete (not hardware-verified)** |

## Approved Expansion Modules Verification

1. **Todo & Personal Task Management** — Implemented in `v1.4.0+5`, enhanced in `v2.0.0+6` with `getCompletionStatistics()` (7-day breakdown & recent completed history card).
2. **Monthly Budget Management** — `budgets`, `budget_periods`, `BudgetRepository`, `BudgetsScreen` (`/budgets`), Budget alerts (`13000+`).
3. **Unified Financial & Personal Calendar** — `calendar_events`, `CalendarService`, `CalendarScreen` (`/calendar`), Calendar reminders (`14000+`).
4. **Savings Goals** — `savings_goals`, `savings_contributions`, `SavingsRepository`, `SavingsScreen` (`/savings`), `SavingsDetailScreen` (`/savings/:id`).
5. **Offline Financial Insights** — `InsightsService` (9 deterministic detectors with full AR/TR calculation transparency), `InsightsScreen` (`/insights`).
6. **Receipt & Document Manager** — `receipt_attachments`, `ReceiptService`, native Kotlin `FileProvider` camera capture & bounded `BitmapFactory` thumbnailing, `ReceiptsScreen` (`/receipts`).
7. **Split Transactions** — `transaction_allocations`, `SplitTransactionRepository`, split-aware `ReportService` / `BudgetRepository` / `InsightsService` / `MonthlyReviewService`, `SplitAllocationSheet` integrated in `TransactionFormScreen`.
8. **Monthly Financial Review** — `monthly_review_snapshots`, `MonthlyReviewService` (staleness fingerprint invalidation), pure-Dart `SimplePdfDocument` + `ReviewExporter` (CSV UTF-8 BOM, XLSX OOXML, PDF 1.4), `MonthlyReviewScreen` (`/monthly-review`).

## Not Applicable / Deferred by Environment

- Physical Android device & emulator profiling (`adb shell dumpsys meminfo/gfxinfo/batterystats`, real launcher widget tap verification, physical camera capture, LAN update install on hardware): **NOT TESTED** (no attached device or emulator on build workstation).
- On-device OCR for scanned image-only PDF bank statements: honestly reported as `scanned_pdf_ocr_unavailable` (no OCR engine bundled).
- Individual at-rest encryption for SQLite DB & receipt files: relies on Android OS app-private sandbox storage; user-controlled AES-256-GCM applies to encrypted backups.
