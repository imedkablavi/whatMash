# WhatMash — Database Migration & Backup Validation Report

**Current Schema Version:** `v6`  
**Total Tables:** `36` (additive evolution from `v1` 13 tables → `v2` 18 → `v3` 23 → `v4` 26 → `v5` 34 → `v6` 36)  
**Foreign Keys:** Enforced (`PRAGMA foreign_keys = ON`)  
**Journal Mode:** `WAL`

## 1. Additive Migration History

| Step | Version | Added Tables / Columns / Indexes | Data Loss Risk |
|---|---|---|---|
| Create | `v1` | `banks`, `accounts`, `categories`, `transactions`, `transfers`, `debts`, `debt_installments`, `debt_payments`, `notification_rules`, `monitored_bank_senders`, `pending_bank_suggestions`, `app_settings`, `database_migrations` | None (initial schema) |
| Upgrade | `v1 → v2` | `recurring_income_rules`, `recurring_expense_rules`, `recurring_occurrences`, `subscriptions`, `subscription_billing_periods` | Zero (additive createTable only) |
| Upgrade | `v2 → v3` | `accounts.masked_account_number`, `accounts.account_identifier`, `statement_import_batches`, `statement_import_files`, `statement_import_rows`, `statement_reconciliation_results`, `statement_import_audit_logs` | Zero (nullable columns + additive tables) |
| Upgrade | `v3 → v4` | `todo_categories` (10 seeded defaults), `todo_tasks`, `todo_notification_settings` (singleton row), `idx_todo_tasks_status_due`, `idx_todo_tasks_category` | Zero (additive + idempotent seed) |
| Upgrade | `v4 → v5` | `budgets`, `budget_periods`, `calendar_events`, `savings_goals`, `savings_contributions`, `receipt_attachments`, `transaction_allocations`, `monthly_review_snapshots`, 9 Drift indexes + `idx_transactions_date_type` + `idx_transactions_account_date` | Zero (additive tables & indexes only; no table dropped or altered) |

## 2. Real Temp-File SQLite Migration Verification

- **`v1 → v5`** (`test/widget_and_migration_test.dart`): real temp-file DB at `PRAGMA user_version = 1` upgrades cleanly to `user_version = 5` with `database_migrations = {1, 2, 3, 4, 5}`, zero FK violations, and 100% preserved balances.
- **`v2 → v5`** (`test/statement_import_test.dart`): real temp-file DB at `PRAGMA user_version = 2` upgrades cleanly to `user_version = 5` with `database_migrations = {1, 2, 3, 4, 5}`, zero FK violations, and 100% preserved balances.
- **`v3 → v5`** (`test/todo_test.dart`): real temp-file DB at `PRAGMA user_version = 3` (all 23 tables incl. statement import batches) upgrades cleanly to `user_version = 5`, seeds 10 Todo categories, preserves 100% of financial & import data.
- **`v4 → v5`** (`test/receipts_and_migration_v5_test.dart`): real temp-file DB at `PRAGMA user_version = 4` (all 26 tables populated with realistic multi-bank TRY/USD data, debts, installments, payments, recurring rules, subscriptions, statement imports, and Todo tasks) upgrades to `user_version = 5`:
  - `PRAGMA integrity_check` = **`ok`**
  - `PRAGMA foreign_key_check` = **0 violations**
  - All 8 new v5 tables & indexes created and verified writable/queryable
  - Measured migration duration (`test/performance_regression_test.dart` Scenario E, 500 tx): **`3 ms`**

## 3. Backup Format v5 & Backward Compatibility

- **Format:** `whatmash_backup_v1` (plain JSON) / `whatmash_backup_encrypted_v1` (AES-256-GCM + PBKDF2-HMAC-SHA256 100,000 iterations), `schemaVersion: 5`.
- **Contents:** All 34 tables + optional `attachments` map containing receipt binaries & thumbnails (base64 + per-file SHA-256, 50 MB total cap, strict path-traversal rejection).
- **Security Hardening Applied:**
  - PBKDF2 `iterations` bounded to `[10000, 500000]`.
  - Pre-decode base64 size check before allocating decoded bytes.
  - `_validateSafeRelativePath` rejects empty, leading `/`, `..`, `:`, `.` segments, and control characters (`< 0x20`, `0x7F`).
- **Restore Atomicity:** Validates complete JSON, checksum, referential integrity, split-allocation exact-sum invariant, and attachment SHA-256 hashes *before* touching live DB; replaces DB rows inside a single SQLite transaction child-to-parent delete / parent-to-child insert; runs `PRAGMA foreign_key_check` before commit.
- **Backward Compatibility:** Verified automated restore of legacy `schemaVersion = 1`, `2`, `3`, and `4` backups cleanly into `v5` databases.

---

## `v5 → v6` Upgrade (`v2.1.0+7` — 36 Tables)

- **Added Columns (idempotent `_addColumnIfMissing` via `PRAGMA table_info`):**
  - `accounts`: `opening_balance_date`, `opening_balance_source`, `last_reconciled_at`, `last_statement_balance_minor`, `last_statement_balance_date`, `is_archived`.
  - `transactions`: `is_voided`, `voided_at`, `void_reason`, `reversal_of_transaction_id`.
  - `statement_import_files`: `opening_balance_provenance`, `inferred_opening_balance_date`, `chain_mismatch_count`, `rolled_back_at`.
- **Added Tables:** `exchange_rates` (`idx_exchange_rates_pair_pub`), `diagnostic_session_logs` (`idx_diag_logs_session_created`).
- **Real Temp-File Verification (`test/lan_diagnostics_and_exchange_test.dart`):** Upgraded a populated 34-table `v5` SQLite file to `v6` (`user_version = 6`, `migrations = {1,2,3,4,5,6}`, `integrity_check = ok`, `0` FK violations, `36` tables, 100% balances & records preserved).
- **Backup v6:** Plain & AES-256-GCM encrypted round-trip preserves all v6 fields & tables while restoring legacy `v1`–`v5` backups cleanly.
