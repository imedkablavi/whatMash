# WhatMash

**WhatMash** is an offline-first personal finance, debt, bank statement reconciliation, and personal task management Android application built with Flutter, Dart, Drift/SQLite, and native Android Kotlin integrations.

- **Repository Visibility:** Public GitHub source repository (`https://github.com/imedkablavi/whatMash`) — application runtime data remains strictly local on the device (no backend, no accounts, no telemetry)
- **Package ID:** `com.whatmash.app`
- **Current Version:** `2.1.2+9`
- **Database Schema:** Drift / SQLite `v6` (`36` tables)
- **Primary Currencies:** Turkish Lira (`TRY` / `₺`) and US Dollar (`USD` / `$`) — strictly separated in every ledger, report, budget, savings goal, and widget
- **Interface:** Arabic-first RTL with Turkish (`tr`) LTR localization and Material 3 light/dark/system themes
- **Distribution Model:** Personal-use Android APK with optional local Wi-Fi / LAN developer updates (no backend, no accounts, no telemetry)

---

## 1. Overview

WhatMash is designed for single-user personal finance management without cloud accounts, subscriptions, or remote servers. Core accounting, reporting, debts, recurring rules, subscriptions, statement reconciliation, Todo tasks, budgets, calendar, savings goals, insights, receipts, and monthly reviews all run locally on the device.

Network functionality is strictly **opt-in and off by default**:
- **LAN Developer Updates** (`Settings → Developer Updates`, default **Disabled**).
- **LAN Diagnostic Session** (`Settings → Support & Diagnostics`, default **OFF**, short-lived, read-only, TLS-pinned).
- **TRY/USD Reference Exchange-Rate Fetch** (`GET https://www.tcmb.gov.tr/kurlar/today.xml`, explicit user tap only).

---

## 2. Main Features

- **Multi-Bank & Multi-Account Ledger**
  - Unlimited banks, accounts, and cash wallets per currency (`TRY` / `USD`).
  - Centralized `BalanceService` with explicit opening-balance anchors, effective dates, and source provenance (`manual`, `bank_confirmed`, `inferred`).
  - Archive/restore accounts (default when financial history exists), deletion impact preview, and traceable transaction void/reversal workflows.
- **Transactions & Split Allocations**
  - Income, expense, and paired internal transfers (internal transfers never inflate income or expenses).
  - Exact minor-unit multi-category split allocations on parent transactions (parent affects account balance exactly once).
- **Three Separate Financial Indicators**
  - **Income (`الدخل`)** — actual vs. expected recurring income.
  - **Outcome (`المصروفات`)** — confirmed vs. expected recurring expenses.
  - **Subscriptions (`الاشتراكات`)** — 6 billing frequencies, monthly/annual equivalents, billing periods, pause/cancel lifecycle.
- **Debts & Receivables**
  - Debts owed by you and money owed to you, installment schedules, partial payments, collections, idempotency, and audit history.
- **Multi-Bank Statement Import & Reconciliation**
  - Isolated staging workflow (`CSV`, `XLSX`, text-based `PDF`) with account-identity validation, running-balance chain verification, account-scoped composite deduplication, 1-to-1 `Virman` internal transfer matching, atomic commit, and committed-batch rollback.
  - **Ziraat Bankası** 5-column XLSX parser verified against real workbooks and 5 PII-sanitized golden fixtures (`404` rows, `0` chain mismatches, `49` Virman pairs).
- **Personal Life & Planning Modules**
  - **Todo (`مهامي`)** — 10 bilingual categories + custom categories, quick-add templates, priorities, statuses, local reminders, weekly completion stats.
  - **Monthly Budgets (`/budgets`)** — TRY/USD category and account-specific budgets, 80%/100% threshold alerts, non-negative rollover, split-aware spending.
  - **Unified Calendar (`/calendar`)** — read-only view across Todo, recurring rules, debt installments, subscriptions, transactions, and custom events.
  - **Savings Goals (`/savings`)** — virtual allocations (zero bank balance impact) and linked-account internal transfers.
  - **Offline Financial Insights (`/insights`)** — 9 deterministic local detectors with transparent formulas and supporting record IDs.
  - **Receipt & Document Manager (`/receipts`)** — app-private storage, 15 MB limit, SHA-256 verification, native Kotlin camera capture and bounded thumbnails.
  - **Monthly Financial Review (`/monthly-review`)** — read-only snapshot with staleness detection and local CSV (UTF-8 BOM), XLSX (5-sheet OOXML), and PDF (`%PDF-1.4`) exports.
- **Android Home Screen Widget**
  - Responsive `4×2` / `2×2` `RemoteViews` summary widget with 3 independent click targets (Income, Expenses, Subscriptions).
- **Backups & App Lock**
  - Plain JSON and AES-256-GCM + PBKDF2-HMAC-SHA256 encrypted backups (`v6` with attachments and backward compatibility for `v1`–`v5`).
  - Optional PIN / biometric app lock (`local_auth`).
- **Optional SMS & Notification Listener Monitoring**
  - Strictly OFF by default; allowlisted senders only; creates pending suggestions requiring explicit approval.

---

## 3. Architecture & Technology Stack

| Layer | Technologies |
| :--- | :--- |
| **UI & App** | Flutter (stable), Dart `^3.12.2`, Material 3, RTL/LTR localization (`ar`, `tr`), `fl_chart`, `intl` |
| **State & Routing** | `flutter_riverpod` (`^2.6.1`), `go_router` (`^14.8.1`) |
| **Local Persistence** | `drift` (`^2.26.1`), `sqlite3_flutter_libs`, SQLite schema `v6` (`36` tables), `shared_preferences` (lightweight settings only) |
| **Crypto & Formats** | `cryptography` (AES-256-GCM, Ed25519, PBKDF2), `crypto` (SHA-256), `archive`, `xml` |
| **Device Integrations** | `flutter_local_notifications`, `timezone`, `local_auth`, `file_picker`, `share_plus` |
| **Android Native (Kotlin)** | MethodChannels, `AppWidgetProvider` (`WhatMashSummaryWidgetProvider`), `NsdManager`, `PackageInstaller`, `FileProvider`, bounded thumbnailing, optional SMS/NotificationListener receivers |
| **Companion LAN Tools** | Zero-dependency Node.js ESM (`scripts/lan-update-server/`, `scripts/lan-diagnostics-bridge/` CLI & MCP stdio server) |

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/PROJECT.md](docs/PROJECT.md) for module boundaries and data-flow diagrams.

---

## 4. Installation Requirements

- **Flutter SDK:** stable channel (verified with Flutter `3.44.2`)
- **Dart SDK:** `^3.12.2`
- **Java / JDK:** **JDK 17** required for Android Gradle builds
- **Android SDK:** `minSdk 24` (Android 7.0), `targetSdk 35` (Android 15), `compileSdk 36`
- **Node.js:** `>= 18` (for LAN update publisher/server and LAN diagnostics CLI/MCP bridge)

---

## 5. Development Setup

1. **Clone the repository and check out the review branch:**
   ```bash
   git clone https://github.com/imedkablavi/whatMash.git
   cd whatMash
   git checkout chore/prepare-github-review
   ```
2. **Install Dart/Flutter dependencies:**
   ```bash
   flutter pub get
   ```
3. **Optional environment template:**
   ```bash
   cp .env.example .env
   ```
   `.env` is git-ignored; never commit real secrets, tokens, or personal paths.
4. **Release signing configuration (required only for release APK builds):**
   ```bash
   cp android/key.properties.example android/key.properties
   ```
   Generate or point to your local keystore outside Git. Both `android/key.properties` and `android/keystore/` are git-ignored. Debug signing fallback is intentionally disabled for release builds in `android/app/build.gradle.kts`.
5. **Code generation (only needed after modifying Drift tables or DAOs):**
   ```bash
   dart run build_runner build --delete-conflicting-outputs
   ```

---

## 6. Flutter Commands

```bash
# Fetch dependencies
flutter pub get

# Check formatting without modifying files
dart format --output=none --set-exit-if-changed .

# Static analysis
flutter analyze

# Run on a connected Android device or emulator
flutter run

# Build signed release APK (ensure JAVA_HOME points to JDK 17)
flutter build apk --release

# Regenerate Drift schema code
dart run build_runner build --delete-conflicting-outputs
```

---

## 7. Test Commands

```bash
# Full Flutter unit, widget, migration, backup, parser, balance, and LAN tests
flutter test -r compact

# Companion Node.js LAN diagnostics bridge tests (TLS pin, pairing, CLI, MCP)
node --test scripts/lan-diagnostics-bridge/test-bridge.mjs

# Companion Node.js LAN update server & key continuity tests
node --test scripts/lan-update-server/*.test.mjs

# Formatting & static analysis checks
dart format --output=none --set-exit-if-changed .
flutter analyze

# Optional: verify private unredacted Ziraat XLSX exports locally (never committed)
WHATMASH_LOCAL_ZIRAAT_DIR=/path/to/private/ziraat-exports \
  flutter test test/ziraat_golden_import_test.dart
```

Latest verified test results are recorded in [docs/TEST_REPORT.md](docs/TEST_REPORT.md).

---

## 8. Database Schema & Migration Information

- **Schema Version:** `6` (`36` SQLite tables via Drift)
- **Additive Atomic Migrations:** `v1 → v2 → v3 → v4 → v5 → v6`, using safe column checks and preserving all existing IDs, accounts, balances, transactions, debts, recurring rules, subscriptions, statements, Todo tasks, budgets, calendar events, savings goals, receipts, splits, monthly reviews, diagnostic logs, and exchange rates.
- **Zero-Data-Loss Rules:** Existing databases are never recreated on upgrade. Installing a newer APK signed with the same keystore upgrades in place.
- **Backup Compatibility:** `BackupService` exports `v6` plain or AES-256-GCM encrypted backups (including receipt attachments with SHA-256 verification) and preserves backward-compatible restoration for `v1`–`v5` formats.

Details: [docs/DATABASE_SCHEMA.md](docs/DATABASE_SCHEMA.md) · [docs/DATABASE_MIGRATION_REPORT.md](docs/DATABASE_MIGRATION_REPORT.md) · [docs/FINANCIAL_AUDIT_ROOT_CAUSE.md](docs/FINANCIAL_AUDIT_ROOT_CAUSE.md).

---

## 9. Bank Import Limitations

Be explicit about what is verified against real bank exports versus heuristic:

| Bank / Format | Verification Status | Notes |
| :--- | :--- | :--- |
| **Ziraat Bankası XLSX** (`Hesap hareketleri`, 5-column) | **Verified** | Tested against 5 real local workbooks (excluded from Git) and 5 PII-sanitized golden fixtures in `test/fixtures/ziraat_sanitized/` (`404` rows, `0` chain mismatches, `49` Virman pairs = `0.00 TRY`, `37` shared `Fiş No` fee groups preserved, `404/404` dedupe). Handles UTF-8 BOM, `sheet.xml` naming, and implicit positional cells (`row@r`/`c@r` omitted). |
| **Yapı Kredi** parser | **Unverified** | Heuristic profile only; no real bank export fixture has been supplied or verified. |
| **VakıfBank / Albaraka** parsers | **Unverified** | Heuristic/generic profiles only; not verified against real exported statements. |
| **Generic CSV / XLSX** | **Implemented & unit-tested** | Uses normalized header detection and manual column mapping fallback. |
| **Text-based PDF** | **Partial / heuristic** | Best-effort local FlateDecode text extraction; layout varies widely across banks. |
| **Scanned PDF / Legacy `.xls`** | **Unsupported** | On-device OCR and legacy binary `.xls` parsing are not bundled; honest warnings are surfaced in the import wizard. |

See [docs/ZIRAAT_PARSER_REPORT.md](docs/ZIRAAT_PARSER_REPORT.md) and [docs/STATEMENT_IMPORT_ARCHITECTURE.md](docs/STATEMENT_IMPORT_ARCHITECTURE.md).

---

## 10. LAN Developer Updates Setup

WhatMash includes a local-Wi-Fi-only update publisher and Android updater (`_whatmash-update._tcp.local`):
- **Default State:** Disabled in `Settings → Developer Updates`.
- **Security:** Ed25519 manifest signature verification (public key embedded in app; private key stays git-ignored on the developer workstation), RFC-1918 LAN IP allowlisting, TLS SHA-256 certificate pinning, downgrade/replay protection, and Android `PackageInstaller` user-confirmed installation.
- **One-Command Publish:**
  ```bash
  ./scripts/build-and-publish-lan.sh --changelog "Release notes"
  ```
- **Publisher artifacts** (`dist/lan-updates/` and `scripts/lan-update-server/keys/`) are excluded from Git.

Guides: [docs/LAN_UPDATE_ARCHITECTURE.md](docs/LAN_UPDATE_ARCHITECTURE.md) · [docs/LAN_UPDATE_SETUP.md](docs/LAN_UPDATE_SETUP.md) · [docs/LAN_UPDATE_SECURITY.md](docs/LAN_UPDATE_SECURITY.md).

---

## 11. LAN Diagnostics Setup

WhatMash includes an optional, **OFF-by-default**, **read-only**, **short-lived** HTTPS diagnostics server (`lib/services/lan_diagnostic_service.dart`) paired with zero-dependency Node.js companion tools (`scripts/lan-diagnostics-bridge/`):
- Pure-Dart ephemeral NIST P-256 ECDSA-SHA256 X.509 v3 self-signed certificate bound to the device's RFC-1918 Wi-Fi IPv4 address.
- Client validates the raw DER SHA-256 fingerprint via constant-time comparison **before** sending any HTTP bytes or credentials.
- Single-use 32-byte pairing secret (`whatmash-diag://v1?...`), TTL auto-expiry, explicit revoke button, per-IP rate limiting, persistent session audit log, and **11 allowlisted read-only tools** (zero default PII exposure).

```bash
# List allowlisted tools
node scripts/lan-diagnostics-bridge/cli.mjs list-tools

# Run a single read-only tool
node scripts/lan-diagnostics-bridge/cli.mjs --uri "whatmash-diag://v1?..." --tool get_app_health

# Run the MCP stdio bridge
WHATMASH_DIAG_URI="whatmash-diag://v1?..." node scripts/lan-diagnostics-bridge/mcp-server.mjs
```

Details: [docs/LAN_DIAGNOSTICS_SECURITY.md](docs/LAN_DIAGNOSTICS_SECURITY.md).

---

## 12. Exchange Rate Functionality

The optional Reference Exchange-Rate module (`/exchange-rates`) provides:
- Exact `BigInt` scaled-integer (`rate * 10000`) TRY ↔ USD conversion with zero floating-point drift.
- Explicit user-triggered fetch from official **TCMB** XML (`https://www.tcmb.gov.tr/kurlar/today.xml`, 10 s timeout, 2 MB cap).
- Manual override with custom source label, effective date, and notes.
- Offline caching with honest stale-rate indicators (`isCachedOffline = true`).
- Informational *Total Assets in USD* display on the dashboard without ever mutating stored TRY/USD account balances or transactions.

Details: [docs/EXCHANGE_RATE_GUIDE.md](docs/EXCHANGE_RATE_GUIDE.md).

---

## 13. Security & Privacy Notes

- **Zero Telemetry / Zero Cloud:** No analytics SDKs, crash-reporting uploads, or cloud sync.
- **Opt-In Sensitive Integrations:** SMS monitoring, Notification Listener, LAN Developer Updates, LAN Diagnostics, and TCMB exchange-rate fetches are all OFF / manual by default.
- **Encrypted Backups & Pre-Restore Safety Snapshot:** User-exported encrypted backups and pre-restore safety snapshots (`whatmash_pre_restore_safety.whatmash.enc`) use **AES-256-GCM** with **PBKDF2-HMAC-SHA256** (`100,000` iterations), random salt/nonce, inner payload SHA-256, and atomic temp-file writes. Note: the auto-generated safety-snapshot recovery key is stored in Android app-private `SharedPreferences` (`MODE_PRIVATE`), outside SQLite, and is not yet wrapped by hardware-backed Android Keystore.
- **Honest Data-at-Rest Disclosure:** The live SQLite database (`whatmash.db`), receipt binaries (`receipts/`), and Android `SharedPreferences` rely on Android OS app-private sandbox storage and device file-based encryption (FBE) — **SQLCipher is not bundled**, and receipt files declare `filesEncryptedAtRest = false`.
- **Bounded Statement Parsers:** XLSX (central directory + chunked streaming deflate sink), PDF (chunked streaming zlib/raw-deflate sink + stream/line caps), CSV (size/row/column/field limits), and sequential `withData: false` file picking guard against decompression bombs and OOM.
- **Static-Audit Tracking:** See [docs/SECURITY_AUDIT.md](docs/SECURITY_AUDIT.md) for remediated Phase 1 items (`H-1`, `M-2` safety snapshot, `I-1`) and remaining open Phase 2 items.

---

## 14. Current Known Limitations & Verification Status

| Area | Status | Details |
| :--- | :--- | :--- |
| Core ledger, `BalanceService`, debts, recurring, subscriptions, Todo, budgets, calendar, savings, insights, splits, monthly review, receipts | **Implemented & Tested** | Covered by automated Flutter unit, widget, integration, stress, and migration tests. |
| Ziraat Bankası 5-column XLSX import & reconciliation | **Implemented & Verified** | Verified against real local exports (excluded from Git) and 5 sanitized golden fixtures. |
| Drift schema `v1`–`v5` → `v6` migrations & Backup `v6` | **Implemented & Tested** | Verified against temporary file-backed SQLite databases. |
| LAN Developer Updates (Ed25519 + TLS pinning + Node server) | **Implemented & Tested (host)** | Verified with live local loopback HTTPS tests; **not tested on a physical Android device**. |
| LAN Diagnostics (pure-Dart P-256 TLS + Node CLI/MCP bridge) | **Implemented & Tested (host)** | Verified with Dart ↔ Node interop and OpenSSL checks; **not tested on a physical Android device over Wi-Fi**. |
| Android Home Screen Widget, `PackageInstaller`, NSD, Biometrics, Camera `FileProvider`, SMS/Notification Listener, TCMB live fetch | **Implemented / Not Hardware-Verified** | No physical Android device or emulator was attached during automated QA (`adb devices` empty). |
| Yapı Kredi, VakıfBank, Albaraka statement formats | **Heuristic / Unverified** | Real bank export fixtures have not yet been supplied. |
| Scanned PDF OCR & legacy binary `.xls` import | **Not Implemented** | Explicitly surfaced as unsupported warnings in the UI. |
| Arabic glyph shaping in pure-Dart PDF 1.4 export | **Known Defect / Limitation** | Pure-Dart PDF 1.4 uses Type1 Helvetica (`?` fallback for Arabic glyphs); CSV (UTF-8 BOM) and XLSX (`inlineStr`) preserve full Arabic & Turkish UTF-8 text. |

See [docs/ROADMAP.md](docs/ROADMAP.md), [docs/CHANGELOG.md](docs/CHANGELOG.md), and [docs/PERFORMANCE_AUDIT.md](docs/PERFORMANCE_AUDIT.md).

---

## 15. APK Build Instructions

1. Ensure **JDK 17** is active:
   ```bash
   export JAVA_HOME=/path/to/jdk-17
   export PATH="$JAVA_HOME/bin:$PATH"
   ```
2. Configure `android/key.properties` from [android/key.properties.example](android/key.properties.example) pointing to your local release keystore (never commit either file).
3. Build the signed release APK:
   ```bash
   flutter build apk --release
   ```
   Output: `build/app/outputs/flutter-apk/app-release.apk`
4. Verify APK signature:
   ```bash
   apksigner verify --verbose build/app/outputs/flutter-apk/app-release.apk
   ```
5. Install / upgrade on Android (without uninstalling the prior release so app data migrates in place):
   ```bash
   adb install -r build/app/outputs/flutter-apk/app-release.apk
   ```

See [docs/BUILD_AND_INSTALL.md](docs/BUILD_AND_INSTALL.md) for full details and SHA-256 verification.

---

## Documentation Index

- [Project Overview](docs/PROJECT.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Database Schema](docs/DATABASE_SCHEMA.md)
- [Database Migration Report](docs/DATABASE_MIGRATION_REPORT.md)
- [Financial Audit & Root Causes](docs/FINANCIAL_AUDIT_ROOT_CAUSE.md)
- [Ziraat Parser Report](docs/ZIRAAT_PARSER_REPORT.md)
- [Statement Import Architecture](docs/STATEMENT_IMPORT_ARCHITECTURE.md)
- [Todo Architecture](docs/TODO_ARCHITECTURE.md)
- [Exchange Rate Guide](docs/EXCHANGE_RATE_GUIDE.md)
- [LAN Update Architecture](docs/LAN_UPDATE_ARCHITECTURE.md) · [Setup](docs/LAN_UPDATE_SETUP.md) · [Security](docs/LAN_UPDATE_SECURITY.md)
- [LAN Diagnostics Security & Bridge](docs/LAN_DIAGNOSTICS_SECURITY.md)
- [Security Audit](docs/SECURITY_AUDIT.md)
- [Performance Audit](docs/PERFORMANCE_AUDIT.md)
- [Test Report](docs/TEST_REPORT.md)
- [Build & Install Guide](docs/BUILD_AND_INSTALL.md)
- [Roadmap](docs/ROADMAP.md) · [Master Roadmap](docs/MASTER_ROADMAP.md)
- [Changelog](docs/CHANGELOG.md)
- [Feature Acceptance Report](docs/FEATURE_ACCEPTANCE_REPORT.md)
- [Comprehensive QA & Hardening Report](docs/QA_COMPREHENSIVE_REPORT.md)
- [Error Catalog & Installer Mapping](docs/ERROR_CATALOG.md)
- [LAN Update Troubleshooting](docs/LAN_UPDATE_TROUBLESHOOTING.md)
- [Financial Integrity Test Matrix](docs/FINANCIAL_INTEGRITY_TEST_MATRIX.md)
