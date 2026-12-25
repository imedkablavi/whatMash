import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/budget_repository.dart';
import 'package:whatmash/data/repositories/category_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/savings_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/balance_service.dart';
import 'package:whatmash/services/report_service.dart';
import 'package:whatmash/services/statements/statement_import_service.dart';
import 'package:whatmash/services/widget_sync_service.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late BankAccountRepository bankAccountRepo;
  late TransactionRepository txRepo;
  late BudgetRepository budgetRepo;
  late CategoryRepository categoryRepo;
  late SavingsRepository savingsRepo;
  late DebtRepository debtRepo;
  late BalanceService balanceService;
  late ReportService reportService;
  late WidgetSyncService widgetSyncService;
  late StatementImportService importService;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankAccountRepo = BankAccountRepository(db);
    txRepo = TransactionRepository(db);
    budgetRepo = BudgetRepository(db);
    categoryRepo = CategoryRepository(db);
    savingsRepo = SavingsRepository(db);
    debtRepo = DebtRepository(db);
    balanceService = BalanceService(db);
    reportService = ReportService(db, balanceService: balanceService);
    widgetSyncService = WidgetSyncService(db, balanceService: balanceService);
    importService = StatementImportService(db);
  });

  tearDown(() async {
    widgetSyncService.dispose();
    await db.close();
  });

  group('Opening Balance Anchor & Exact Minor Units', () {
    test(
      'stores 28.00 TRY as exact 2800 minor units without rounding/scaling bugs',
      () async {
        expect(MoneyFormatter.parseToMinor('28.00'), 2800);
        expect(MoneyFormatter.parseToMinor('28,00'), 2800);
        expect(MoneyFormatter.parseToMinor('28'), 2800);
        expect(MoneyFormatter.parseToMinor('28.5'), 2850);

        final bankId = await bankAccountRepo.createBank(name: 'Test Bank');
        final accountId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Anchor Checking',
          currency: CurrencyCode.tryCurrency,
        );

        final anchorDate = DateTime(2026, 6, 15);
        await bankAccountRepo.updateOpeningBalance(
          accountId: accountId,
          openingBalanceMinor: 2800,
          openingBalanceDate: anchorDate,
          source: 'manual',
        );

        final stored = await bankAccountRepo.getAccountById(accountId);
        expect(stored, isNotNull);
        expect(stored!.openingBalanceMinor, 2800);
        expect(stored.openingBalanceDate, anchorDate);
        expect(stored.openingBalanceSource, 'manual');

        final snap = await balanceService.computeAccountSnapshot(accountId);
        expect(snap.openingBalanceMinor, 2800);
        expect(snap.currentBalanceMinor, 2800);
        expect(
          MoneyFormatter.format(
            snap.currentBalanceMinor,
            CurrencyCode.tryCurrency,
          ),
          '₺28.00',
        );
      },
    );

    test(
      'excludes pre-anchor transactions & transfers from currentBalance while keeping DB history; includes on/after anchor',
      () async {
        final bankId = await bankAccountRepo.createBank(name: 'Anchor Bank');
        final mainId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Main TRY',
          currency: CurrencyCode.tryCurrency,
        );
        final sideId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Side TRY',
          currency: CurrencyCode.tryCurrency,
        );

        final anchorDate = DateTime(2026, 6, 15);
        await bankAccountRepo.updateOpeningBalance(
          accountId: mainId,
          openingBalanceMinor: 2800, // 28.00 TRY
          openingBalanceDate: anchorDate,
          source: 'bank_confirmed',
        );

        // Strictly BEFORE 2026-06-15 (must be preserved in DB, excluded from balance).
        await txRepo.addIncome(
          accountId: mainId,
          amountMinor: 100000, // +1,000.00
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 14, 23, 59, 59),
          description: 'Pre-anchor income',
        );
        await txRepo.addExpense(
          accountId: mainId,
          amountMinor: 40000, // -400.00
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 1),
          description: 'Pre-anchor expense',
        );
        await txRepo.addTransfer(
          sourceAccountId: mainId,
          destinationAccountId: sideId,
          sourceAmountMinor: 15000, // -150.00 out of mainId
          destinationAmountMinor: 15000,
          date: DateTime(2026, 6, 10),
          description: 'Pre-anchor transfer',
        );

        // ON and AFTER 2026-06-15 (must be included in balance).
        await txRepo.addIncome(
          accountId: mainId,
          amountMinor: 5000, // +50.00 (exact anchor day start)
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 15, 0, 0, 0),
          description: 'On-anchor income',
        );
        await txRepo.addExpense(
          accountId: mainId,
          amountMinor: 1250, // -12.50
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 16, 14, 30),
          description: 'Post-anchor expense',
        );
        await txRepo.addTransfer(
          sourceAccountId: sideId,
          destinationAccountId: mainId,
          sourceAmountMinor: 3000, // +30.00 into mainId
          destinationAmountMinor: 3000,
          date: DateTime(2026, 6, 20),
          description: 'Post-anchor transfer in',
        );

        final snap = await balanceService.computeAccountSnapshot(mainId);
        expect(snap.openingBalanceMinor, 2800);
        expect(snap.preAnchorMovementCount, 3); // 2 txs + 1 transfer
        // Delta on/after 2026-06-15: +5000 - 1250 + 3000 = +6750
        expect(snap.postedDeltaMinor, 6750);
        expect(snap.currentBalanceMinor, 2800 + 6750); // 9550

        // All history rows remain intact in the DB.
        final allMainTxs = await txRepo.getTransactions(
          filter: TransactionFilter(accountId: mainId),
        );
        expect(allMainTxs, hasLength(4));
        final allTransfers = await txRepo.getTransfers(
          filter: TransactionFilter(accountId: mainId),
        );
        expect(allTransfers, hasLength(2));

        // Changing effective date recalculates balance accurately without deleting history.
        await bankAccountRepo.updateOpeningBalance(
          accountId: mainId,
          openingBalanceMinor: 2800,
          openingBalanceDate: DateTime(2026, 6, 1),
          source: 'manual',
        );
        final movedEarlier = await balanceService.computeAccountSnapshot(
          mainId,
        );
        expect(movedEarlier.preAnchorMovementCount, 0);
        // 2800 + (100000 - 40000 - 15000 + 5000 - 1250 + 3000) = 2800 + 51750 = 54550
        expect(movedEarlier.currentBalanceMinor, 54550);

        // Moving anchor past all movements excludes all 6 movements while preserving rows.
        await bankAccountRepo.updateOpeningBalance(
          accountId: mainId,
          openingBalanceMinor: 2800,
          openingBalanceDate: DateTime(2026, 7, 1),
          source: 'manual',
        );
        final movedLater = await balanceService.computeAccountSnapshot(mainId);
        expect(movedLater.preAnchorMovementCount, 6);
        expect(movedLater.postedDeltaMinor, 0);
        expect(movedLater.currentBalanceMinor, 2800);
        expect(
          await txRepo.getTransactions(
            filter: TransactionFilter(accountId: mainId),
          ),
          hasLength(4),
        );
      },
    );

    test(
      'parity across BalanceService, BankAccountRepository, ReportService, and WidgetSyncService',
      () async {
        final bankId = await bankAccountRepo.createBank(name: 'Parity Bank');
        final tryId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'TRY Account',
          currency: CurrencyCode.tryCurrency,
        );
        final usdId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'USD Account',
          currency: CurrencyCode.usd,
        );

        await bankAccountRepo.updateOpeningBalance(
          accountId: tryId,
          openingBalanceMinor: 2800,
          openingBalanceDate: DateTime(2026, 6, 15),
          source: 'manual',
        );
        await bankAccountRepo.updateOpeningBalance(
          accountId: usdId,
          openingBalanceMinor: 10000, // $100.00
          source: 'manual',
        );

        // Pre-anchor TRY tx (excluded from balance).
        await txRepo.addIncome(
          accountId: tryId,
          amountMinor: 99900,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 1),
        );
        // In-period TRY & USD transactions.
        await txRepo.addIncome(
          accountId: tryId,
          amountMinor: 25000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 16),
        );
        await txRepo.addExpense(
          accountId: tryId,
          amountMinor: 7500,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 18),
        );
        await txRepo.addIncome(
          accountId: usdId,
          amountMinor: 5000,
          currency: CurrencyCode.usd,
          date: DateTime(2026, 6, 17),
        );
        await txRepo.addExpense(
          accountId: usdId,
          amountMinor: 2000,
          currency: CurrencyCode.usd,
          date: DateTime(2026, 6, 19),
        );

        final bsTotals = await balanceService.computeTotalsByCurrency(
          activeOnly: true,
        );
        final repoTotals = await bankAccountRepo.computeTotalsByCurrency(
          activeOnly: true,
        );
        final breakdowns = await reportService.getAccountBreakdowns(
          start: DateTime(2026, 6, 15),
          end: DateTime(2026, 6, 30, 23, 59, 59),
          activeOnly: true,
        );

        final tryExpected = 2800 + 25000 - 7500; // 20300
        final usdExpected = 10000 + 5000 - 2000; // 13000

        expect(bsTotals.tryMinor, tryExpected);
        expect(bsTotals.usdMinor, usdExpected);
        expect(repoTotals.tryMinor, bsTotals.tryMinor);
        expect(repoTotals.usdMinor, bsTotals.usdMinor);

        final reportTrySum = breakdowns
            .where((b) => b.currency == CurrencyCode.tryCurrency)
            .fold<int>(0, (sum, b) => sum + b.currentBalanceMinor);
        final reportUsdSum = breakdowns
            .where((b) => b.currency == CurrencyCode.usd)
            .fold<int>(0, (sum, b) => sum + b.currentBalanceMinor);
        expect(reportTrySum, bsTotals.tryMinor);
        expect(reportUsdSum, bsTotals.usdMinor);

        // WidgetSyncService period summary parity (ordinary income/expense in period).
        final widgetSnap = await widgetSyncService.buildSnapshot(
          start: DateTime(2026, 6, 15),
          end: DateTime(2026, 6, 30, 23, 59, 59),
          periodLabel: 'Jun 2026',
          localeCode: 'en',
          updatedAt: DateTime(2026, 6, 20, 12, 30),
        );
        expect(widgetSnap.hasData, isTrue);
        expect(
          widgetSnap.incomeTry,
          MoneyFormatter.format(25000, CurrencyCode.tryCurrency),
        );
        expect(
          widgetSnap.outcomeTry,
          MoneyFormatter.format(7500, CurrencyCode.tryCurrency),
        );
        expect(
          widgetSnap.incomeUsd,
          MoneyFormatter.format(5000, CurrencyCode.usd),
        );
        expect(
          widgetSnap.outcomeUsd,
          MoneyFormatter.format(2000, CurrencyCode.usd),
        );
      },
    );

    test(
      'reconciliation warning flags mismatch between lastStatementBalanceMinor and currentBalanceMinor',
      () async {
        final bankId = await bankAccountRepo.createBank(name: 'Rec Bank');
        final accountId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Rec Account',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 10000,
        );

        // No statement recorded yet.
        final noneSnap = await balanceService.computeAccountSnapshot(accountId);
        expect(noneSnap.reconciliationDifferenceMinor, isNull);
        expect(noneSnap.isReconciled, isFalse);

        // Statement differs from calculated balance -> warning.
        await (db.update(
          db.accounts,
        )..where((a) => a.id.equals(accountId))).write(
          AccountsCompanion(
            lastStatementBalanceMinor: const Value(12500),
            lastStatementBalanceDate: Value(DateTime(2026, 6, 20)),
          ),
        );
        final mismatchSnap = await balanceService.computeAccountSnapshot(
          accountId,
        );
        expect(mismatchSnap.reconciliationDifferenceMinor, -2500);
        expect(mismatchSnap.isReconciled, isFalse);

        // Exact match -> reconciled.
        await txRepo.addIncome(
          accountId: accountId,
          amountMinor: 2500,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 20),
        );
        final matchedSnap = await balanceService.computeAccountSnapshot(
          accountId,
        );
        expect(matchedSnap.reconciliationDifferenceMinor, 0);
        expect(matchedSnap.isReconciled, isTrue);
      },
    );
  });

  group('Account Archive & Restore', () {
    test(
      'archiving hides account from active selectors & totals while preserving history and other accounts; restoring brings it back with exact balance',
      () async {
        final bankId = await bankAccountRepo.createBank(name: 'Archive Bank');
        final keepId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Active TRY',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 50000,
        );
        final archId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'To Archive TRY',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 20000,
        );

        await txRepo.addIncome(
          accountId: archId,
          amountMinor: 15000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 10),
          description: 'Historical income',
        );
        await txRepo.addExpense(
          accountId: archId,
          amountMinor: 5000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 12),
          description: 'Historical expense',
        );
        await txRepo.addIncome(
          accountId: keepId,
          amountMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 11),
          description: 'Active account income',
        );

        // Archive account.
        await bankAccountRepo.archiveAccount(archId);
        final archRow = await bankAccountRepo.getAccountById(archId);
        expect(archRow!.isArchived, isTrue);
        expect(archRow.isActive, isFalse);

        // Hidden from activeOnly selectors & totals.
        final activeAccounts = await bankAccountRepo.getAccounts(
          activeOnly: true,
        );
        expect(activeAccounts.map((a) => a.id), equals([keepId]));
        final activeSnapshots = await balanceService.computeAllSnapshots(
          activeOnly: true,
        );
        expect(activeSnapshots.map((s) => s.account.id), equals([keepId]));

        final activeTotals = await balanceService.computeTotalsByCurrency(
          activeOnly: true,
        );
        expect(activeTotals.tryMinor, 60000); // keepId only

        // Other account untouched.
        final keepSnap = await balanceService.computeAccountSnapshot(keepId);
        expect(keepSnap.currentBalanceMinor, 60000);

        // All transactions & historical reports preserved.
        final archTxs = await txRepo.getTransactions(
          filter: TransactionFilter(accountId: archId),
        );
        expect(archTxs, hasLength(2));
        final periodReport = await reportService.getMonthlySummary(2026, 5);
        expect(periodReport.income.tryMinor, 25000); // 15000 + 10000
        expect(periodReport.expense.tryMinor, 5000);

        // Restore account -> visible again with exact original balance.
        await bankAccountRepo.restoreAccount(archId);
        final restoredRow = await bankAccountRepo.getAccountById(archId);
        expect(restoredRow!.isArchived, isFalse);
        expect(restoredRow.isActive, isTrue);

        final afterRestoreActive = await bankAccountRepo.getAccounts(
          activeOnly: true,
        );
        expect(afterRestoreActive.map((a) => a.id).toSet(), {keepId, archId});

        final restoredSnap = await balanceService.computeAccountSnapshot(
          archId,
        );
        expect(restoredSnap.currentBalanceMinor, 30000); // 20000 + 15000 - 5000

        final totalsAfterRestore = await balanceService.computeTotalsByCurrency(
          activeOnly: true,
        );
        expect(totalsAfterRestore.tryMinor, 90000); // 60000 + 30000
      },
    );
  });

  group('Protected Deletion & Deletion Impact', () {
    test(
      'getAccountDeletionImpact counts all dependency types accurately and deleteAccount enforces protection',
      () async {
        final bankId = await bankAccountRepo.createBank(name: 'Impact Bank');
        final emptyId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Empty Account',
          currency: CurrencyCode.tryCurrency,
        );
        final txOnlyId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Tx Protected',
          currency: CurrencyCode.tryCurrency,
        );
        final budgetOnlyId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Budget Protected',
          currency: CurrencyCode.tryCurrency,
        );
        final savingsOnlyId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Savings Protected',
          currency: CurrencyCode.tryCurrency,
        );
        final stmtOnlyId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Statement Protected',
          currency: CurrencyCode.tryCurrency,
        );
        final multiId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Multi Impact',
          currency: CurrencyCode.tryCurrency,
        );

        final catId = await categoryRepo.createCategory(
          nameAr: 'اختبار',
          nameTr: 'Test',
          kind: 'expense',
        );

        // 1. Empty account deletes cleanly.
        final emptyImpact = await bankAccountRepo.getAccountDeletionImpact(
          emptyId,
        );
        expect(emptyImpact.totalRecords, 0);
        expect(emptyImpact.hasDependencies, isFalse);
        expect(emptyImpact.canDelete, isTrue);
        await bankAccountRepo.deleteAccount(emptyId);
        expect(await bankAccountRepo.getAccountById(emptyId), isNull);

        // 2. Transaction-linked account refuses delete.
        await txRepo.addIncome(
          accountId: txOnlyId,
          amountMinor: 5000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 1),
        );
        await expectLater(
          bankAccountRepo.deleteAccount(txOnlyId),
          throwsA(isA<ProtectedEntityException>()),
        );

        // 3. Budget-linked account refuses delete.
        await budgetRepo.createBudget(
          name: 'Acct Budget',
          accountId: budgetOnlyId,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
        );
        await expectLater(
          bankAccountRepo.deleteAccount(budgetOnlyId),
          throwsA(isA<ProtectedEntityException>()),
        );

        // 4. Savings-goal-linked account refuses delete.
        await savingsRepo.createGoal(
          name: 'Linked Goal',
          targetAmountMinor: 500000,
          currency: CurrencyCode.tryCurrency,
          allocationMode: 'linked_account',
          linkedAccountId: savingsOnlyId,
        );
        await expectLater(
          bankAccountRepo.deleteAccount(savingsOnlyId),
          throwsA(isA<ProtectedEntityException>()),
        );

        // 5. Statement-import-file-linked account refuses delete.
        final batchId = await importService.createBatch();
        final csvBytes = Uint8List.fromList(
          'Date,Description,Amount,Currency\n2026-06-01,Test,-10.00,TRY\n'
              .codeUnits,
        );
        await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'stmt.csv',
          bytes: csvBytes,
          bankId: bankId,
          accountId: stmtOnlyId,
        );
        await expectLater(
          bankAccountRepo.deleteAccount(stmtOnlyId),
          throwsA(isA<ProtectedEntityException>()),
        );

        // 6. Combined impact counts every linked entity type accurately.
        await txRepo.addIncome(
          accountId: multiId,
          amountMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 1),
        );
        await txRepo.addTransfer(
          sourceAccountId: multiId,
          destinationAccountId: txOnlyId,
          sourceAmountMinor: 2000,
          destinationAmountMinor: 2000,
          date: DateTime(2026, 6, 2),
        );
        await budgetRepo.createBudget(
          name: 'Multi Budget',
          categoryId: catId,
          accountId: multiId,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 50000,
        );
        await savingsRepo.createGoal(
          name: 'Multi Goal',
          targetAmountMinor: 200000,
          currency: CurrencyCode.tryCurrency,
          allocationMode: 'linked_account',
          linkedAccountId: multiId,
        );
        final multiBatchId = await importService.createBatch();
        await importService.stageFileBytes(
          batchId: multiBatchId,
          fileName: 'multi.csv',
          bytes: csvBytes,
          bankId: bankId,
          accountId: multiId,
        );

        final multiImpact = await bankAccountRepo.getAccountDeletionImpact(
          multiId,
        );
        expect(multiImpact.transactions, 1);
        expect(multiImpact.transfers, 1);
        expect(multiImpact.budgets, 1);
        expect(multiImpact.savingsGoals, 1);
        expect(multiImpact.statementImportFiles, 1);
        expect(multiImpact.currentBalanceMinor, 8000);
        expect(multiImpact.totalRecords, 5);
        expect(multiImpact.hasDependencies, isTrue);
        expect(multiImpact.canDelete, isFalse);

        await expectLater(
          bankAccountRepo.deleteAccount(multiId),
          throwsA(isA<ProtectedEntityException>()),
        );
      },
    );
  });

  group('Traceable Void & Reversal', () {
    test(
      'voidTransaction preserves DB row, excludes from balance/reports/widget, and refuses empty reason or debt repayment',
      () async {
        final bankId = await bankAccountRepo.createBank(name: 'Void Bank');
        final accountId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Void TRY',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 10000,
        );

        final incomeId = await txRepo.addIncome(
          accountId: accountId,
          amountMinor: 5000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 10),
          description: 'Erroneous income',
        );
        final expenseId = await txRepo.addExpense(
          accountId: accountId,
          amountMinor: 2000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 11),
          description: 'Valid expense',
        );

        // Empty reason refused.
        await expectLater(
          txRepo.voidTransaction(incomeId, reason: '   '),
          throwsA(isA<ValidationException>()),
        );

        // Debt repayment refused.
        final debtId = await debtRepo.createDebt(
          counterparty: 'Counterparty',
          principalMinor: 5000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 6, 1),
        );
        await debtRepo.recordPayment(
          debtId: debtId,
          amountMinor: 1000,
          paymentDate: DateTime(2026, 6, 12),
          accountId: accountId,
        );
        final debtPaymentTx = (await txRepo.getTransactions()).firstWhere(
          (t) => t.type == 'debt_repayment',
        );
        await expectLater(
          txRepo.voidTransaction(debtPaymentTx.id, reason: 'Attempt void'),
          throwsA(isA<ProtectedEntityException>()),
        );

        // Valid void.
        await txRepo.voidTransaction(
          incomeId,
          reason: 'Duplicate manual entry',
        );

        // Row preserved with full audit fields.
        final voidedRow = await (db.select(
          db.transactions,
        )..where((t) => t.id.equals(incomeId))).getSingle();
        expect(voidedRow.isVoided, isTrue);
        expect(voidedRow.voidedAt, isNotNull);
        expect(voidedRow.voidReason, 'Duplicate manual entry');

        // Excluded from balance (10000 - 2000 expense - 1000 debt_repayment = 7000).
        final snap = await balanceService.computeAccountSnapshot(accountId);
        expect(snap.currentBalanceMinor, 7000);

        // Excluded from period summary & report service.
        final period = await reportService.getMonthlySummary(2026, 6);
        expect(period.income.tryMinor, 0);
        expect(period.expense.tryMinor, 2000);
        expect(period.transactionCount, 1);

        // Excluded from WidgetSyncService snapshot.
        final widgetSnap = await widgetSyncService.buildSnapshot(
          start: DateTime(2026, 6, 1),
          end: DateTime(2026, 6, 30, 23, 59, 59),
          periodLabel: 'Jun 2026',
          localeCode: 'en',
          updatedAt: DateTime(2026, 6, 20, 10, 0),
        );
        expect(
          widgetSnap.incomeTry,
          MoneyFormatter.format(0, CurrencyCode.tryCurrency),
        );
        expect(
          widgetSnap.outcomeTry,
          MoneyFormatter.format(2000, CurrencyCode.tryCurrency),
        );

        // Valid expense still intact and non-voided.
        final expRow = await (db.select(
          db.transactions,
        )..where((t) => t.id.equals(expenseId))).getSingle();
        expect(expRow.isVoided, isFalse);

        // Re-voiding an already voided tx fails cleanly.
        await expectLater(
          txRepo.voidTransaction(incomeId, reason: 'Again'),
          throwsA(isA<ValidationException>()),
        );
      },
    );

    test(
      'createReversalTransaction creates linked opposing transaction with reversalOfTransactionId and nets balance to exact original',
      () async {
        final bankId = await bankAccountRepo.createBank(name: 'Rev Bank');
        final accountId = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Rev TRY',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 10000,
        );

        final origId = await txRepo.addExpense(
          accountId: accountId,
          amountMinor: 3450,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 10),
          description: 'Wrong charge',
          reference: 'REF-123',
        );

        final afterCharge = await balanceService.computeAccountSnapshot(
          accountId,
        );
        expect(afterCharge.currentBalanceMinor, 6550);

        final revId = await txRepo.createReversalTransaction(
          origId,
          reason: 'Merchant refund reversal',
        );
        final revRow = await (db.select(
          db.transactions,
        )..where((t) => t.id.equals(revId))).getSingle();

        expect(revRow.type, 'income'); // Opposing type of expense
        expect(revRow.amountMinor, 3450);
        expect(revRow.currency, 'TRY');
        expect(revRow.accountId, accountId);
        expect(revRow.reversalOfTransactionId, origId);
        expect(revRow.reference, 'REF-123');
        expect(revRow.notes, contains('Merchant refund reversal'));

        // Original row remains intact and unvoided.
        final origRow = await (db.select(
          db.transactions,
        )..where((t) => t.id.equals(origId))).getSingle();
        expect(origRow.isVoided, isFalse);

        // Net balance returns exactly to opening balance 10000.
        final afterReversal = await balanceService.computeAccountSnapshot(
          accountId,
        );
        expect(afterReversal.currentBalanceMinor, 10000);
      },
    );
  });
}
