import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show
        DatabaseConnection,
        OpeningDetails,
        QueryExecutorUser,
        Value,
        driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:whatmash/app.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/export/review_exporter.dart';
import 'package:whatmash/core/statements/generic_csv_statement_parser.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/budget_repository.dart';
import 'package:whatmash/data/repositories/savings_repository.dart';
import 'package:whatmash/data/repositories/todo_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/providers/app_providers.dart';
import 'package:whatmash/router/app_router.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/calendar_service.dart';
import 'package:whatmash/services/insights_service.dart';
import 'package:whatmash/services/monthly_review_service.dart';
import 'package:whatmash/services/receipt_service.dart';
import 'package:whatmash/services/report_service.dart';

String _formatMb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(2);

String _formatKb(int bytes) => (bytes / 1024).toStringAsFixed(1);

void _printMetric(String key, String value) {
  // ignore: avoid_print
  print('[PERF] $key: $value');
}

class _V4RawUser implements QueryExecutorUser {
  const _V4RawUser();

  @override
  int get schemaVersion => 4;

  @override
  Future<void> beforeOpen(dynamic executor, OpeningDetails details) async {}
}

Future<void> _seedNavTestDb(AppDatabase db) async {
  final bankRepo = BankAccountRepository(db);
  final txRepo = TransactionRepository(db);
  final budgetRepo = BudgetRepository(db);
  final savingsRepo = SavingsRepository(db);
  final calendarService = CalendarService(db);
  final todoRepo = TodoRepository(db);

  final bankId = await bankRepo.createBank(name: 'Ziraat Bankası');
  final tryAccId = await bankRepo.createAccount(
    bankId: bankId,
    name: 'TL Ana',
    currency: CurrencyCode.tryCurrency,
    openingBalanceMinor: 500000,
  );
  final usdAccId = await bankRepo.createAccount(
    bankId: bankId,
    name: 'USD Ana',
    currency: CurrencyCode.usd,
    openingBalanceMinor: 150000,
  );

  final cats = await db.select(db.categories).get();
  final expenseCatId = cats.firstWhere((c) => c.kind == 'expense').id;
  final incomeCatId = cats.firstWhere((c) => c.kind == 'income').id;
  final now = DateTime.now();

  await txRepo.addIncome(
    accountId: tryAccId,
    categoryId: incomeCatId,
    amountMinor: 350000,
    currency: CurrencyCode.tryCurrency,
    description: 'Seed salary',
    date: DateTime(now.year, now.month, 1),
  );
  await txRepo.addExpense(
    accountId: tryAccId,
    categoryId: expenseCatId,
    amountMinor: 45000,
    currency: CurrencyCode.tryCurrency,
    description: 'Seed grocery',
    date: DateTime(now.year, now.month, 2),
  );
  await txRepo.addExpense(
    accountId: usdAccId,
    categoryId: expenseCatId,
    amountMinor: 12000,
    currency: CurrencyCode.usd,
    description: 'Seed cloud',
    date: DateTime(now.year, now.month, 3),
  );
  await budgetRepo.createBudget(
    name: 'Monthly Food',
    categoryId: expenseCatId,
    currency: CurrencyCode.tryCurrency,
    limitMinor: 150000,
  );
  await savingsRepo.createGoal(
    name: 'Emergency Fund',
    targetAmountMinor: 1000000,
    currency: CurrencyCode.tryCurrency,
  );
  await calendarService.createEvent(
    title: 'Rent Reminder',
    startAt: DateTime(now.year, now.month, 15, 10, 0),
  );
  await todoRepo.createTask(
    title: 'Review monthly bills',
    dueDate: DateTime(now.year, now.month, 20),
  );
}

Uint8List _generateDeterministicBytes(int sizeBytes, int seed) {
  final rng = math.Random(seed);
  final data = Uint8List(sizeBytes);
  // Start with a valid PNG signature so ReceiptService recognizes image/png.
  const pngSig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  for (var i = 0; i < pngSig.length && i < sizeBytes; i++) {
    data[i] = pngSig[i];
  }
  for (var i = pngSig.length; i < sizeBytes; i++) {
    data[i] = rng.nextInt(256);
  }
  return data;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ---------------------------------------------------------------------------
  // Scenario A — 20-Cycle Repeated Navigation Memory & Teardown Test
  // ---------------------------------------------------------------------------
  testWidgets(
    'Scenario A: 20-cycle repeated navigation stays exception-free with bounded RSS',
    (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

      final db = AppDatabase.forTesting(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wm_perf_nav_'),
      );
      await tester.runAsync(() => _seedNavTestDb(db));

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          receiptServiceProvider.overrideWithValue(
            ReceiptService(db, baseDirProvider: () async => tempDir!),
          ),
        ],
      );

      final shellRoutes = <String>[
        '/',
        '/accounts',
        '/transactions',
        '/debts',
        '/settings',
      ];
      final pushedRoutes = <String>[
        '/todo',
        '/budgets',
        '/calendar',
        '/savings',
        '/insights',
        '/receipts',
        '/monthly-review',
      ];

      final rssByCycle = <int, int>{};
      final sw = Stopwatch()..start();

      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const WhatMashApp(enablePlatformIntegrations: false),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);

        final router = container.read(appRouterProvider);

        for (var cycle = 1; cycle <= 20; cycle++) {
          for (final route in [
            '/',
            '/accounts',
            '/transactions',
            '/debts',
            '/todo',
            '/budgets',
            '/calendar',
            '/savings',
            '/insights',
            '/receipts',
            '/monthly-review',
            '/settings',
          ]) {
            if (shellRoutes.contains(route)) {
              router.go(route);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 60));
              expect(
                tester.takeException(),
                isNull,
                reason: 'Shell route $route threw on cycle $cycle',
              );
            } else if (pushedRoutes.contains(route)) {
              router.push(route);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 80));
              expect(
                tester.takeException(),
                isNull,
                reason: 'Pushed route $route threw on cycle $cycle',
              );
              router.pop();
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 40));
              expect(
                tester.takeException(),
                isNull,
                reason: 'Popping route $route threw on cycle $cycle',
              );
            }
          }

          if (cycle == 1 ||
              cycle == 5 ||
              cycle == 10 ||
              cycle == 15 ||
              cycle == 20) {
            final rss = ProcessInfo.currentRss;
            rssByCycle[cycle] = rss;
            _printMetric(
              'ScenarioA.cycle${cycle.toString().padLeft(2, '0')}_rss_mb',
              _formatMb(rss),
            );
          }
        }

        sw.stop();
        final maxRss = ProcessInfo.maxRss;
        final rssDeltaBytes = rssByCycle[20]! - rssByCycle[5]!;
        final rssDeltaMb = rssDeltaBytes / (1024 * 1024);

        _printMetric(
          'ScenarioA.total_duration_ms',
          '${sw.elapsedMilliseconds}',
        );
        _printMetric(
          'ScenarioA.rss_delta_c20_minus_c5_mb',
          _formatMb(rssDeltaBytes),
        );
        _printMetric('ScenarioA.max_rss_mb', _formatMb(maxRss));

        expect(rssDeltaMb, lessThan(120.0));
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        container.dispose();
        await tester.pump();
        await tester.runAsync(db.close);
        if (tempDir != null) {
          await tester.runAsync(() => tempDir.delete(recursive: true));
        }
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  // ---------------------------------------------------------------------------
  // Scenario B — 5,000-Transaction + 500-Split Stress Test
  // ---------------------------------------------------------------------------
  test(
    'Scenario B: 5,000 TRY/USD transactions + 500 split allocations benchmark',
    () async {
      final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final tempDir = await Directory.systemTemp.createTemp('wm_perf_5k_');
      final dbFile = File(p.join(tempDir.path, 'stress_5k.db'));
      final db = AppDatabase.forTesting(NativeDatabase(dbFile));

      try {
        final bankRepo = BankAccountRepository(db);
        final budgetRepo = BudgetRepository(db);
        final reportService = ReportService(db);
        final insightsService = InsightsService(db);
        final reviewService = MonthlyReviewService(db);
        final calendarService = CalendarService(db);
        final exporter = const ReviewExporter();

        final bankId = await bankRepo.createBank(name: 'Stress Bank');
        final tryAccId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'TRY Main',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 50000000,
        );
        final usdAccId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'USD Main',
          currency: CurrencyCode.usd,
          openingBalanceMinor: 5000000,
        );

        final cats = await db.select(db.categories).get();
        final expCats = cats.where((c) => c.kind == 'expense').toList();
        final incCats = cats.where((c) => c.kind == 'income').toList();
        expect(expCats.length, greaterThanOrEqualTo(2));
        expect(incCats.length, greaterThanOrEqualTo(1));

        final refDate = DateTime(2026, 6, 15);
        final baseEpoch = DateTime(2026, 1, 1);

        final setupSw = Stopwatch()..start();
        await db.transaction(() async {
          final companions = <TransactionsCompanion>[];
          for (var i = 0; i < 5000; i++) {
            final isUsd = i % 5 == 0;
            final isIncome = i % 10 == 0;
            final dayOffset = i % 180;
            final txDate = baseEpoch.add(Duration(days: dayOffset));
            final amountMinor = isIncome
                ? (isUsd ? 25000 : 120000) + (i % 50) * 100
                : (isUsd ? 1200 : 4500) + (i % 80) * 50;
            final catId = isIncome
                ? incCats[i % incCats.length].id
                : expCats[i % expCats.length].id;
            companions.add(
              TransactionsCompanion.insert(
                type: isIncome ? 'income' : 'expense',
                accountId: isUsd ? usdAccId : tryAccId,
                categoryId: Value(catId),
                amountMinor: amountMinor,
                currency: isUsd ? 'USD' : 'TRY',
                description: Value('Synthetic TX #$i'),
                date: txDate,
              ),
            );
          }

          await db.batch((batch) {
            batch.insertAll(db.transactions, companions);
          });

          // Pick 250 expense transactions and insert 2 split allocations each (= 500 split allocations).
          final splitParents =
              await (db.select(db.transactions)
                    ..where((t) => t.type.equals('expense'))
                    ..limit(250))
                  .get();
          final splitCompanions = <TransactionAllocationsCompanion>[];
          for (var i = 0; i < splitParents.length; i++) {
            final tx = splitParents[i];
            final firstAmt = tx.amountMinor ~/ 2;
            final secondAmt = tx.amountMinor - firstAmt;
            final catA = expCats[i % expCats.length].id;
            final catB = expCats[(i + 1) % expCats.length].id;
            splitCompanions.add(
              TransactionAllocationsCompanion.insert(
                transactionId: tx.id,
                categoryId: catA,
                amountMinor: firstAmt,
                currency: tx.currency,
                notes: const Value('Split part A'),
              ),
            );
            splitCompanions.add(
              TransactionAllocationsCompanion.insert(
                transactionId: tx.id,
                categoryId: catB,
                amountMinor: secondAmt,
                currency: tx.currency,
                notes: const Value('Split part B'),
              ),
            );
          }
          await db.batch((batch) {
            batch.insertAll(db.transactionAllocations, splitCompanions);
          });
        });

        // Seed representative budgets, savings goal, recurring rule, subscription, calendar event.
        await budgetRepo.createBudget(
          name: 'TRY Expense Cat 0',
          categoryId: expCats[0].id,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 500000,
          rolloverEnabled: true,
        );
        await budgetRepo.createBudget(
          name: 'TRY Expense Cat 1',
          categoryId: expCats[1].id,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 400000,
        );
        await budgetRepo.createBudget(
          name: 'USD Expense Cat 0',
          categoryId: expCats[0].id,
          currency: CurrencyCode.usd,
          limitMinor: 200000,
        );
        await calendarService.createEvent(
          title: 'Monthly Audit',
          startAt: DateTime(2026, 6, 20, 10, 0),
        );
        setupSw.stop();

        // Force WAL checkpoint so file size reflects persisted data accurately.
        await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
        final dbSizeBytes = await dbFile.length();

        _printMetric(
          'ScenarioB.seed_5000tx_500splits_ms',
          '${setupSw.elapsedMilliseconds}',
        );
        _printMetric('ScenarioB.sqlite_file_size_kb', _formatKb(dbSizeBytes));

        final periodStart = DateTime(2026, 6, 1);
        final periodEnd = DateTime(2026, 6, 30, 23, 59, 59, 999);

        final summarySw = Stopwatch()..start();
        final summary = await reportService.getPeriodSummary(
          start: periodStart,
          end: periodEnd,
        );
        summarySw.stop();
        expect(summary.transactionCount, greaterThan(0));
        _printMetric(
          'ScenarioB.getPeriodSummary_ms',
          '${summarySw.elapsedMilliseconds}',
        );
        expect(summarySw.elapsedMilliseconds, lessThan(10000));

        final groupSw = Stopwatch()..start();
        final groups = await reportService.getGroupBreakdowns(
          start: DateTime(2026, 1, 1),
          end: DateTime(2026, 6, 30, 23, 59, 59, 999),
          currency: CurrencyCode.tryCurrency,
          kind: 'expense',
        );
        groupSw.stop();
        expect(groups, isNotEmpty);
        _printMetric(
          'ScenarioB.getGroupBreakdowns_split_aware_ms',
          '${groupSw.elapsedMilliseconds}',
        );
        expect(groupSw.elapsedMilliseconds, lessThan(10000));

        final budgetSw = Stopwatch()..start();
        final budgetStatuses = await budgetRepo.getBudgetStatusesForMonth(
          2026,
          6,
        );
        budgetSw.stop();
        expect(budgetStatuses.length, 3);
        _printMetric(
          'ScenarioB.getBudgetStatusesForMonth_ms',
          '${budgetSw.elapsedMilliseconds}',
        );
        expect(budgetSw.elapsedMilliseconds, lessThan(10000));

        final insightsSw = Stopwatch()..start();
        final insights = await insightsService.generateInsights(
          referenceDate: refDate,
        );
        insightsSw.stop();
        expect(insights, isNotEmpty);
        _printMetric(
          'ScenarioB.generateInsights_ms',
          '${insightsSw.elapsedMilliseconds}',
        );
        expect(insightsSw.elapsedMilliseconds, lessThan(15000));

        final reviewSw = Stopwatch()..start();
        final review = await reviewService.generateReview(2026, 6);
        reviewSw.stop();
        _printMetric(
          'ScenarioB.generateReview_ms',
          '${reviewSw.elapsedMilliseconds}',
        );
        expect(reviewSw.elapsedMilliseconds, lessThan(15000));

        final csvSw = Stopwatch()..start();
        final csvText = exporter.exportCsv(review);
        csvSw.stop();
        final csvBytes = utf8.encode(csvText).length;
        _printMetric('ScenarioB.exportCsv_ms', '${csvSw.elapsedMilliseconds}');
        _printMetric('ScenarioB.exportCsv_bytes', '$csvBytes');
        expect(csvBytes, greaterThan(0));

        final xlsxSw = Stopwatch()..start();
        final xlsxBytes = exporter.exportXlsx(review);
        xlsxSw.stop();
        _printMetric(
          'ScenarioB.exportXlsx_ms',
          '${xlsxSw.elapsedMilliseconds}',
        );
        _printMetric('ScenarioB.exportXlsx_bytes', '${xlsxBytes.length}');
        expect(xlsxBytes.length, greaterThan(0));

        final pdfSw = Stopwatch()..start();
        final pdfBytes = exporter.exportPdf(review);
        pdfSw.stop();
        _printMetric('ScenarioB.exportPdf_ms', '${pdfSw.elapsedMilliseconds}');
        _printMetric('ScenarioB.exportPdf_bytes', '${pdfBytes.length}');
        expect(pdfBytes.length, greaterThan(0));

        final calSw = Stopwatch()..start();
        final calEntries = await calendarService.getEntriesForRange(
          periodStart,
          periodEnd,
        );
        calSw.stop();
        expect(calEntries, isNotEmpty);
        _printMetric(
          'ScenarioB.calendar_getEntriesForRange_30d_ms',
          '${calSw.elapsedMilliseconds}',
        );
        expect(calSw.elapsedMilliseconds, lessThan(10000));
      } finally {
        await db.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  // ---------------------------------------------------------------------------
  // Scenario C — 2,000-Row CSV Statement Parse Benchmark
  // ---------------------------------------------------------------------------
  test(
    'Scenario C: 2,000-row synthetic CSV statement parse benchmark',
    () {
      final buf = StringBuffer()..writeln('Tarih;Açıklama;Tutar;Bakiye;Fiş No');
      var balance = 50000.00;
      for (var i = 0; i < 2000; i++) {
        final day = ((i % 28) + 1).toString().padLeft(2, '0');
        final month = (((i ~/ 28) % 12) + 1).toString().padLeft(2, '0');
        final isCredit = i % 9 == 0;
        final amount = isCredit ? (1500.25 + (i % 40)) : -(42.50 + (i % 120));
        balance += amount;
        final amountStr = amount.toStringAsFixed(2).replaceAll('.', ',');
        final balStr = balance.toStringAsFixed(2).replaceAll('.', ',');
        buf.writeln(
          '$day.$month.2026;POS HARCAMA MARKET #$i;$amountStr;$balStr;REF${i.toString().padLeft(6, '0')}',
        );
      }
      final csvBytes = Uint8List.fromList(utf8.encode(buf.toString()));
      final parser = GenericCsvStatementParser();

      final rssBefore = ProcessInfo.currentRss;
      final sw = Stopwatch()..start();
      final result = parser.parse(
        fileName: 'ziraat_2000_rows.csv',
        bytes: csvBytes,
        bankNameHint: 'Ziraat Bankası',
      );
      sw.stop();
      final rssAfter = ProcessInfo.currentRss;

      final parsedRows = result.sections.fold<int>(
        0,
        (sum, s) => sum + s.rows.length,
      );
      expect(parsedRows, 2000);
      expect(sw.elapsedMilliseconds, lessThan(10000));

      _printMetric('ScenarioC.csv_bytes', '${csvBytes.length}');
      _printMetric('ScenarioC.parsed_rows', '$parsedRows');
      _printMetric('ScenarioC.parse_duration_ms', '${sw.elapsedMilliseconds}');
      _printMetric('ScenarioC.rss_before_mb', _formatMb(rssBefore));
      _printMetric('ScenarioC.rss_after_mb', _formatMb(rssAfter));
      _printMetric('ScenarioC.rss_delta_mb', _formatMb(rssAfter - rssBefore));
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  // ---------------------------------------------------------------------------
  // Scenario D — Receipt Storage (1 MB + 5 MB) & Backup v5 Benchmark
  // ---------------------------------------------------------------------------
  test(
    'Scenario D: 1 MB + 5 MB receipt attachments & plain/encrypted Backup v5 benchmark',
    () async {
      final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final tempDir = await Directory.systemTemp.createTemp('wm_perf_bkp_');
      final restoreDir = await Directory.systemTemp.createTemp('wm_perf_rst_');
      final dbFile = File(p.join(tempDir.path, 'backup_src.db'));
      final rstDbFile = File(p.join(restoreDir.path, 'backup_rst.db'));
      final db = AppDatabase.forTesting(NativeDatabase(dbFile));
      final restoreDb = AppDatabase.forTesting(NativeDatabase(rstDbFile));

      try {
        final receiptService = ReceiptService(
          db,
          baseDirProvider: () async => tempDir,
        );
        final backupService = BackupService(db);
        final restoreBackupService = BackupService(restoreDb);
        final bankRepo = BankAccountRepository(db);
        final bankId = await bankRepo.createBank(name: 'Receipt Bank');
        await bankRepo.createAccount(
          bankId: bankId,
          name: 'TRY Main',
          currency: CurrencyCode.tryCurrency,
        );

        final bytes1Mb = _generateDeterministicBytes(1024 * 1024, 101);
        final bytes5Mb = _generateDeterministicBytes(5 * 1024 * 1024, 202);

        final attach1Sw = Stopwatch()..start();
        final r1 = await receiptService.attachFromBytes(
          bytes: bytes1Mb,
          originalFileName: 'receipt_1mb.png',
        );
        attach1Sw.stop();

        final attach5Sw = Stopwatch()..start();
        final r5 = await receiptService.attachFromBytes(
          bytes: bytes5Mb,
          originalFileName: 'receipt_5mb.png',
        );
        attach5Sw.stop();

        final verify1Sw = Stopwatch()..start();
        final status1 = await receiptService.verifyIntegrity(r1.id);
        verify1Sw.stop();
        expect(status1, ReceiptIntegrityStatus.valid);

        final verify5Sw = Stopwatch()..start();
        final status5 = await receiptService.verifyIntegrity(r5.id);
        verify5Sw.stop();
        expect(status5, ReceiptIntegrityStatus.valid);

        _printMetric(
          'ScenarioD.attach_1mb_ms',
          '${attach1Sw.elapsedMilliseconds}',
        );
        _printMetric(
          'ScenarioD.attach_5mb_ms',
          '${attach5Sw.elapsedMilliseconds}',
        );
        _printMetric(
          'ScenarioD.verify_sha256_1mb_ms',
          '${verify1Sw.elapsedMilliseconds}',
        );
        _printMetric(
          'ScenarioD.verify_sha256_5mb_ms',
          '${verify5Sw.elapsedMilliseconds}',
        );

        // Plain Backup v5 export + restore
        final plainExpSw = Stopwatch()..start();
        final plainJson = await backupService.exportToJsonString(
          attachmentsBaseDir: tempDir,
          includeAttachments: true,
        );
        plainExpSw.stop();
        final plainBytes = utf8.encode(plainJson).length;

        final plainRstSw = Stopwatch()..start();
        await restoreBackupService.restoreFromRawString(
          plainJson,
          attachmentsBaseDir: restoreDir,
        );
        plainRstSw.stop();

        _printMetric(
          'ScenarioD.plain_backup_export_ms',
          '${plainExpSw.elapsedMilliseconds}',
        );
        _printMetric('ScenarioD.plain_backup_bytes', '$plainBytes');
        _printMetric(
          'ScenarioD.plain_backup_restore_ms',
          '${plainRstSw.elapsedMilliseconds}',
        );
        expect(plainExpSw.elapsedMilliseconds, lessThan(30000));
        expect(plainRstSw.elapsedMilliseconds, lessThan(30000));

        // Encrypted Backup v5 (AES-256-GCM + PBKDF2-HMAC-SHA256 100k) export + restore
        const password = 'PerfAuditPassword2026!';
        final encExpSw = Stopwatch()..start();
        final encJson = await backupService.exportToJsonString(
          password: password,
          attachmentsBaseDir: tempDir,
          includeAttachments: true,
        );
        encExpSw.stop();
        final encBytes = utf8.encode(encJson).length;

        final encRstSw = Stopwatch()..start();
        await restoreBackupService.restoreFromRawString(
          encJson,
          password: password,
          attachmentsBaseDir: restoreDir,
        );
        encRstSw.stop();

        final restoredReceipts = await restoreDb
            .select(restoreDb.receiptAttachments)
            .get();
        expect(restoredReceipts.length, 2);

        _printMetric(
          'ScenarioD.encrypted_backup_export_ms',
          '${encExpSw.elapsedMilliseconds}',
        );
        _printMetric('ScenarioD.encrypted_backup_bytes', '$encBytes');
        _printMetric(
          'ScenarioD.encrypted_backup_restore_ms',
          '${encRstSw.elapsedMilliseconds}',
        );
        expect(encExpSw.elapsedMilliseconds, lessThan(60000));
        expect(encRstSw.elapsedMilliseconds, lessThan(60000));
      } finally {
        await db.close();
        await restoreDb.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
        if (await restoreDir.exists()) {
          await restoreDir.delete(recursive: true);
        }
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  // ---------------------------------------------------------------------------
  // Scenario E — Real Temp-File v4 -> v5 Migration Timing
  // ---------------------------------------------------------------------------
  test(
    'Scenario E: Real temp-file SQLite v4 -> v5 migration timing & integrity checks',
    () async {
      final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final tempDir = await Directory.systemTemp.createTemp('wm_perf_mig_');
      final dbFile = File(p.join(tempDir.path, 'whatmash_v4.db'));

      try {
        final epoch =
            DateTime(2026, 4, 15, 10, 0).millisecondsSinceEpoch ~/ 1000;
        final rawExecutor = NativeDatabase(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA foreign_keys = ON;');
            rawDb.execute('''
              CREATE TABLE banks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                type TEXT NOT NULL DEFAULT 'bank',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                icon_name TEXT NOT NULL DEFAULT 'account_balance',
                notes TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE accounts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                bank_id INTEGER NOT NULL REFERENCES banks(id),
                name TEXT NOT NULL,
                account_type TEXT NOT NULL DEFAULT 'current',
                currency TEXT NOT NULL,
                opening_balance_minor INTEGER NOT NULL DEFAULT 0,
                masked_account_number TEXT,
                account_identifier TEXT,
                description TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name_ar TEXT NOT NULL,
                name_tr TEXT NOT NULL,
                custom_name TEXT,
                kind TEXT NOT NULL DEFAULT 'expense',
                icon_name TEXT NOT NULL DEFAULT 'category',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                description TEXT,
                monthly_budget_minor INTEGER,
                budget_currency TEXT NOT NULL DEFAULT 'TRY',
                sort_order INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                is_system INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE transactions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                type TEXT NOT NULL,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                date INTEGER NOT NULL,
                notes TEXT,
                reference TEXT,
                source TEXT NOT NULL DEFAULT 'manual',
                dedupe_key TEXT UNIQUE,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE transfers (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_account_id INTEGER NOT NULL REFERENCES accounts(id),
                destination_account_id INTEGER NOT NULL REFERENCES accounts(id),
                source_amount_minor INTEGER NOT NULL,
                source_currency TEXT NOT NULL,
                destination_amount_minor INTEGER NOT NULL,
                destination_currency TEXT NOT NULL,
                exchange_rate REAL,
                description TEXT NOT NULL DEFAULT '',
                date INTEGER NOT NULL,
                notes TEXT,
                reference TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                counterparty TEXT NOT NULL,
                principal_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                direction TEXT NOT NULL,
                created_date INTEGER NOT NULL,
                due_date INTEGER,
                description TEXT NOT NULL DEFAULT '',
                linked_account_id INTEGER REFERENCES accounts(id),
                status TEXT NOT NULL DEFAULT 'active',
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debt_installments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,
                installment_number INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                paid_minor INTEGER NOT NULL DEFAULT 0,
                due_date INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                paid_at INTEGER,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debt_payments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,
                installment_id INTEGER REFERENCES debt_installments(id),
                account_id INTEGER REFERENCES accounts(id),
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                payment_date INTEGER NOT NULL,
                payment_kind TEXT NOT NULL DEFAULT 'cash_payment',
                cash_transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT UNIQUE,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE notification_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rule_type TEXT NOT NULL,
                title TEXT NOT NULL,
                hour INTEGER NOT NULL DEFAULT 21,
                minute INTEGER NOT NULL DEFAULT 0,
                day_of_month INTEGER,
                days_before_due INTEGER,
                is_enabled INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE monitored_bank_senders (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_type TEXT NOT NULL,
                sender_name TEXT NOT NULL,
                sender_identifier TEXT NOT NULL,
                bank_id INTEGER REFERENCES banks(id),
                account_id INTEGER REFERENCES accounts(id),
                is_enabled INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE pending_bank_suggestions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_type TEXT NOT NULL,
                sender_identifier TEXT NOT NULL,
                sender_rule_id INTEGER REFERENCES monitored_bank_senders(id),
                bank_id INTEGER REFERENCES banks(id),
                account_id INTEGER REFERENCES accounts(id),
                suggested_direction TEXT NOT NULL DEFAULT 'unknown',
                amount_minor INTEGER,
                currency TEXT,
                snippet TEXT NOT NULL,
                content_hash TEXT NOT NULL UNIQUE,
                received_at INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                resolved_transaction_id INTEGER REFERENCES transactions(id),
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE app_settings (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL,
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE database_migrations (
                version INTEGER PRIMARY KEY NOT NULL,
                description TEXT NOT NULL,
                applied_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_income_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_expense_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_occurrences (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rule_kind TEXT NOT NULL,
                rule_id INTEGER NOT NULL,
                scheduled_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                status TEXT NOT NULL DEFAULT 'pending',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                resolved_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscriptions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                billing_frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                start_date INTEGER NOT NULL,
                next_billing_date INTEGER NOT NULL,
                cancellation_date INTEGER,
                account_id INTEGER REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                status TEXT NOT NULL DEFAULT 'active',
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                reminder_enabled INTEGER NOT NULL DEFAULT 1,
                reminder_days_before INTEGER NOT NULL DEFAULT 2,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscription_billing_periods (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                subscription_id INTEGER NOT NULL REFERENCES subscriptions(id) ON DELETE CASCADE,
                period_start INTEGER NOT NULL,
                period_end INTEGER NOT NULL,
                due_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'upcoming',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                paid_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_batches (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                status TEXT NOT NULL DEFAULT 'staging',
                total_files INTEGER NOT NULL DEFAULT 0,
                total_rows INTEGER NOT NULL DEFAULT 0,
                committed_rows INTEGER NOT NULL DEFAULT 0,
                skipped_rows INTEGER NOT NULL DEFAULT 0,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_files (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id INTEGER NOT NULL REFERENCES statement_import_batches(id) ON DELETE CASCADE,
                file_name TEXT NOT NULL,
                file_format TEXT NOT NULL,
                file_sha256 TEXT NOT NULL,
                selected_bank_id INTEGER REFERENCES banks(id),
                selected_account_id INTEGER REFERENCES accounts(id),
                selected_currency TEXT,
                parser_name TEXT NOT NULL,
                parser_confidence REAL NOT NULL DEFAULT 0.0,
                unsupported_fields_json TEXT NOT NULL DEFAULT '[]',
                detected_account_identifier TEXT,
                account_identity_status TEXT NOT NULL DEFAULT 'unmapped',
                detected_currency TEXT,
                period_start INTEGER,
                period_end INTEGER,
                reported_opening_balance_minor INTEGER,
                reported_closing_balance_minor INTEGER,
                raw_headers_json TEXT NOT NULL DEFAULT '[]',
                column_mapping_json TEXT,
                section_label TEXT,
                status TEXT NOT NULL DEFAULT 'pending_mapping',
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_rows (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                file_id INTEGER NOT NULL REFERENCES statement_import_files(id) ON DELETE CASCADE,
                row_index INTEGER NOT NULL,
                transaction_date INTEGER,
                posting_date INTEGER,
                raw_description TEXT NOT NULL DEFAULT '',
                normalized_description TEXT NOT NULL DEFAULT '',
                reference_id TEXT,
                counterparty TEXT,
                credit_minor INTEGER,
                debit_minor INTEGER,
                currency TEXT,
                running_balance_minor INTEGER,
                raw_row_json TEXT NOT NULL DEFAULT '{}',
                suggested_classification TEXT NOT NULL DEFAULT 'unclassified',
                user_classification TEXT,
                category_id INTEGER REFERENCES categories(id),
                duplicate_status TEXT NOT NULL DEFAULT 'none',
                duplicate_existing_tx_id INTEGER REFERENCES transactions(id),
                duplicate_decision TEXT NOT NULL DEFAULT 'pending',
                transfer_match_status TEXT NOT NULL DEFAULT 'none',
                matched_counterpart_row_id INTEGER,
                transfer_destination_account_id INTEGER REFERENCES accounts(id),
                is_reversal_or_cancelled INTEGER NOT NULL DEFAULT 0,
                is_uncertain INTEGER NOT NULL DEFAULT 0,
                uncertainty_reason TEXT,
                approval_status TEXT NOT NULL DEFAULT 'pending',
                committed_transaction_id INTEGER REFERENCES transactions(id),
                committed_transfer_id INTEGER REFERENCES transfers(id),
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_reconciliation_results (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                file_id INTEGER NOT NULL REFERENCES statement_import_files(id) ON DELETE CASCADE,
                reported_opening_minor INTEGER,
                reported_closing_minor INTEGER,
                total_credits_minor INTEGER NOT NULL DEFAULT 0,
                total_debits_minor INTEGER NOT NULL DEFAULT 0,
                expected_closing_minor INTEGER,
                difference_minor INTEGER,
                account_period_expected_minor INTEGER,
                status TEXT NOT NULL DEFAULT 'unavailable',
                suspicious_row_indices_json TEXT NOT NULL DEFAULT '[]',
                diagnostic_notes TEXT NOT NULL DEFAULT '',
                exceptional_override_confirmed INTEGER NOT NULL DEFAULT 0,
                exceptional_override_reason TEXT,
                computed_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_audit_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id INTEGER NOT NULL REFERENCES statement_import_batches(id) ON DELETE CASCADE,
                file_id INTEGER REFERENCES statement_import_files(id),
                row_id INTEGER REFERENCES statement_import_rows(id),
                event_type TEXT NOT NULL,
                details_json TEXT NOT NULL DEFAULT '{}',
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE todo_categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name_ar TEXT NOT NULL,
                name_tr TEXT NOT NULL,
                custom_name TEXT,
                icon_name TEXT NOT NULL DEFAULT 'checklist',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                sort_order INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                is_system INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE todo_tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                description TEXT,
                category_id INTEGER REFERENCES todo_categories(id) ON DELETE SET NULL,
                custom_category TEXT,
                priority TEXT NOT NULL DEFAULT 'medium',
                status TEXT NOT NULL DEFAULT 'pending',
                due_date INTEGER,
                reminder_at INTEGER,
                completed_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE todo_notification_settings (
                id INTEGER PRIMARY KEY NOT NULL,
                reminders_enabled INTEGER NOT NULL DEFAULT 1,
                upcoming_enabled INTEGER NOT NULL DEFAULT 1,
                upcoming_minutes_before INTEGER NOT NULL DEFAULT 60,
                overdue_enabled INTEGER NOT NULL DEFAULT 1,
                overdue_notify_hour INTEGER NOT NULL DEFAULT 9,
                overdue_notify_minute INTEGER NOT NULL DEFAULT 0,
                custom_templates_json TEXT NOT NULL DEFAULT '[]',
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE INDEX idx_todo_tasks_status_due ON todo_tasks (status, due_date);
              CREATE INDEX idx_todo_tasks_category ON todo_tasks (category_id);
            ''');

            for (var v = 1; v <= 4; v++) {
              rawDb.execute(
                "INSERT INTO database_migrations (version, description, applied_at) VALUES ($v, 'v$v', $epoch);",
              );
            }
            rawDb.execute(
              "INSERT INTO banks (id, name, created_at, updated_at) VALUES (1, 'Ziraat Bankası', $epoch, $epoch);",
            );
            rawDb.execute(
              "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, masked_account_number, account_identifier, created_at, updated_at) VALUES (1, 1, 'Ziraat TL', 'TRY', 1000000, '****1111', 'TR000000000000000000001111', $epoch, $epoch);",
            );
            rawDb.execute(
              "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, masked_account_number, account_identifier, created_at, updated_at) VALUES (2, 1, 'Ziraat USD', 'USD', 50000, '****2222', 'TR000000000000000000002222', $epoch, $epoch);",
            );
            rawDb.execute(
              "INSERT INTO categories (id, name_ar, name_tr, kind, is_system, created_at, updated_at) VALUES (1, 'الطعام', 'Yemek', 'expense', 1, $epoch, $epoch);",
            );
            rawDb.execute(
              "INSERT INTO categories (id, name_ar, name_tr, kind, is_system, created_at, updated_at) VALUES (2, 'الراتب', 'Maaş', 'income', 1, $epoch, $epoch);",
            );
            // Populate 500 synthetic v4 transactions for realistic migration sizing.
            rawDb.execute('BEGIN TRANSACTION;');
            for (var i = 1; i <= 500; i++) {
              final type = i % 5 == 0 ? 'income' : 'expense';
              final accId = i % 4 == 0 ? 2 : 1;
              final curr = accId == 2 ? 'USD' : 'TRY';
              final catId = type == 'income' ? 2 : 1;
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, category_id, amount_minor, currency, description, date, created_at, updated_at) VALUES ($i, '$type', $accId, $catId, ${1000 + i * 10}, '$curr', 'V4 Tx $i', ${epoch + i * 60}, $epoch, $epoch);",
              );
            }
            rawDb.execute('COMMIT;');
            rawDb.execute(
              "INSERT INTO todo_categories (id, name_ar, name_tr, is_system, created_at, updated_at) VALUES (1, 'عمل', 'İş', 1, $epoch, $epoch);",
            );
            rawDb.execute(
              "INSERT INTO todo_tasks (id, title, category_id, priority, status, due_date, created_at, updated_at) VALUES (1, 'V4 task', 1, 'high', 'pending', $epoch, $epoch, $epoch);",
            );
            rawDb.execute(
              "INSERT INTO todo_notification_settings (id, reminders_enabled, updated_at) VALUES (1, 1, $epoch);",
            );
            rawDb.execute('PRAGMA user_version = 4;');
          },
        );
        await rawExecutor.ensureOpen(const _V4RawUser());
        await rawExecutor.close();

        final v4SizeBytes = await dbFile.length();

        final migSw = Stopwatch()..start();
        final migratedDb = AppDatabase.forTesting(NativeDatabase(dbFile));
        final versionRows = await migratedDb
            .customSelect('PRAGMA user_version')
            .get();
        migSw.stop();
        expect(versionRows.single.data.values.first, 6);

        final integritySw = Stopwatch()..start();
        final integrityRows = await migratedDb
            .customSelect('PRAGMA integrity_check')
            .get();
        final fkRows = await migratedDb
            .customSelect('PRAGMA foreign_key_check')
            .get();
        integritySw.stop();

        final integrityResult = integrityRows.single.data.values.first
            .toString();
        expect(integrityResult, 'ok');
        expect(fkRows, isEmpty);

        final tableCountRow = await migratedDb
            .customSelect(
              "SELECT COUNT(*) AS cnt FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
            )
            .getSingle();
        final tableCount = tableCountRow.read<int>('cnt');
        expect(tableCount, 36);

        final migratedTxCount =
            (await migratedDb.select(migratedDb.transactions).get()).length;
        expect(migratedTxCount, 500);

        await migratedDb.close();

        _printMetric('ScenarioE.v4_file_size_kb', _formatKb(v4SizeBytes));
        _printMetric(
          'ScenarioE.v4_to_v5_migration_ms',
          '${migSw.elapsedMilliseconds}',
        );
        _printMetric(
          'ScenarioE.post_migration_pragmas_ms',
          '${integritySw.elapsedMilliseconds}',
        );
        _printMetric(
          'ScenarioE.post_migration_integrity_check',
          integrityResult,
        );
        _printMetric(
          'ScenarioE.post_migration_fk_violations',
          '${fkRows.length}',
        );
        _printMetric('ScenarioE.post_migration_table_count', '$tableCount');
        expect(migSw.elapsedMilliseconds, lessThan(10000));
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
      }
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
