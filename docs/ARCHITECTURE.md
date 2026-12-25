# WhatMash — Architecture (v2.1.0+7)

WhatMash follows a clean, layered offline-first architecture tailored for Flutter + Riverpod + Drift + Native Android Kotlin:

```
lib/
├── core/
│   ├── currency.dart                # Minor-unit TRY/USD formatting, parsing, CurrencyTotals
│   ├── errors/app_exception.dart    # Domain exceptions
│   ├── l10n/app_localizations.dart  # Arabic (default, RTL) & Turkish (LTR) dictionary
│   ├── parsers/bank_message_parser.dart
│   ├── recurrence/recurrence_calculator.dart # Month-end/leap-year clamping, equivalents, idempotency keys
│   └── theme/app_theme.dart         # Material 3 light/dark themes
├── data/
│   ├── database/                    # Drift schema v2 (18 tables), v1->v2 migration, seed data
│   └── repositories/                # Bank/Account, Category, Transaction/Transfer, Debt, Recurring, Subscription
├── services/                        # Reports, Notifications, Backup v2 (AES-256-GCM), App Lock, Native Bridge, Monitoring, Widget Sync
├── providers/                       # Riverpod dependency graph, periods (incl. Previous Month), reactive streams
├── router/                          # GoRouter shell (5 tabs) + deep-linked push routes (/income, /expenses, /subscriptions, ...)
├── ui/
│   ├── widgets/                     # Reusable Material 3 RTL-aware financial widgets
│   └── screens/                     # splash, dashboard, accounts, transactions, debts, recurring, subscriptions, categories, reports, settings
├── app.dart                         # Lifecycle maintenance, widget deep-link handling, debounced widget sync
└── main.dart
```

## Native Android Layer (`android/app/src/main/kotlin/com/whatmash/app/`)
- `MainActivity.kt` (`FlutterFragmentActivity`, `launchMode="singleTop"`):
  - `MethodChannel("com.whatmash.app/native")` — timezone, permissions, SMS/notification config sync, `updateWidgetSnapshot`, `consumeInitialRoute`.
  - `EventChannel("com.whatmash.app/bank_events")` — live bank SMS/notification suggestions.
  - `EventChannel("com.whatmash.app/navigation")` — warm-start widget section deep-link routing.
- `WhatMashSummaryWidgetProvider.kt` (`AppWidgetProvider` + `RemoteViews`):
  - Supports responsive 2×2 compact (`widget_whatmash_summary_compact.xml`) and 4×2 full (`widget_whatmash_summary.xml`) layouts based on `OPTION_APPWIDGET_MIN_WIDTH`.
  - Displays `WHATMASH`, period badge, and three independent tiles (**Income**, **Outcome**, **Subscriptions**) with TRY & USD totals.
  - Independent immutable `PendingIntent`s (`FLAG_UPDATE_CURRENT | FLAG_IMMUTABLE`, explicit `ComponentName`): Income → `/income`, Outcome → `/expenses`, Subscriptions → `/subscriptions`, Header → `/`, Refresh button → broadcast `ACTION_WIDGET_REFRESH`.
- `WidgetSnapshotStorage.kt`: app-private `SharedPreferences("whatmash_widget_snapshot")` storing ONLY pre-formatted summary strings (no raw transactions, account numbers, IBANs, or SMS text).
- `MonitoringStorage.kt`, `BankSmsReceiver.kt`, `BankNotificationListenerService.kt`: opt-in OFF-by-default bank message detection.

## Recurring & Subscription Behavior
- **Automatic Mode:** Records a scheduled local financial entry (`source: 'recurring_auto'` or `'subscription_auto'`, `isAutoEntry: true`) on/after the due date using a deterministic unique `idempotencyKey`/`dedupeKey`, clearly badged as a scheduled entry rather than bank charge confirmation.
- **Confirmation Mode (Default):** Creates a `pending` occurrence or `unpaid` billing period without altering account balances until the user explicitly confirms receipt/payment.
- **Catch-up on Restart:** Reopening/resuming the app runs `processDueOccurrences()` and `processDueBillingPeriods()`, catching up missed dates idempotently with zero duplicates.
- **Month-End & Leap-Year Safety:** `RecurrenceCalculator.addMonthsClamped` preserves the original `anchorDay` (e.g., day 31 → Feb 28/29 → Mar 31; Feb 29 leap year → Feb 28 → Feb 29).
- **Widget Synchronization:** `WidgetSyncService` pushes a debounced (300 ms) sanitized snapshot whenever transactions, transfers, recurring entries, subscriptions, billing periods, dashboard period filter, or locale change, plus manual refresh from Settings.

## Secure LAN Auto-Update System (v1.2.0+3)
See [LAN_UPDATE_ARCHITECTURE.md](LAN_UPDATE_ARCHITECTURE.md), [LAN_UPDATE_SETUP.md](LAN_UPDATE_SETUP.md), and [LAN_UPDATE_SECURITY.md](LAN_UPDATE_SECURITY.md) for the complete publisher, mDNS/NSD discovery, TLS cert pinning, Ed25519 manifest verification, `PackageInstaller`, and zero-data-loss update pipeline.

## Statement Import & Reconciliation (v1.3.0+4)
See [STATEMENT_IMPORT_ARCHITECTURE.md](STATEMENT_IMPORT_ARCHITECTURE.md) for the 6-step isolated staging pipeline, modular offline parsers (`lib/core/statements/`), duplicate/transfer/reconciliation/pattern engines (`lib/services/statements/`), and atomic commit guarantees.

## Todo — Personal Task Management (v1.4.0+5)
See [TODO_ARCHITECTURE.md](TODO_ARCHITECTURE.md) for schema v4 tables, reusable bilingual templates, notification ID ranges (`10000`–`12899`), routing (`/todo/*`), and strict financial isolation.

## Product Expansion Modules (v2.0.0+6, Schema v5)
- **Domain Repositories & Services:**
  - `lib/data/repositories/budget_repository.dart` & `split_transaction_repository.dart`
  - `lib/data/repositories/savings_repository.dart`
  - `lib/services/calendar_service.dart` (read-only aggregator across Todo, recurring, debts, subscriptions, transactions, custom events)
  - `lib/services/insights_service.dart` (9 deterministic local detectors)
  - `lib/services/receipt_service.dart` (app-private storage, SHA-256 verification, 15 MB cap, orphan cleanup)
  - `lib/services/monthly_review_service.dart` + `lib/core/export/review_exporter.dart` + `lib/core/export/simple_pdf_writer.dart`
- **Native Android Camera & Bounded Thumbnailing:**
  - `android/app/src/main/res/xml/file_paths.xml` + `androidx.core.content.FileProvider` (`${applicationId}.whatmash.fileprovider`, `exported="false"`, `grantUriPermissions="true"`).
  - `MainActivity.kt` runs `generateImageThumbnail` on dedicated daemon `mediaIoExecutor` with two-pass `BitmapFactory.Options.inSampleSize` decoding and `bitmap.recycle()` in `finally`.
- **Notification ID Ranges (non-overlapping):** Daily `1000+`, Monthly `2000+`, Debt `5000+`, Rec Income `6000+`, Rec Expense `7000+`, Subscriptions `8000+`, Suggestions `9000+`, Update Ready `9950`, Update Failed `9951`, Test `9999`, Todo `10000–12899`, Budgets `13000+`, Calendar `14000+`.
- **Quality & Security Reports:** [PERFORMANCE_AUDIT.md](PERFORMANCE_AUDIT.md), [SECURITY_AUDIT.md](SECURITY_AUDIT.md), [DATABASE_MIGRATION_REPORT.md](DATABASE_MIGRATION_REPORT.md), [FEATURE_ACCEPTANCE_REPORT.md](FEATURE_ACCEPTANCE_REPORT.md), [MASTER_ROADMAP.md](MASTER_ROADMAP.md).

## Financial Data Correctness, LAN Diagnostics & Exchange Rates (v2.1.0+7, Schema v6)
- **Single Source of Truth Balance Layer:** `lib/services/balance_service.dart` computes exact minor-unit balances with optional `opening_balance_date` anchor, excludes voided transactions, and computes reconciliation drift against `last_statement_balance_minor`. `BankAccountRepository`, `ReportService`, and `WidgetSyncService` delegate directly to it.
- **Real Ziraat XLSX Support:** See [ZIRAAT_PARSER_REPORT.md](ZIRAAT_PARSER_REPORT.md) and [FINANCIAL_AUDIT_ROOT_CAUSE.md](FINANCIAL_AUDIT_ROOT_CAUSE.md) for UTF-8 BOM stripping, implicit positional cell decoding, running-balance chain validation, account-scoped composite deduplication, Virman 1-to-1 matching, and atomic `rollbackCommittedBatch`.
- **Secure Wi-Fi LAN Diagnostics:** See [LAN_DIAGNOSTICS_SECURITY.md](LAN_DIAGNOSTICS_SECURITY.md) (`lib/core/diagnostics/ephemeral_tls_cert.dart`, `lib/services/lan_diagnostic_service.dart`, `scripts/lan-diagnostics-bridge/{client,cli,mcp-server,test-bridge}.mjs`).
- **TRY/USD Reference Exchange Rates:** See [EXCHANGE_RATE_GUIDE.md](EXCHANGE_RATE_GUIDE.md) (`lib/services/exchange_rate_service.dart`, `/exchange-rates`, Dashboard informational USD strip).
