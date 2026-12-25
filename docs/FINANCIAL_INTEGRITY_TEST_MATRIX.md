# WhatMash — Financial Integrity Test Matrix (`v2.1.2+9`)

| Area | Scenario | Expected Invariant | Automated Suite | Status |
|---|---|---|---|---|
| **Opening Balance** | `28.00 TRY` anchor, zero transactions | Stored as `2800` minor units; deletion blocked; archive recommended | `test/phase1_ledger_safety_test.dart`, `test/comprehensive_ledger_and_clean_start_test.dart` | **PASS** |
| **Opening Balance Date** | Past / Today / Future (local & UTC) | Past & today accepted; future rejected (`future_opening_balance_date`) without shifting | `test/phase1_ledger_safety_test.dart` | **PASS** |
| **Core Arithmetic** | `1,000.00 + 125.50 - 25.25 - 100.00` | Exact `1,000.25 TRY` (`100025` minor units) | `test/comprehensive_ledger_and_clean_start_test.dart` | **PASS** |
| **Edit / Void / Delete** | Edit `100.00 → 80.00`, void, delete | Balance `1,020.25 TRY`; voided excluded from `BalanceService`, `DashboardScreen`, `ReportService`, `WidgetSyncService` | `test/comprehensive_ledger_and_clean_start_test.dart` | **PASS** |
| **Protected Debt Tx** | Edit/void/delete debt repayment | Throws `ProtectedEntityException` | `test/comprehensive_ledger_and_clean_start_test.dart` | **PASS** |
| **Transfers** | Same-bank & cross-bank transfers | Reduces source, increases destination; zero effect on combined owned assets & income/expense | `test/comprehensive_ledger_and_clean_start_test.dart` | **PASS** |
| **Currency Separation** | TRY & USD independent | Never silently added together; display conversion never mutates stored balances | `test/comprehensive_ledger_and_clean_start_test.dart`, `test/balance_and_account_safety_test.dart` | **PASS** |
| **Future-Dated Entries** | Tx after end-of-today | Excluded from `currentBalanceMinor`; tracked in `futureScheduledDeltaMinor` / `projectedBalanceMinor` | `test/comprehensive_ledger_and_clean_start_test.dart` | **PASS** |
| **Money Parsing** | `1,250`, `1.250`, `12.3456`, `0.123`, Arabic/Persian | Ambiguous & excess precision rejected by default; pure integer formatting up to `90,000,000,000,000.01` | `test/money_parsing_and_dashboard_ux_test.dart`, `test/red_team_regression_test.dart` | **PASS** |
| **Dashboard Account UX** | Quick action while viewing `5001`, null, stale ID | Passes `accountId` / `sourceAccountId`; zero silent fallback; shows Bank · Account · Masked · Currency | `test/money_parsing_and_dashboard_ux_test.dart` | **PASS** |
| **Bank Lock & Deletion** | Reassign bank w/ history; delete bank w/ opening-only acc | Reassignment blocked (`account_bank_locked`); bank deletion blocked (`bank_has_records`) | `test/phase1_ledger_safety_test.dart` | **PASS** |
| **Ziraat Golden Fixtures** | 5 sanitized workbooks (`5001/5007/5002/5005/5008`) | `404` rows, `0` chain mismatches, `1,537.78 TRY` latest, `7,036.60 TRY` inferred open, `49` Virman pairs, `37` fee groups, `404/404` dedupe | `test/ziraat_golden_import_test.dart` | **PASS** |
| **Void + Re-import** | Void imported Ziraat row & re-import | `dedupe_key` suffixed `__voided_<id>`; active replacement imported; audit preserved; exact balance restored | `test/ziraat_golden_import_test.dart`, `test/phase1_import_remediation_test.dart` | **PASS** |
| **Transfer Pair Guard** | 10 bypass scenarios + reclassification | Both legs must be explicitly approved, mutual, same currency, non-conflict, non-reversal, duplicate-resolved | `test/phase1_import_remediation_test.dart` | **PASS** |
| **Disk Restart Parity** | Close & reopen temp SQLite file | Raw DB rows == `BalanceService` == `ReportService` == `WidgetSyncService` | `test/comprehensive_ledger_and_clean_start_test.dart` | **PASS** |
