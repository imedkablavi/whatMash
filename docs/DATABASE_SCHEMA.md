# WhatMash — Database Schema (Drift / SQLite)

Schema version: **6** (`PRAGMA foreign_keys = ON`, `PRAGMA journal_mode = WAL`, **36 tables**).

## Schema v1–v4 Tables (26 tables — preserved intact)
- **v1 (13):** `banks`, `accounts` (extended in v3 with nullable `masked_account_number` & `account_identifier`), `categories`, `transactions` (extended in v5 with composite indexes `idx_transactions_date_type` & `idx_transactions_account_date`), `transfers`, `debts`, `debt_installments`, `debt_payments`, `notification_rules`, `monitored_bank_senders`, `pending_bank_suggestions`, `app_settings`, `database_migrations`.
- **v2 (5):** `recurring_income_rules`, `recurring_expense_rules`, `recurring_occurrences`, `subscriptions`, `subscription_billing_periods`.
- **v3 (5):** `statement_import_batches`, `statement_import_files`, `statement_import_rows`, `statement_reconciliation_results`, `statement_import_audit_logs`.
- **v4 (3):** `todo_categories` (10 seeded defaults), `todo_tasks` (`idx_todo_tasks_status_due`, `idx_todo_tasks_category`), `todo_notification_settings` (singleton row).

## Schema v5 Tables (8 new tables — additive)
27. **`budgets`**: Monthly TRY/USD planning limits (`id`, `name`, `category_id` FK setNull, `account_id` FK setNull, `currency`, `limit_minor`, `warning_threshold_percent`, `rollover_enabled`, `is_active`, `notes`, `created_at`, `updated_at`). Index: `idx_budgets_active_curr`.
28. **`budget_periods`**: Period rollover & alert-sent state (`id`, `budget_id` FK cascade, `year`, `month`, `base_limit_minor`, `rollover_minor`, `effective_limit_minor`, `alert_80_sent_at`, `alert_100_sent_at`, `created_at`, unique `{budget_id, year, month}`). Index: `idx_budget_periods_ym`.
29. **`calendar_events`**: Custom recurring/personal events (`id`, `title`, `description`, `event_type`, `start_at`, `end_at`, `is_all_day`, `recurrence`, `anchor_day`, `reminder_minutes_before`, `color_hex`, `status`, `notes`, `created_at`, `updated_at`). Index: `idx_calendar_events_start`.
30. **`savings_goals`**: Virtual or linked-account goals (`id`, `name`, `target_amount_minor`, `currency`, `target_date`, `allocation_mode`, `linked_account_id` FK setNull, `status`, `icon_name`, `color_hex`, `notes`, `created_at`, `updated_at`). Index: `idx_savings_goals_status_curr`.
31. **`savings_contributions`**: Virtual allocations or linked internal transfers (`id`, `goal_id` FK cascade, `kind`, `amount_minor`, `currency`, `contribution_date`, `contribution_mode`, `transfer_id` FK setNull, `notes`, `created_at`). Index: `idx_savings_contrib_goal_date`.
32. **`receipt_attachments`**: App-private receipt/PDF metadata & SHA-256 hashes (`id`, `transaction_id` FK setNull, `category_id` FK setNull, `file_name`, `mime_type`, `relative_path`, `thumbnail_relative_path`, `file_size_bytes`, `sha256`, `receipt_date`, `notes`, `created_at`, `updated_at`). Indexes: `idx_receipts_tx`, `idx_receipts_cat_date`.
33. **`transaction_allocations`**: Split transaction child lines whose sum equals parent `amount_minor` (`id`, `transaction_id` FK cascade, `category_id` FK, `amount_minor`, `currency`, `notes`, `created_at`, `updated_at`). Indexes: `idx_allocations_tx`, `idx_allocations_cat`.
34. **`monthly_review_snapshots`**: Cached read-only monthly reviews with deterministic staleness fingerprint (`id`, `year`, `month`, `payload_json`, `data_fingerprint`, `is_outdated`, `generated_at`, unique `{year, month}`).

## Schema v6 Additions (Additive Columns + 2 New Tables)
- **`accounts` (+6 cols):** `opening_balance_date`, `opening_balance_source` (`manual`|`bank_confirmed`|`inferred_statement`), `last_reconciled_at`, `last_statement_balance_minor`, `last_statement_balance_date`, `is_archived`.
- **`transactions` (+4 cols):** `is_voided`, `voided_at`, `void_reason`, `reversal_of_transaction_id`.
- **`statement_import_files` (+4 cols):** `opening_balance_provenance`, `inferred_opening_balance_date`, `chain_mismatch_count`, `rolled_back_at`.
35. **`exchange_rates`**: Cached TCMB/manual USD↔TRY reference rates using scaled integers (`rate_scaled_10000`, `buying_rate_scaled_10000`, `selling_rate_scaled_10000`, `source`, `rate_type`, `published_date`, `fetched_at`, `is_manual_override`, `is_active`, `notes`, `created_at`). Index: `idx_exchange_rates_pair_pub`.
36. **`diagnostic_session_logs`**: Audit log for opt-in local LAN diagnostic sessions (`id`, `session_id`, `event_type`, `client_info`, `tool_name`, `scope`, `details_json`, `created_at`). Index: `idx_diag_logs_session_created`.

## Migrations & Backup Compatibility
- **v1 → v2 → v3 → v4 → v5 → v6** runs non-destructively inside `AppDatabase.runMigrations` using idempotent `_addColumnIfMissing(...)`, verified with temp-file SQLite migration tests (`v1→v6`, `v2→v6`, `v3→v6`, `v4→v6`, `v5→v6`). See [DATABASE_MIGRATION_REPORT.md](DATABASE_MIGRATION_REPORT.md).
- `BackupService` exports `schemaVersion: 6` (all 36 tables + optional `attachments` binary map with SHA-256 & 50 MB cap, plain & AES-256-GCM encrypted) and restores legacy `v1`–`v5` backups cleanly.
