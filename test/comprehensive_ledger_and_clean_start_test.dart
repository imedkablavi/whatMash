import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/category_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/balance_service.dart';
import 'package:whatmash/services/report_service.dart';
import 'package:whatmash/services/widget_sync_service.dart';

AppDatabase _openFileDb(File dbFile) {
  return AppDatabase.forTesting(
    DatabaseConnection(NativeDatabase(dbFile), closeStreamsSynchronously: true),
  );
}

void main() {
  group('Comprehensive ledger, clean-start & restart persistence QA', () {
    late Directory tempDir;
    late File dbFile;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('whatmash_ledger_qa_');
      dbFile = File(p.join(tempDir.path, 'qa_ledger.sqlite'));
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'full clean-start lifecycle (§5A, §5B, §11) survives close & reopen with exact cross-surface invariants',
      () async {
        // ---- SESSION 1: Create banks, accounts, categories, and full lifecycle ----
        var db = _openFileDb(dbFile);
        var bankRepo = BankAccountRepository(db);
        var txRepo = TransactionRepository(db);
        var catRepo = CategoryRepository(db);
        var debtRepo = DebtRepository(db);
        var recurringRepo = RecurringRepository(db);
        var subRepo = SubscriptionRepository(db);
        var balanceSvc = BalanceService(db);

        final today = DateTime.now();
        final todayMid = DateTime(today.year, today.month, today.day, 12, 0);
        final periodStart = DateTime(today.year, today.month, 1);
        final periodEnd = DateTime(
          today.year,
          today.month + 1,
          0,
          23,
          59,
          59,
          999,
        );

        final ziraatId = await bankRepo.createBank(name: 'Ziraat Bankası');
        final vakifId = await bankRepo.createBank(name: 'VakıfBank');

        // Clean-start Ziraat 5001 at 0.00 TRY
        final z5001Id = await bankRepo.createAccount(
          bankId: ziraatId,
          name: 'Ziraat 5001',
          currency: CurrencyCode.tryCurrency,
          maskedAccountNumber: '****5001',
          openingBalanceMinor: 0,
          openingBalanceDate: periodStart,
          openingBalanceSource: 'bank_confirmed',
        );
        // Same-bank TRY account
        final z5002Id = await bankRepo.createAccount(
          bankId: ziraatId,
          name: 'Ziraat 5002',
          currency: CurrencyCode.tryCurrency,
          maskedAccountNumber: '****5002',
          openingBalanceMinor: 0,
          openingBalanceDate: periodStart,
          openingBalanceSource: 'manual',
        );
        // Cross-bank TRY account
        final vakifTryId = await bankRepo.createAccount(
          bankId: vakifId,
          name: 'Vakıf TRY',
          currency: CurrencyCode.tryCurrency,
          maskedAccountNumber: '****9001',
          openingBalanceMinor: 50000, // 500.00 TRY
          openingBalanceDate: periodStart,
          openingBalanceSource: 'manual',
        );
        // Independent USD account
        final zUsdId = await bankRepo.createAccount(
          bankId: ziraatId,
          name: 'Ziraat USD',
          currency: CurrencyCode.usd,
          maskedAccountNumber: '****5008',
          openingBalanceMinor: 10000, // $100.00
          openingBalanceDate: periodStart,
          openingBalanceSource: 'bank_confirmed',
        );

        final incomeCatId = await catRepo.createCategory(
          nameAr: 'راتب',
          nameTr: 'Maaş',
          kind: 'income',
        );
        final expenseCatId = await catRepo.createCategory(
          nameAr: 'بقالة',
          nameTr: 'Market',
          kind: 'expense',
        );

        // Verify initial clean-start 0.00 TRY
        var snap5001 = await balanceSvc.computeAccountSnapshot(z5001Id);
        expect(snap5001.currentBalanceMinor, 0);

        // Update opening balance to 28.00 TRY, verify, then move to 1,000.00 TRY
        await bankRepo.updateOpeningBalance(
          accountId: z5001Id,
          openingBalanceMinor: 2800,
          openingBalanceDate: periodStart,
          source: 'bank_confirmed',
        );
        snap5001 = await balanceSvc.computeAccountSnapshot(z5001Id);
        expect(snap5001.currentBalanceMinor, 2800);

        await bankRepo.updateOpeningBalance(
          accountId: z5001Id,
          openingBalanceMinor: 100000,
          openingBalanceDate: periodStart,
          source: 'bank_confirmed',
        );

        // 1,000.00 + 125.50 - 25.25 - 100.00 = 1,000.25 TRY (100025 minor)
        await txRepo.addIncome(
          accountId: z5001Id,
          amountMinor: 12550,
          currency: CurrencyCode.tryCurrency,
          categoryId: incomeCatId,
          date: todayMid,
          description: 'Refund',
        );
        final expSmallId = await txRepo.addExpense(
          accountId: z5001Id,
          amountMinor: 2525,
          currency: CurrencyCode.tryCurrency,
          categoryId: expenseCatId,
          date: todayMid,
          description: 'Coffee',
        );
        final exp100Id = await txRepo.addExpense(
          accountId: z5001Id,
          amountMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          categoryId: expenseCatId,
          date: todayMid,
          description: 'Grocery Run',
        );

        snap5001 = await balanceSvc.computeAccountSnapshot(z5001Id);
        expect(snap5001.currentBalanceMinor, 100025);

        // Edit 100.00 -> 80.00 => 1,020.25 TRY (102025 minor)
        await txRepo.updateTransaction(id: exp100Id, amountMinor: 8000);
        snap5001 = await balanceSvc.computeAccountSnapshot(z5001Id);
        expect(snap5001.currentBalanceMinor, 102025);

        // Void a transaction (50.00) -> excluded from balance, preserved in history
        final voidCandidateId = await txRepo.addExpense(
          accountId: z5001Id,
          amountMinor: 5000,
          currency: CurrencyCode.tryCurrency,
          categoryId: expenseCatId,
          date: todayMid,
          description: 'Duplicate Charge',
        );
        expect(
          (await balanceSvc.computeAccountSnapshot(
            z5001Id,
          )).currentBalanceMinor,
          97025,
        );
        await txRepo.voidTransaction(voidCandidateId, reason: 'Bank reversed');
        expect(
          (await balanceSvc.computeAccountSnapshot(
            z5001Id,
          )).currentBalanceMinor,
          102025,
        );
        final voidedRow = await (db.select(
          db.transactions,
        )..where((t) => t.id.equals(voidCandidateId))).getSingle();
        expect(voidedRow.isVoided, isTrue);
        expect(voidedRow.voidReason, 'Bank reversed');

        // Delete a temporary expense (15.00) -> completely removed
        final delCandidateId = await txRepo.addExpense(
          accountId: z5001Id,
          amountMinor: 1500,
          currency: CurrencyCode.tryCurrency,
          categoryId: expenseCatId,
          date: todayMid,
          description: 'Entered by mistake',
        );
        expect(
          (await balanceSvc.computeAccountSnapshot(
            z5001Id,
          )).currentBalanceMinor,
          100525,
        );
        await txRepo.deleteTransaction(delCandidateId);
        expect(
          (await balanceSvc.computeAccountSnapshot(
            z5001Id,
          )).currentBalanceMinor,
          102025,
        );
        expect(
          await (db.select(
            db.transactions,
          )..where((t) => t.id.equals(delCandidateId))).getSingleOrNull(),
          isNull,
        );

        // USD independence: adding $50.00 income & $12.34 expense never touches TRY
        await txRepo.addIncome(
          accountId: zUsdId,
          amountMinor: 5000,
          currency: CurrencyCode.usd,
          categoryId: incomeCatId,
          date: todayMid,
          description: 'USD Freelance',
        );
        await txRepo.addExpense(
          accountId: zUsdId,
          amountMinor: 1234,
          currency: CurrencyCode.usd,
          categoryId: expenseCatId,
          date: todayMid,
          description: 'Cloud Hosting',
        );
        expect(
          (await balanceSvc.computeAccountSnapshot(zUsdId)).currentBalanceMinor,
          13766, // 100.00 + 50.00 - 12.34 = $137.66
        );
        expect(
          (await balanceSvc.computeAccountSnapshot(
            z5001Id,
          )).currentBalanceMinor,
          102025,
        );

        // Same-bank transfer: 5001 -> 5002 (200.00 TRY)
        await txRepo.addTransfer(
          sourceAccountId: z5001Id,
          destinationAccountId: z5002Id,
          sourceAmountMinor: 20000,
          destinationAmountMinor: 20000,
          date: todayMid,
          description: 'Same-bank move',
        );
        // Cross-bank transfer: 5001 -> Vakif TRY (50.00 TRY)
        await txRepo.addTransfer(
          sourceAccountId: z5001Id,
          destinationAccountId: vakifTryId,
          sourceAmountMinor: 5000,
          destinationAmountMinor: 5000,
          date: todayMid,
          description: 'Cross-bank move',
        );

        // Debt repayment (30.00) & collection (40.00) on Ziraat 5001
        final debtOwedId = await debtRepo.createDebt(
          counterparty: 'Ahmet',
          principalMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: todayMid,
          linkedAccountId: z5001Id,
        );
        await debtRepo.recordPayment(
          debtId: debtOwedId,
          amountMinor: 3000,
          paymentDate: todayMid,
          accountId: z5001Id,
        );
        final debtToMeId = await debtRepo.createDebt(
          counterparty: 'Mehmet',
          principalMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_to_me',
          createdDate: todayMid,
          linkedAccountId: z5001Id,
        );
        await debtRepo.recordPayment(
          debtId: debtToMeId,
          amountMinor: 4000,
          paymentDate: todayMid,
          accountId: z5001Id,
        );

        // Protected debt transaction cannot be edited, voided, or deleted directly
        final debtTx = await (db.select(
          db.transactions,
        )..where((t) => t.type.equals('debt_repayment'))).getSingle();
        await expectLater(
          txRepo.updateTransaction(id: debtTx.id, amountMinor: 1000),
          throwsA(isA<ProtectedEntityException>()),
        );
        await expectLater(
          txRepo.voidTransaction(debtTx.id, reason: 'No'),
          throwsA(isA<ProtectedEntityException>()),
        );
        await expectLater(
          txRepo.deleteTransaction(debtTx.id),
          throwsA(isA<ProtectedEntityException>()),
        );

        // Recurring income (500.00 TRY) confirmed payment on Ziraat 5001
        final recIncomeRuleId = await recurringRepo.createIncomeRule(
          name: 'Monthly Stipend',
          amountMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: z5001Id,
          categoryId: incomeCatId,
          recordingMode: 'confirmation',
          startDate: todayMid,
          nextScheduledDate: todayMid,
        );
        final recResult = await recurringRepo.processDueOccurrences(
          now: todayMid,
        );
        expect(recResult.pendingCreated, 1);
        final pendingOcc = (await recurringRepo.getOccurrences(
          ruleKind: 'income',
          ruleId: recIncomeRuleId,
        )).single;
        await recurringRepo.confirmOccurrence(
          pendingOcc.id,
          accountId: z5001Id,
          actualDate: todayMid,
        );

        // Subscription (75.00 TRY) confirmed/paid on Ziraat 5001
        final subId = await subRepo.createSubscription(
          name: 'Music Pro',
          amountMinor: 7500,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: todayMid,
          nextBillingDate: todayMid,
          accountId: z5001Id,
          categoryId: expenseCatId,
          recordingMode: 'confirmation',
        );
        final subProcess = await subRepo.processDueBillingPeriods(
          now: todayMid,
        );
        expect(subProcess.periodsCreated, 1);
        final subPeriod = (await subRepo.getBillingHistory(
          subscriptionId: subId,
        )).single;
        await subRepo.markPeriodPaid(
          subPeriod.id,
          accountId: z5001Id,
          paidAt: todayMid,
        );

        // Close SQLite completely to force real disk persistence check!
        await db.close();

        // ---- SESSION 2: Reopen from disk and check cross-surface invariants ----
        expect(dbFile.existsSync(), isTrue);
        db = _openFileDb(dbFile);
        addTearDown(() async => db.close());

        balanceSvc = BalanceService(db);
        final reportSvc = ReportService(db, balanceService: balanceSvc);
        final widgetSvc = WidgetSyncService(db, balanceService: balanceSvc);

        // Expected exact minor units on Ziraat 5001:
        //   102025 (after opening 1000.00 + 125.50 - 25.25 - 80.00)
        //   - 20000 (same-bank transfer out)
        //   - 5000  (cross-bank transfer out)
        //   - 3000  (debt repayment)
        //   + 4000  (debt collection)
        //   + 50000 (recurring income confirmed)
        //   - 7500  (subscription paid)
        // = 120525 minor (1,205.25 TRY)
        final expected5001 = 120525;
        final expected5002 = 20000;
        final expectedVakif = 55000; // 500.00 + 50.00
        final expectedUsd = 13766; // $100.00 + $50.00 - $12.34

        final allSnaps = await balanceSvc.computeAllSnapshots();
        final snapMap = {for (final s in allSnaps) s.account.id: s};
        expect(snapMap[z5001Id]!.currentBalanceMinor, expected5001);
        expect(snapMap[z5002Id]!.currentBalanceMinor, expected5002);
        expect(snapMap[vakifTryId]!.currentBalanceMinor, expectedVakif);
        expect(snapMap[zUsdId]!.currentBalanceMinor, expectedUsd);

        // Verify raw DB rows independently match BalanceService
        final rawTxs = await db.select(db.transactions).get();
        final rawTransfers = await db.select(db.transfers).get();
        var manual5001 = snapMap[z5001Id]!.openingBalanceMinor;
        for (final t in rawTxs) {
          if (t.accountId != z5001Id || t.isVoided) continue;
          if (t.type == 'income' || t.type == 'debt_collection') {
            manual5001 += t.amountMinor;
          } else if (t.type == 'expense' || t.type == 'debt_repayment') {
            manual5001 -= t.amountMinor;
          }
        }
        for (final tr in rawTransfers) {
          if (tr.sourceAccountId == z5001Id) manual5001 -= tr.sourceAmountMinor;
          if (tr.destinationAccountId == z5001Id) {
            manual5001 += tr.destinationAmountMinor;
          }
        }
        expect(manual5001, expected5001);
        expect(expSmallId, greaterThan(0));

        // Verify ReportService matches BalanceService & excludes transfers/debts/voids
        final periodSummary = await reportSvc.getPeriodSummary(
          start: periodStart,
          end: periodEnd,
        );
        // Ordinary TRY income: 125.50 (refund) + 500.00 (recurring) = 625.50 (62550)
        // Ordinary TRY expense: 25.25 + 80.00 + 75.00 = 180.25 (18025)
        // Ordinary USD income: 50.00 (5000); USD expense: 12.34 (1234)
        expect(periodSummary.income.tryMinor, 62550);
        expect(periodSummary.expense.tryMinor, 18025);
        expect(periodSummary.net.tryMinor, 62550 - 18025);
        expect(periodSummary.income.usdMinor, 5000);
        expect(periodSummary.expense.usdMinor, 1234);
        expect(periodSummary.net.usdMinor, 5000 - 1234);
        expect(periodSummary.transferCount, 2);

        final breakdowns = await reportSvc.getAccountBreakdowns(
          start: periodStart,
          end: periodEnd,
        );
        final bdMap = {for (final b in breakdowns) b.account.id: b};
        expect(bdMap[z5001Id]!.currentBalanceMinor, expected5001);
        expect(bdMap[z5002Id]!.currentBalanceMinor, expected5002);
        expect(bdMap[vakifTryId]!.currentBalanceMinor, expectedVakif);
        expect(bdMap[zUsdId]!.currentBalanceMinor, expectedUsd);

        // Verify WidgetSyncService snapshot matches ReportService down to exact minor unit
        final widgetSnap = await widgetSvc.buildSnapshot(
          start: periodStart,
          end: periodEnd,
          periodLabel: 'QA Month',
          localeCode: 'tr',
          updatedAt: todayMid,
        );
        expect(widgetSnap.hasData, isTrue);
        expect(
          widgetSnap.incomeTry,
          MoneyFormatter.format(
            periodSummary.income.tryMinor,
            CurrencyCode.tryCurrency,
          ),
        );
        expect(
          widgetSnap.outcomeTry,
          MoneyFormatter.format(
            periodSummary.expense.tryMinor,
            CurrencyCode.tryCurrency,
          ),
        );
        expect(
          widgetSnap.incomeUsd,
          MoneyFormatter.format(
            periodSummary.income.usdMinor,
            CurrencyCode.usd,
          ),
        );
        expect(
          widgetSnap.outcomeUsd,
          MoneyFormatter.format(
            periodSummary.expense.usdMinor,
            CurrencyCode.usd,
          ),
        );
        expect(widgetSnap.hasIncomeUsd, isTrue);
        expect(widgetSnap.hasOutcomeUsd, isTrue);
        expect(
          widgetSnap.subscriptionsTry,
          MoneyFormatter.format(7500, CurrencyCode.tryCurrency),
        );
      },
    );

    test(
      'future-dated transactions & timezone boundaries (§5E) isolate current, pre-anchor, and projected balances',
      () async {
        final db = _openFileDb(dbFile);
        addTearDown(() async => db.close());

        final bankRepo = BankAccountRepository(db);
        final txRepo = TransactionRepository(db);
        final balanceSvc = BalanceService(db);

        final bankId = await bankRepo.createBank(name: 'Ziraat Bankası');
        final anchorDay = DateTime(2026, 6, 10);
        final asOfDay = DateTime(2026, 6, 15);

        final accId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'Anchor QA Account',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 50000, // 500.00 TRY
          openingBalanceDate: anchorDay,
          openingBalanceSource: 'bank_confirmed',
        );

        // 1. Pre-anchor movement (2026-06-09 23:59) -> excluded, counted in preAnchorMovementCount
        await txRepo.addExpense(
          accountId: accId,
          amountMinor: 9900,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 9, 23, 59),
          description: 'Before anchor',
        );

        // 2. Same-day opening anchor (2026-06-10 00:00) -> INCLUDED in currentBalanceMinor
        await txRepo.addIncome(
          accountId: accId,
          amountMinor: 10000, // +100.00
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 10, 0, 0),
          description: 'Anchor day morning',
        );

        // 3. UTC near-midnight timestamp normalized to local day safely
        final utcNearMidnight = DateTime.utc(2026, 6, 15, 23, 30);
        final localNearMidnight = utcNearMidnight.toLocal();
        final expectedInCurrent = !localNearMidnight.isAfter(
          DateTime(asOfDay.year, asOfDay.month, asOfDay.day, 23, 59, 59, 999),
        );
        await txRepo.addIncome(
          accountId: accId,
          amountMinor: 2500, // +25.00
          currency: CurrencyCode.tryCurrency,
          date: utcNearMidnight,
          description: 'UTC near midnight',
        );

        // 4. Future-dated transaction (2026-06-25) -> excluded from currentBalanceMinor, included in projected
        await txRepo.addExpense(
          accountId: accId,
          amountMinor: 15000, // -150.00
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 25, 10, 0),
          description: 'Future scheduled rent',
        );

        final snap = await balanceSvc.computeAccountSnapshot(
          accId,
          asOf: asOfDay,
        );

        expect(snap.preAnchorMovementCount, 1);
        final expectedCurrent = expectedInCurrent ? 62500 : 60000;
        final expectedFutureDelta = expectedInCurrent ? -15000 : -12500;
        final expectedFutureCount = expectedInCurrent ? 1 : 2;

        expect(snap.currentBalanceMinor, expectedCurrent);
        expect(snap.futureScheduledDeltaMinor, expectedFutureDelta);
        expect(snap.futureScheduledMovementCount, expectedFutureCount);
        expect(
          snap.projectedBalanceMinor,
          expectedCurrent + expectedFutureDelta,
        );
        expect(snap.projectedBalanceMinor, 47500);
      },
    );
  });
}
