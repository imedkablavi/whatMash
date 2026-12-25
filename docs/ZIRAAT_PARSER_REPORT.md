# WhatMash — Ziraat Bankası XLSX Parser & Golden Fixture Report (`v2.1.0+7`)

## Actual Supplied Workbook Structure (Verified Read-Only, Zero PII Stored)
All 5 local Ziraat statement workbooks (excluded from Git; sanitized equivalents are checked into `test/fixtures/ziraat_sanitized/`) share:
- Single worksheet named `Hesap hareketleri` at **`xl/worksheets/sheet.xml`** (not `sheet1.xml`).
- **UTF-8 BOM (`\xEF\xBB\xBF`)** prefixing `xl/workbook.xml`, `xl/_rels/workbook.xml.rels`, and `xl/worksheets/sheet.xml`.
- **Implicit positional cells** (`row@r` and `c@r` omitted); blank cells preserved in XML to keep column offsets exact.
- Preamble metadata: `Hesap Numarası` & `IBAN` label in column 0, value in column 2 (column 3); **no literal `TRY`/`TL` text** in preamble.
- Header row at index 11: `Tarih`, `Fiş No`, `Açıklama`, `İşlem Tutarı`, `Bakiye`.
- Newest-first transaction rows with `dd.MM.yyyy` dates, signed numeric (`t="n"`) amounts, and numeric running balances (`newer.balance == older.balance + newer.amount` in exact kuruş integer math).

## PII-Sanitized Golden Fixtures (`test/fixtures/ziraat_sanitized/`)
Generated deterministically with **0 PII leaks** (verified against all 12 unique header PII tokens):
- `ziraat_5001.xlsx` (`6,450 B`)
- `ziraat_5007.xlsx` (`3,666 B`)
- `ziraat_5002.xlsx` (`3,440 B`)
- `ziraat_5005.xlsx` (`3,697 B`)
- `ziraat_5008.xlsx` (`2,999 B`)

## Golden Reconciliation Results (Exact Integer Kuruş)

| Account Suffix | Transactions | Chain Mismatches | Latest Balance | Inferred Opening |
|---|---:|---:|---:|---:|
| `5001` | 216 | 0 | `1,537.78 TRY` | `58.98 TRY` |
| `5007` | 58 | 0 | `0.00 TRY` | `571.61 TRY` |
| `5002` | 46 | 0 | `0.00 TRY` | `305.81 TRY` |
| `5005` | 63 | 0 | `0.00 TRY` | `0.00 TRY` |
| `5008` | 21 | 0 | `0.00 TRY` | `6,100.20 TRY` |
| **TOTAL** | **404** | **0** | **`1,537.78 TRY`** | **`7,036.60 TRY`** |

- **Credits:** `+233,092.58 TRY` (`23309258` kuruş)
- **Debits:** `-238,591.40 TRY` (`-23859140` kuruş)
- **Net Movement:** `-5,498.82 TRY` (`-549882` kuruş)
- **Check:** `7,036.60 + (-5,498.82) = 1,537.78 TRY` (exact match!)
- **Virman Internal Transfers:** `98` rows → **`49` exact 1-to-1 pairs** (same date, opposing amount, same `Fiş No`, net `0.00 TRY`, `0` false positives).
- **Shared `Fiş No` Fee Groups:** `37` groups preserved intact (main movement + commission + BSMV + message fee).
- **Committed Counts:** `306` transactions + `49` internal transfers = `404` source rows accounted for.
- **Re-Import Deduplication:** `404 / 404` flagged as `exact_reference`; re-commit adds `0` duplicate records.
- **Original Local Workbooks:** Verified identical numeric totals directly in `test/ziraat_golden_import_test.dart` without printing or copying any PII.
