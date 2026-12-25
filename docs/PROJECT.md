# WhatMash — Project Overview

**WhatMash** is a personal-use, offline-first Android finance, debt, statement reconciliation, and personal task management application built with Flutter, Dart, Material 3, Riverpod, GoRouter, Drift/SQLite, and native Android Kotlin integrations.

**Current Version:** `2.1.0+7` (`com.whatmash.app`) · **Database Schema:** `v6` (36 tables)

## Core Capabilities
- **Multi-bank, multi-account management** (`TRY` / `₺` and `USD` / `$` strictly separated) with centralized `BalanceService`, opening-balance anchor & effective date/provenance, reconciliation mismatch warnings, Archive/Restore (default when history exists), deletion impact preview, traceable transaction void/reversal, optional masked account numbers/IBANs, and `credit_card` account type.
- **Verified Ziraat Bankası XLSX & multi-bank statement import & reconciliation** (`CSV`, `XLSX` incl. UTF-8 BOM & implicit positional cells, text `PDF`, honest warnings for legacy `.xls` & scanned PDFs) with isolated staging, running-balance chain validation, inferred opening balance provenance, 14 classifications (incl. commission/BSMV/message fee), account-scoped composite deduplication, 1-to-1 Virman transfer matching, atomic commit, and safe committed-batch rollback.
- **Three Separate Financial Indicators:** Income (الدخل), Outcome (المصروفات), and Subscriptions (الاشتراكات).
- **Recurring income & expenses** & **Subscription management** (6 frequencies, monthly/annual equivalents, billing periods, pause/cancel lifecycle).
- **Debts & receivables** with installments, partial payments, collections, idempotency, overdue tracking, and audit trail.
- **Todo — مهامي (Personal Task Management):** 10 built-in bilingual categories + custom categories, reusable quick-add suggestions, priorities, 5 statuses, quick filters, sorting, weekly completion statistics & recent completed history, local task notifications (`10000–12899`), and strict isolation from financial records.
- **Monthly Budgets (`/budgets`):** Category/account-specific TRY & USD planning limits, 80%/100% threshold alerts (`13000+`), non-negative rollover, split-aware spending, MoM comparisons.
- **Unified Financial & Personal Calendar (`/calendar`):** Read-only aggregator across Todo, recurring income/expenses, debt installments, subscriptions, confirmed transactions, and custom recurring events (`14000+`).
- **Savings Goals (`/savings`):** Virtual allocations (zero bank balance impact) and linked-account goals (atomic internal transfers, never expenses), strict TRY/USD separation.
- **Offline Financial Insights (`/insights`):** 9 deterministic local detectors with AR/TR calculation transparency, baseline comparisons, supporting record IDs, and confidence/coverage notes.
- **Receipt & Document Manager (`/receipts`):** App-private storage (`filesEncryptedAtRest = false`), 15 MB cap, SHA-256 verification, native Kotlin `FileProvider` camera capture & bounded `inSampleSize` thumbnailing, orphan cleanup, linked-delete confirmation.
- **Split Transactions:** Exact minor-unit multi-category allocations on `expense`/`income` transactions (parent affects balance once; reports/budgets/insights/reviews are split-aware).
- **Monthly Financial Review (`/monthly-review`):** Read-only monthly snapshot with deterministic staleness fingerprint detection and local CSV (UTF-8 BOM), XLSX (5-sheet OOXML), and PDF (`%PDF-1.4`) exports.
- **Custom spending groups**, **Financial reports** (FL Chart), **Local notifications**, optional **SMS & Notification Listener** monitoring (OFF by default), **AES-256-GCM encrypted backups** (v5 with attachments & v1/v2/v3/v4 backward compatibility), and **PIN/biometric app lock**.
- **Real Android Home Screen Summary Widget** (`4×2` / `2×2` responsive `RemoteViews`, 3 independent click targets).
- **Secure LAN Auto-Update System** (`Settings → Developer Updates`, default **Disabled**, mDNS/NSD + TLS pinning + Ed25519 manifest signing + `PackageInstaller`).
- **Arabic-first RTL** interface with **Turkish (`tr`) LTR** support and Material 3 light/dark/system themes.
