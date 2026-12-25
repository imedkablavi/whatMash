# WhatMash — Implementation Roadmap

## v1.0.0+1 — Core Finance & Debt Manager (Completed)
- [x] Offline-first finance core (`TRY`/`USD`), Drift v1, Arabic RTL / Turkish LTR, banks/accounts, transactions/transfers, debts/installments, categories, reports, notifications, opt-in SMS/Notification monitoring, encrypted backups, PIN/biometric lock.

## v1.1.0+2 — Recurring Finance, Subscriptions & Widget (Completed)
- [x] Three Separate Financial Indicators, recurring income/expenses, subscription management, Drift v2 migration, Android home-screen summary widget (`4×2` / `2×2` with 3 independent click targets).

## v1.2.0+3 — Secure LAN Auto-Update System (Completed)
- [x] One-command publisher, read-only pinned HTTPS LAN server, mDNS/NSD discovery, Ed25519 manifest signing, `PackageInstaller`, encrypted pre-update backup, `Settings → Developer Updates`.

## v1.3.0+4 — Multi-Bank Statement Import & Reconciliation (Completed)
- [x] Drift v3 isolated staging schema, 8 modular offline parsers (Ziraat, Yapı Kredi, VakıfBank, CSV, XLSX, FlateDecode text PDF), 14 classifications, duplicate detection, transfer matching, balance reconciliation, recurring suggestions, atomic commit, 22 QA scenarios.

## v1.4.0+5 — Todo & Personal Task Management Module (Completed)
- [x] Drift v4 schema (`todo_categories`, indexed `todo_tasks`, `todo_notification_settings`) + idempotent seeding of 10 built-in bilingual categories
- [x] Bilingual reusable quick-add suggestion templates (`TodoBuiltInTemplates` + custom templates)
- [x] `TodoRepository` (strictly isolated from all financial tables)
- [x] `NotificationService` Todo reminder integration (IDs `10000`–`12899`, auto-cancel on complete/cancel, tap-to-open `/todo/:id`)
- [x] `BackupService` v4 (validates Todo records; backward-compatible restore for v1/v2/v3)
- [x] 5 dedicated RTL/LTR Todo screens + Dashboard Todo Summary Card & AppBar shortcut + Settings link (no 6th bottom tab)
- [x] Comprehensive QA suite (`test/todo_test.dart` + migration & smoke updates — 138 tests passing)
- [x] Signed release APK `v1.4.0+5` published atomically to `lan_dev` channel
- [x] Documentation (`TODO_ARCHITECTURE.md` + updated core docs)

## v2.0.0+6 — Full Product Expansion & Quality Audit (Completed)
- [x] Drift v5 additive migration (8 new tables, 9 Drift indexes + 2 composite `transactions` indexes; 34 tables total)
- [x] Monthly Budget Management (`BudgetRepository`, `BudgetsScreen`, alerts `13000+`)
- [x] Unified Financial & Personal Calendar (`CalendarService`, `CalendarScreen`, reminders `14000+`)
- [x] Savings Goals (`SavingsRepository`, `SavingsScreen`, `SavingsDetailScreen`)
- [x] Offline Financial Insights (`InsightsService`, `InsightsScreen`)
- [x] Receipt & Document Manager (`ReceiptService`, native Kotlin `FileProvider` camera/thumbnail, `ReceiptsScreen`)
- [x] Split Transactions (`SplitTransactionRepository`, `SplitAllocationSheet`, split-aware reports/budgets/insights/reviews)
- [x] Monthly Financial Review (`MonthlyReviewService`, `SimplePdfDocument`, `ReviewExporter` CSV/XLSX/PDF, `MonthlyReviewScreen`)
- [x] Todo weekly statistics card & `getCompletionStatistics()`
- [x] `BackupService` v5 with SHA-256 attachment embedding/restoration (50 MB cap, v1–v4 compatible)
- [x] Full QA suite (`196/196` passing across 15 test files), static lifecycle leak audit, measured performance harness (`PERFORMANCE_AUDIT.md`), security audit & remediations (`SECURITY_AUDIT.md`)
- [x] Signed release APK `v2.0.0+6` published atomically to `lan_dev` channel
- [x] Documentation (`MASTER_ROADMAP.md`, `FEATURE_ACCEPTANCE_REPORT.md`, `DATABASE_MIGRATION_REPORT.md`, `PERFORMANCE_AUDIT.md`, `SECURITY_AUDIT.md`)

## v2.1.0+7 — Financial Data Correctness, Ziraat XLSX Repair, Secure LAN Diagnostics & Exchange Rates (Completed)
- [x] Verified all 5 real Ziraat Bankası XLSX workbooks (`404` rows, `0` chain mismatches, `1,537.78 TRY` latest, `7,036.60 TRY` inferred opening, `49` exact Virman pairs = `0.00 TRY`, `37` multi-Fiş-No fee groups preserved, `404/404` re-import dedupe)
- [x] PII-sanitized golden fixtures (`test/fixtures/ziraat_sanitized/`, 0 PII leaks)
- [x] Centralized `BalanceService` (single source of truth), opening-balance anchor & provenance, reconciliation warnings, Archive/Restore, deletion impact preview, transaction void/reversal, atomic committed-batch rollback
- [x] Drift v6 additive migration (36 tables, idempotent `_addColumnIfMissing`), Backup v6 (v1–v5 compatible)
- [x] Secure Wi-Fi LAN Diagnostic HTTPS Server (`LanDiagnosticService`, pure-Dart ECDSA P-256 X.509 cert, 11 read-only non-PII tools) + Node.js CLI/MCP companion bridge
- [x] Offline-first TRY/USD Reference Exchange-Rate Engine (`ExchangeRateService`, TCMB XML + manual override + stale warning + informational USD strip)
- [x] Full QA (`226+` Dart tests + `5/5` Node.js bridge tests), signed release APK `v2.1.0+7` published atomically to `lan_dev`
