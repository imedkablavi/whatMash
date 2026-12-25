# WhatMash — Statement Import & Reconciliation Architecture (v1.3.0+4)

WhatMash processes all bank statements strictly offline on the device using a 6-step isolated staging pipeline with zero direct writes to live financial tables during analysis.

## 6-Step Workflow
1. **File Selection:** Pick one or multiple `.csv`, `.xlsx`, `.xls`, or `.pdf` files.
2. **Bank Selection:** Select the issuing bank per file/section (inline Add Bank supported).
3. **Exact Account Selection:** Select the **exact** account inside the bank (inline Add Account supported; never auto-assigned from bank name alone).
4. **Account Identity & Currency Validation:**
   - Compares extracted masked number/IBAN tail and currency against the selected account (and sibling accounts under the same bank).
   - `verified` (matches), `user_confirmed_unverified` (no identifier in statement), or `conflict` (blocks normal commit until corrected).
5. **Isolated Analysis & Preview:** Parses into `statement_import_files` and `statement_import_rows`, runs classification (14 categories), duplicate detection (exact reference + fuzzy ±1 day), cross-account internal transfer matching, balance reconciliation, and recurring pattern suggestions.
6. **Review & Atomic Commit:** Single SQLite transaction (`_db.transaction`) writes approved records; any failure rolls back the entire batch with zero impact on existing data.

## Modular Parser Registry (`lib/core/statements/`)
- `AbstractStatementParser` & `StatementParserRegistry`
- `ZiraatStatementParser`, `YapiKrediStatementParser`, `VakifBankStatementParser`
- `GenericCsvStatementParser` (UTF-8 + Windows-1254 Turkish fallback, `;`/`,`/`\t` auto-detection, manual column remapping over preserved raw rows)
- `GenericExcelStatementParser` (real `.xlsx` via `archive` + `xml`; legacy binary `.xls` flagged honestly as `unsupported_legacy_xls`)
- `PdfStatementParser` (pure Dart `/FlateDecode` text extraction; image-only scanned PDFs flagged honestly as `pdf_scanned` / `scanned_pdf_ocr_unavailable`)

## Key Safety Guarantees
- **No silent guessing:** missing dates or ambiguous amounts/directions are flagged `isUncertain = true`.
- **Bank direction preservation:** credits can never be flipped to expenses (and debits can never be flipped to income) even when description keywords match fee/interest patterns.
- **Duplicate resolution:** side-by-side `EXISTING` vs `IMPORTED` comparison (`keep_existing`, `import_separate`, `exclude_verified_duplicate`) with audit log.
- **Internal transfer isolation:** matched pairs create exactly ONE `Transfers` record (combined balance unchanged, income/expense untouched); single-sided transfers remain `unmatched_candidate` until linked.
- **Opening balance immutability:** statement opening/closing balances are strictly reconciliation references — `accounts.openingBalanceMinor` is never overwritten.
- **Recurring pattern suggestions:** detected across multi-period statements as suggestions only; never auto-created without user confirmation.

## Known Limitations
- **Credit card liabilities:** Accounts support a distinct `credit_card` type with liability-settlement guidance, while dedicated revolving statement/limit/minimum-payment tracking is not modeled separately from the unified ledger.
- **Legacy `.xls` (BIFF/OLE2):** Detected and flagged safely with an honest warning (`unsupported_legacy_xls`); convert to `.xlsx` or `.csv` before importing.
- **Scanned PDFs (OCR):** Image-only PDFs are detected and flagged safely (`scanned_pdf_ocr_unavailable`); no cloud or bulky native ML OCR engine is bundled to keep the APK offline and lightweight.
