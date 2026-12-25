# WhatMash — TRY/USD Reference Exchange-Rate Guide (`v2.1.0+7`)

## Purpose & Accounting Guarantees
WhatMash strictly separates Turkish Lira (`TRY`) and US Dollar (`USD`) balances across every ledger, report, budget, savings goal, and widget. The new Reference Exchange-Rate module (`lib/services/exchange_rate_service.dart`, route `/exchange-rates`) provides:
- **TRY ↔ USD offline converter** using exact `BigInt` scaled-integer arithmetic (`rate * 10000`, symmetric half-up rounding, zero floating-point drift).
- **Official TCMB reference-rate fetch** (`https://www.tcmb.gov.tr/kurlar/today.xml`, explicit user tap only, 10s timeout, 2 MB cap, defaults to `ForexSelling` while preserving buying/selling/banknote metadata).
- **Manual rate override** with custom source label, effective date, and notes.
- **Honest stale-rate warnings:** Cached DB rates are ALWAYS flagged `isCachedOffline = true` (never presented as live). TCMB rates are marked stale if fetched >24h ago or published >3d ago (weekend-friendly); manual overrides are marked stale if published >7d ago.
- **Informational Total Assets in USD:** Displayed on the Dashboard Hero card below the separate TRY and USD totals, clearly labeled informational with rate, source, published date, and stale warning badge. **Never modifies any account balance or historical transaction.**

## Database Persistence
Stored in `exchange_rates` (Schema `v6`, index `idx_exchange_rates_pair_pub`), keeping full history of prior rates while marking one active USD/TRY rate. Included in `BackupService` `v6` plain and AES-256-GCM encrypted backups.
