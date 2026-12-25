# WhatMash — Performance, Memory & Lifecycle Audit Report (Phase 5A & 5B)

> **Important Scope Notice**: All runtime measurements in this document were executed on the **Linux x64 Dart VM / Flutter widget test host (`flutter_tester`, JIT debug mode)** — **NOT** on a physical Android device or Android emulator, and **NOT** in AOT release mode. Physical Android device metrics (`adb shell dumpsys meminfo`, `gfxinfo`, `batterystats`, `top`, Dart DevTools Android Memory Profiler) are explicitly marked **NOT TESTED** below because `adb devices` was empty and no Android emulator is installed on this host.

---

## 1. Host Environment & Toolchain

Captured directly from host commands:

| Property | Measured Value |
|---|---|
| CPU Cores (`nproc`) | `20` |
| Memory (`free -h`) | `15Gi` total, `6,6Gi` used, `5,7Gi` free, `709Mi` shared, `4,0Gi` buff/cache, `8,7Gi` available |
| Swap (`free -h`) | `7,6Gi` total, `808Mi` used, `6,9Gi` free |
| OS / Kernel (`uname -a`) | `Linux CybrexTech 7.3.9-ogc1.1.fc45.x86_64 #1 SMP PREEMPT_DYNAMIC Thu Dec 17 00:30:55 UTC 2026 x86_64 GNU/Linux` |
| Flutter Version | `Flutter 3.44.2 • channel stable` (`revision c9a6c48423`, Engine `04efd7c093d4e9281d5526ebcad6ecc60ba8badf`) |
| Dart Version | `Dart SDK version: 3.12.2 (stable) (Tue Jun 9 01:11:39 2026 -0700) on "linux_x64"` |
| Attached Devices (`adb devices`) | Empty (`List of devices attached` — 0 devices) |
| Android Emulator (`which emulator`) | Not installed (`no emulator binary`) |
| Test Mode | `flutter test test/performance_regression_test.dart --reporter expanded` (JIT Dart VM / `flutter_tester`) |

---

## 2. Static Lifecycle & Memory Leak Audit

### 2.1 Dart / Flutter UI (`lib/ui/` — 50 files)

Automated AST/regex scan + manual spot checks across every `StatefulWidget` / `ConsumerStatefulWidget` and helper method in `lib/ui/`:

- **Files scanned**: 50 `.dart` files under `lib/ui/`
- **`State` / `ConsumerState` classes checked**: 55
- **Owned resource fields checked**: 75 (`71 TextEditingController`, `3 TabController`, `1 Timer`)
  - `ScrollController`, `AnimationController`, `FocusNode`, `PageController`, `StreamSubscription`: 0 field declarations inside `lib/ui/` `State` classes.
  - Missing `dispose()` / `cancel()` in `State.dispose()`: **0**
  - Local dialog `TextEditingController`s missing `.dispose()`: **0** (all verified disposed after `showDialog` completes in `todo_form_screen.dart`, `todo_categories_screen.dart`, `statement_import_wizard_screen.dart`, `backup_restore_screen.dart`, `notification_settings_screen.dart`, and `security_settings_screen.dart`).
  - `Timer` in `lib/ui/screens/todo/todo_home_screen.dart` (`_debounce`): cancelled on both reschedule and `dispose()`.
  - `lib/ui/screens/transactions/split_allocation_sheet.dart` (`_SplitRowDraft`): both `_rows` and `_retiredRows` are disposed in `State.dispose()`.
  - All `addListener(...)` registrations in `lib/ui/` target widget-owned controllers disposed in `State.dispose()`.
- **`Image.file` calls across `lib/ui/`**: **1 call**
  - `lib/ui/screens/receipts/receipts_screen.dart:668` — specifies bounded **`cacheWidth: 240`** (aspect ratio preserved), uses `Future<File?>` memoization via `_fileFutureCache`, and evicts entries for deleted receipt IDs in `_deleteReceipt`.

### 2.2 Dart App Shell, Providers & Repositories

- `lib/app.dart`: cancels `_bankEventSub`, `_navRouteSub`, `_updateEventSub`, and removes `WidgetsBindingObserver` in `dispose()`.
- `lib/providers/app_providers.dart`:
  - `appDatabaseProvider`: registers `ref.onDispose(db.close)`.
  - `widgetSyncServiceProvider`: registers `ref.onDispose(service.dispose)` (cancels `_debounceTimer`).
  - `lanUpdateServiceProvider`: registers `ref.onDispose(service.dispose)` (closes `_activeHttpClient` with `force: true` and disposes `stateNotifier`).
- `lib/services/lan_update_service.dart`: cancels both discovery `timer` and `sub` in `finally`.
- `lib/data/repositories/*.dart`: all 8 `StreamController` combined streams (`bank_account_repository.dart`, `debt_repository.dart`, `recurring_repository.dart`, `savings_repository.dart`, `subscription_repository.dart`, `transaction_repository.dart`) cancel every underlying Drift `StreamSubscription` and clear `subs` inside `onCancel`.

### 2.3 Android Native Kotlin Classes (`android/app/src/main/kotlin/com/whatmash/app/`)

| Class | Resources Audited | Status |
|---|---|---|
| `MainActivity.kt` | `updateIoExecutor`, `mediaIoExecutor`, `lanDiscoveryManager`, `MethodChannel`/`EventChannel` handlers, `Bitmap` (`decodedBitmap`, `scaledBitmap`), pending `MethodChannel.Result` callbacks | **Hardened (2 fixes applied)**:<br>1. `updateIoExecutor.execute` in `verifyDownloadedApk` and `installApk` now catches `RejectedExecutionException` (matching `mediaIoExecutor`) so concurrent engine teardown cannot throw an uncaught exception.<br>2. `cleanUpFlutterEngine` now also clears `pendingSmsResult`, `pendingNotificationResult`, and `pendingLocalNetworkResult` alongside `pendingCameraResult` so detached callbacks are not retained.<br>Both `decodedBitmap` and `scaledBitmap` in `generateThumbnailInternal` are recycled in `finally` with `!isRecycled` guards. |
| `LanDiscoveryManager.kt` | `resolveExecutor`, `NsdManager.DiscoveryListener`, API 34+ `ServiceInfoCallback`, `WifiManager.MulticastLock`, `ConnectivityManager.NetworkCallback`, `timeoutRunnable` | **Clean**: `dispose()` sets `disposed = true`, calls `stopWifiMonitoring()` (unregisters `NetworkCallback`), calls `stopDiscovery()` (removes timeout callback, unregisters `ServiceInfoCallback`s, stops `NsdManager` discovery, releases `MulticastLock`), and shuts down `resolveExecutor` via `shutdownNow()`. |
| `ApkInstallerManager.kt` | `PackageInstaller.Session`, `OutputStream`, `InputStream` | **Clean**: Uses Kotlin `.use {}` blocks for all streams/sessions and calls `abandonSession(sessionId)` on failure. No executors, bitmaps, or listeners. |
| `BankSmsReceiver.kt` | Stateless `BroadcastReceiver` | **Clean**: No threads, executors, bitmaps, or persistent listeners. |
| `BankNotificationListenerService.kt` | Stateless `NotificationListenerService` | **Clean**: No threads, executors, bitmaps, or persistent listeners. |
| `WhatMashSummaryWidgetProvider.kt` | Stateless `AppWidgetProvider` (`RemoteViews`, `FLAG_IMMUTABLE` `PendingIntent`s) | **Clean**: No bitmaps, threads, executors, or persistent listeners. |

---

## 3. Repeatable Benchmark Harness

- **Benchmark suite**: `test/performance_regression_test.dart`
- **Standalone CLI runner**: `tool/profile_audit.dart`
- **Exact command executed**:
  ```bash
  flutter analyze test/performance_regression_test.dart tool/profile_audit.dart && flutter test test/performance_regression_test.dart --reporter expanded
  ```
- **Static analysis result**: `No issues found! (ran in 1.0s)`
- **Test suite result**: `00:14 +5: All tests passed!` (total runner wall time `20s`, exit code `0`)

---

## 4. Measured Results

### Scenario A — 20-Cycle Repeated Navigation Memory & Teardown Test

Navigated 20 full cycles across `/`, `/accounts`, `/transactions`, `/debts`, `/todo`, `/budgets`, `/calendar`, `/savings`, `/insights`, `/receipts`, `/monthly-review`, and `/settings` (`router.go` for shell branches, `router.push` + `router.pop` for pushed routes) using `DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true)` and a temp-dir `ReceiptService` override. Zero uncaught exceptions.

| Metric | Measured Value |
|---|---|
| Cycle 01 RSS (`ProcessInfo.currentRss`) | `376.13 MB` |
| Cycle 05 RSS (`ProcessInfo.currentRss`) | `411.76 MB` |
| Cycle 10 RSS (`ProcessInfo.currentRss`) | `455.29 MB` |
| Cycle 15 RSS (`ProcessInfo.currentRss`) | `491.03 MB` |
| Cycle 20 RSS (`ProcessInfo.currentRss`) | `516.52 MB` |
| Delta (Cycle 20 − Cycle 5) | `104.75 MB` (assertion: `< 120.0 MB` — **PASS**) |
| Peak RSS (`ProcessInfo.maxRss`) | `517.11 MB` |
| Total 20-cycle duration | `9761 ms` |

*Note*: Growth tapers across intervals (`+43.53 MB` c5→c10, `+35.74 MB` c10→c15, `+25.49 MB` c15→c20), and RSS dropped to `499.13 MB` by Scenario C after GC. Even though no static controller/stream/timer leaks were found and the assertion passed, true native/heap leak confirmation requires Android DevTools Memory Profiler on an AOT build (currently **NOT TESTED**).

### Scenario B — 5,000-Transaction + 500-Split Stress Test (Temp-File SQLite DB)

5,000 synthetic TRY/USD transactions + 500 `transaction_allocations` rows (250 split expense parents × 2 allocations) + 3 budgets + 1 calendar event inserted in a single batched transaction, followed by `PRAGMA wal_checkpoint(TRUNCATE)`.

| Operation / Metric | Measured Value |
|---|---|
| Batched seed (5,000 tx + 500 splits) | `84 ms` |
| SQLite DB file size on disk | `864.0 KB` |
| `ReportService.getPeriodSummary` | `51 ms` |
| `ReportService.getGroupBreakdowns` (split-aware, 6-month TRY) | `58 ms` |
| `BudgetRepository.getBudgetStatusesForMonth` (split-aware, 3 budgets) | `52 ms` |
| `InsightsService.generateInsights` | `318 ms` |
| `MonthlyReviewService.generateReview` | `163 ms` |
| `ReviewExporter.exportCsv` | `1 ms` (`2156 bytes`) |
| `ReviewExporter.exportXlsx` | `26 ms` (`6300 bytes`) |
| `ReviewExporter.exportPdf` | `7 ms` (`10183 bytes`) |
| `CalendarService.getEntriesForRange` (30-day window) | `78 ms` |

### Scenario C — 2,000-Row Synthetic CSV Statement Parse (`GenericCsvStatementParser`)

| Metric | Measured Value |
|---|---|
| Input CSV size | `125434 bytes` |
| Parsed rows | `2000` |
| Parse duration | `224 ms` |
| RSS before | `499.13 MB` |
| RSS after | `506.74 MB` |
| RSS delta | `7.61 MB` |

### Scenario D — Receipt Storage (1 MB + 5 MB) & Backup v5 (Plain + AES-256-GCM Encrypted)

Deterministic PNG-prefixed payloads (`1 MiB` and `5 MiB`) attached via `ReceiptService.attachFromBytes`, verified via `ReceiptService.verifyIntegrity` (SHA-256), and round-tripped via `BackupService.exportToJsonString` + `restoreFromRawString` into a separate temp-file SQLite DB (attachments included).

| Operation / Metric | Measured Value |
|---|---|
| Attach 1 MB receipt | `23 ms` |
| Attach 5 MB receipt | `49 ms` |
| SHA-256 `verifyIntegrity` (1 MB) | `15 ms` |
| SHA-256 `verifyIntegrity` (5 MB) | `51 ms` |
| Plain Backup v5 export | `146 ms` (`8399812 bytes`) |
| Plain Backup v5 restore | `199 ms` |
| Encrypted Backup v5 export (PBKDF2 100k + AES-256-GCM) | `1543 ms` (`11199962 bytes`) |
| Encrypted Backup v5 restore (PBKDF2 100k + AES-256-GCM) | `1435 ms` |

### Scenario E — Real Temp-File SQLite `v4 → v5` Migration

26-table v4 temp-file database populated with 500 synthetic transactions (TRY & USD), banks, accounts, categories, and v4 todo rows, reopened with v5 `AppDatabase`.

| Metric | Measured Value |
|---|---|
| Pre-migration v4 DB file size | `204.0 KB` |
| `v4 → v5` migration duration | `3 ms` |
| Post-migration `PRAGMA integrity_check` + `foreign_key_check` | `0 ms` |
| `PRAGMA integrity_check` result | `ok` |
| `PRAGMA foreign_key_check` violations | `0` |
| Post-migration user table count | `34` |

---

## 5. Observations & Potential Future Optimizations

1. **Encrypted Backup v5 payload inflation**: Embedding 6 MB of binary attachments in base64 JSON and encrypting that JSON envelope with a second base64 encoding yields `11199962 bytes` (~10.68 MiB, +78% overhead over raw attachment bytes). Pure-Dart PBKDF2-HMAC-SHA256 (100k iterations) + AES-256-GCM takes `1543 ms` export / `1435 ms` restore on host CPU; moving backup crypto to an isolate or native streaming archive would keep UI frames responsive on mid-range phones.
2. **`InsightsService.generateInsights` full-table scan**: Took `318 ms` on 5,000 transactions (loading all tables into memory for deterministic analysis). Still well under interactive timeout on host, though on low-end Android devices running this in an isolate or adding date-window filtering may improve responsiveness at >10k transactions.
3. **Scenario A RSS tapering**: Host JIT RSS climbed `104.75 MB` from cycle 5 (`411.76 MB`) to cycle 20 (`516.52 MB`) with diminishing increments (`+43.53` → `+35.74` → `+25.49 MB`). Verify retained object counts on a real device/profile build via Dart DevTools before shipping large media-heavy features.

---

## 6. NOT TESTED (Physical Android Device & Emulator Metrics)

Because `adb devices` returned **0 attached devices** and `which emulator` returned **no emulator binary**, the following metrics were **NOT TESTED** in this environment:

| Check / Tool | Status | Reason |
|---|---|---|
| `adb shell dumpsys meminfo com.whatmash.app` (PSS, Java Heap, Native Heap, Graphics) | **NOT TESTED** | No Android device or emulator attached (`adb devices` empty) |
| `adb shell dumpsys gfxinfo com.whatmash.app` (janky frames, p90/p95/p99 frame build time) | **NOT TESTED** | No Android device or emulator attached |
| `adb shell dumpsys batterystats` | **NOT TESTED** | No Android device or emulator attached |
| `adb shell top` (real-device CPU % during scroll/import/backup) | **NOT TESTED** | No Android device or emulator attached |
| Dart DevTools Android Memory Profiler (heap snapshot diff, retaining paths on AOT/profile APK) | **NOT TESTED** | No Android device or emulator attached |
| Android `PackageInstaller` / `NsdManager` / `BitmapFactory` runtime behavior under low-RAM pressure | **NOT TESTED** | Requires physical Android hardware / emulator |
