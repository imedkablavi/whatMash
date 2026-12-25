# WhatMash — Comprehensive QA & System Hardening Report (`v2.1.2+9`)

**Date:** 2026-12-25  
**Version:** `2.1.2+9` (`com.whatmash.app`, Drift schema `v6` / `36` tables)  
**Branch:** `fix/phase1-financial-integrity-qa` (PR #2 targeting `chore/prepare-github-review`)  
**Team:** 8 specialist subagents (Waves 1–2 implementation/QA + Wave 3 independent read-only Red-Team Reviewer)

## Key Defects Found & Remediated
1. **Android Update Rejection Code `8` (`PackageInstaller.STATUS_FAILURE_TIMEOUT`):**
   - Root cause: `UpdateInstallResultReceiver.kt` passed raw `EXTRA_STATUS = 8`, and `LanUpdateService` stored `status.toString()` as semantic `errorCode = "8"`, colliding with `versionCode 8`.
   - Fix: Typed `ApkInstallLaunchResult`, per-session `PendingIntent` correlation, `PackageInstaller.STATUS_*` mapping (`UPSIDE_DOWN_CAKE` guard), bounded FIFO event buffer in `MainActivity.kt`, fail-closed `_isStaleInstallEvent()`, bounded installer timeout timer, and `DiagnosticErrorCard`.
2. **Dashboard Quick Actions & Implicit Account Selection:**
   - Passed `filter.accountId` into `/transactions/new?accountId=...` and `/transactions/transfer?sourceAccountId=...`; removed silent fallback to the first active account in both forms; added explicit Bank · Account · Masked · Currency confirmation card and stale-ID warning banner.
3. **Money Parsing Ambiguity & Double-Precision Formatting:**
   - Strict `MoneyFormatter.parseDetailed()` / `parseToMinor()` rejecting ambiguous `1,250`/`1.250`, leading-zero thousands (`0.123`), and excess precision (`12.3456`) by default; pure-integer `MoneyFormatter.format()` safe up to `90,000,000,000,000.01`.
4. **Future-Dated Balance Contamination (`BalanceService`):**
   - Separated future-dated movements into `futureScheduledDeltaMinor` / `projectedBalanceMinor` with UTC-to-local normalization.
5. **Independent Red-Team Findings Fixed (Agent 8):**
   - **H1:** Excluded `tx.isVoided` from Dashboard period totals and `_buildMonthlyTrend`.
   - **H2:** Hardened `_isStaleInstallEvent()` to fail closed when inactive or missing/mismatched correlation IDs.
   - **H3–H5:** Added `_ensureBatchEditable` to `confirmExceptionalOverride`, blocked `applyInferredOpeningBalanceIfConfirmed` on cancelled/rolled-back batches, hardened `linkUnmatchedTransfer` (mapping, conflicts, reversals, duplicates, direction/amount/date, archived destination, old-partner cleanup), and added per-row currency check in `commitBatch()`.
   - **H6:** Hardened `DiagnosticSanitizer` (JSON-quoted secrets, URL userinfo, `Basic`/`Token`/`Cookie`/`X-API-Key`, JWTs, emails, Luhn/grouped 13–19 digit cards preserving `WM-` IDs, stack frames, app-private paths).
   - **M1–M3, M6, M9:** Pure integer formatting, leading-zero thousands guard, mapped Kotlin uppercase APK errors, FIFO re-queue + cleanup on `cleanUpFlutterEngine`, and bumped `LanDiagnosticService.defaultAppVersion` to `2.1.2+9`.

## QA Gate Results
- `dart format --output=none --set-exit-if-changed .` — **PASS** (`143 files (0 changed)`)
- `flutter analyze` — **PASS** (`No issues found!`)
- `flutter test -r compact` — **PASS** (**`359 passed, 1 opt-in skipped, 0 failed`**)
- `node --test scripts/lan-diagnostics-bridge/test-bridge.mjs` — **PASS** (`5 passed, 0 failed`)
- `node --test scripts/lan-update-server/*.test.mjs` — **PASS** (`12 passed, 0 failed`)
- `./scripts/build-and-publish-lan.sh --no-server` — **PASS** (`whatmash-2.1.2+9.apk`, `85,211,429` bytes, SHA-256 `cfaa191feafd46457e4b049888985eda67c1534be178c6351ee4bd9a22b0fb64`, APK v2 cert SHA-256 `2ebe242a500eb752a3f88fbe221540a694a1d1508b61d352ad8607f1bb9ccfc7`)

## Honest Limitations & Blocked Items
- **Physical Android device & emulator QA:** **BLOCKED** (`adb devices -l` empty; `emulator` not installed on workstation). No real-phone `PackageInstaller` timeout reproduction, live Wi-Fi upgrade, or `pm clear` was executed.
- **Deferred Red-Team LOW/MEDIUM follow-ups:** `M4` fail-open null cert/version edge cases & `_isInstalling` double-tap guard, `M5` aligning `-1` code name `update_install_pending_user_action`, `M7` missing-reconciliation check on `commitBatch()`, `M8` metadata editing on archived historical entries, and hardware-backed Android Keystore wrapping of `SharedPreferences` local recovery keys.
