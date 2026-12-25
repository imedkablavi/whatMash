import 'package:drift/drift.dart' show driftRuntimeOptions;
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

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late BankAccountRepository bankRepo;
  late TransactionRepository txRepo;
  late CategoryRepository catRepo;
  late DebtRepository debtRepo;
  late BudgetRepository budgetRepo;
  late SavingsRepository savingsRepo;
  late BalanceService balanceService;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankRepo = BankAccountRepository(db);
    txRepo = TransactionRepository(db);
    catRepo = CategoryRepository(db);
    debtRepo = DebtRepository(db);
    budgetRepo = BudgetRepository(db);
    savingsRepo = SavingsRepository(db);
    balanceService = BalanceService(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('P1 — Account & Bank Deletion Protection', () {
    test('allows deleting truly empty zero-balance account', () async {
      final bankId = await bankRepo.createBank(name: 'Empty Bank');
      final accId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'Zero Empty',
        currency: CurrencyCode.tryCurrency,
      );
      final impact = await bankRepo.getAccountDeletionImpact(accId);
      expect(impact.canDelete, isTrue);
      expect(impact.archiveRecommended, isFalse);

      await bankRepo.deleteAccount(accId);
      expect(await bankRepo.getAccountById(accId), isNull);
    });

    test('blocks deleting 28.00 TRY opening-only account & its bank', () async {
      final bankId = await bankRepo.createBank(name: 'Ziraat');
      final accId = await bankRepo.createAccount(
        bankId: bankId,
        name: '5001',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 2800,
      );
      final impact = await bankRepo.getAccountDeletionImpact(accId);
      expect(impact.totalRecords, 0);
      expect(impact.openingBalanceMinor, 2800);
      expect(impact.hasProtectedOpeningBalance, isTrue);
      expect(impact.canDelete, isFalse);
      expect(impact.archiveRecommended, isTrue);

      await expectLater(
        bankRepo.deleteAccount(accId),
        throwsA(
          isA<ProtectedEntityException>().having(
            (e) => e.code,
            'code',
            'account_has_opening_balance',
          ),
        ),
      );
      await expectLater(
        bankRepo.deleteBank(bankId),
        throwsA(
          isA<ProtectedEntityException>().having(
            (e) => e.code,
            'code',
            'bank_has_records',
          ),
        ),
      );
      expect(await bankRepo.computeAccountBalanceMinor(accId), 2800);
    });

    test(
      'blocks deleting zero-balance account with recorded opening date',
      () async {
        final bankId = await bankRepo.createBank(name: 'Bank');
        final accId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'Dated Zero',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 0,
          openingBalanceDate: DateTime(2026, 1, 1),
        );
        final impact = await bankRepo.getAccountDeletionImpact(accId);
        expect(impact.canDelete, isFalse);
        await expectLater(
          bankRepo.deleteAccount(accId),
          throwsA(isA<ProtectedEntityException>()),
        );
      },
    );

    test('blocks deleting account with only voided transactions', () async {
      final bankId = await bankRepo.createBank(name: 'Bank');
      final accId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'Voided Only',
        currency: CurrencyCode.tryCurrency,
      );
      final txId = await txRepo.addIncome(
        accountId: accId,
        amountMinor: 1000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 5, 1),
        description: 'Temp',
      );
      await txRepo.voidTransaction(txId, reason: 'Mistake');

      final impact = await bankRepo.getAccountDeletionImpact(accId);
      expect(impact.currentBalanceMinor, 0);
      expect(impact.transactions, 1);
      expect(impact.canDelete, isFalse);
      await expectLater(
        bankRepo.deleteAccount(accId),
        throwsA(isA<ProtectedEntityException>()),
      );
    });

    test('blocks deleting account with transfers', () async {
      final bankId = await bankRepo.createBank(name: 'Bank');
      final acc1 = await bankRepo.createAccount(
        bankId: bankId,
        name: 'A1',
        currency: CurrencyCode.tryCurrency,
      );
      final acc2 = await bankRepo.createAccount(
        bankId: bankId,
        name: 'A2',
        currency: CurrencyCode.tryCurrency,
      );
      await txRepo.addTransfer(
        sourceAccountId: acc1,
        destinationAccountId: acc2,
        sourceAmountMinor: 500,
        destinationAmountMinor: 500,
        date: DateTime(2026, 5, 1),
      );
      await expectLater(
        bankRepo.deleteAccount(acc1),
        throwsA(isA<ProtectedEntityException>()),
      );
    });
  });

  group('P2 — Lock Bank Reassignment After Financial History', () {
    test('allows reassigning brand-new unused account', () async {
      final b1 = await bankRepo.createBank(name: 'Bank 1');
      final b2 = await bankRepo.createBank(name: 'Bank 2');
      final acc = await bankRepo.createAccount(
        bankId: b1,
        name: 'Fresh',
        currency: CurrencyCode.tryCurrency,
      );
      await bankRepo.updateAccount(id: acc, bankId: b2);
      expect((await bankRepo.getAccountById(acc))!.bankId, b2);
    });

    test(
      'blocks reassigning account with tx, debt, budget, or savings links',
      () async {
        final b1 = await bankRepo.createBank(name: 'Bank 1');
        final b2 = await bankRepo.createBank(name: 'Bank 2');
        final cat = (await catRepo.getCategories()).first;

        final accTx = await bankRepo.createAccount(
          bankId: b1,
          name: 'With Tx',
          currency: CurrencyCode.tryCurrency,
        );
        await txRepo.addExpense(
          accountId: accTx,
          amountMinor: 100,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 1),
        );
        await expectLater(
          bankRepo.updateAccount(id: accTx, bankId: b2),
          throwsA(
            isA<ProtectedEntityException>().having(
              (e) => e.code,
              'code',
              'account_bank_locked',
            ),
          ),
        );

        final accDebt = await bankRepo.createAccount(
          bankId: b1,
          name: 'With Debt',
          currency: CurrencyCode.tryCurrency,
        );
        await debtRepo.createDebt(
          direction: 'owed_by_me',
          counterparty: 'Friend',
          principalMinor: 1000,
          currency: CurrencyCode.tryCurrency,
          linkedAccountId: accDebt,
          createdDate: DateTime(2026, 5, 1),
        );
        await expectLater(
          bankRepo.updateAccount(id: accDebt, bankId: b2),
          throwsA(isA<ProtectedEntityException>()),
        );

        final accBudget = await bankRepo.createAccount(
          bankId: b1,
          name: 'With Budget',
          currency: CurrencyCode.tryCurrency,
        );
        await budgetRepo.createBudget(
          name: 'Food',
          currency: CurrencyCode.tryCurrency,
          limitMinor: 50000,
          categoryId: cat.id,
          accountId: accBudget,
        );
        await expectLater(
          bankRepo.updateAccount(id: accBudget, bankId: b2),
          throwsA(isA<ProtectedEntityException>()),
        );

        final accSavings = await bankRepo.createAccount(
          bankId: b1,
          name: 'With Savings',
          currency: CurrencyCode.tryCurrency,
        );
        await savingsRepo.createGoal(
          name: 'Goal',
          currency: CurrencyCode.tryCurrency,
          targetAmountMinor: 100000,
          allocationMode: 'linked_account',
          linkedAccountId: accSavings,
        );
        await expectLater(
          bankRepo.updateAccount(id: accSavings, bankId: b2),
          throwsA(isA<ProtectedEntityException>()),
        );
      },
    );
  });

  group('P2 — Opening Balance Date Validation', () {
    test(
      'accepts null, past, and today; rejects future date (local & UTC)',
      () async {
        final bankId = await bankRepo.createBank(name: 'Bank');
        final accId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'Anchor',
          currency: CurrencyCode.tryCurrency,
        );
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final past = today.subtract(const Duration(days: 30));
        final future = today.add(const Duration(days: 2));

        // Null OK
        await bankRepo.updateOpeningBalance(
          accountId: accId,
          openingBalanceMinor: 2800,
          clearOpeningBalanceDate: true,
          source: 'manual',
        );
        // Past OK
        await bankRepo.updateOpeningBalance(
          accountId: accId,
          openingBalanceMinor: 2800,
          openingBalanceDate: past,
          source: 'manual',
        );
        // Today OK + same-day transaction included
        await bankRepo.updateOpeningBalance(
          accountId: accId,
          openingBalanceMinor: 2800,
          openingBalanceDate: today,
          source: 'manual',
        );
        await txRepo.addIncome(
          accountId: accId,
          amountMinor: 1200,
          currency: CurrencyCode.tryCurrency,
          date: today,
        );
        expect(
          await balanceService
              .computeAccountSnapshot(accId)
              .then((s) => s.currentBalanceMinor),
          4000,
        );

        // Future rejected cleanly without shifting
        await expectLater(
          bankRepo.updateOpeningBalance(
            accountId: accId,
            openingBalanceMinor: 5000,
            openingBalanceDate: future,
            source: 'manual',
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'future_opening_balance_date',
            ),
          ),
        );
        expect(
          (await bankRepo.getAccountById(accId))!.openingBalanceDate,
          today,
        );

        // Future in createAccount also rejected
        await expectLater(
          bankRepo.createAccount(
            bankId: bankId,
            name: 'Bad Future',
            currency: CurrencyCode.tryCurrency,
            openingBalanceDate: future.toUtc(),
          ),
          throwsA(isA<ValidationException>()),
        );
      },
    );
  });

  group('Centralized BalanceService 14-point integrity QA', () {
    test(
      'TRY/USD separation, transfers, voids, reversals, archive/restore, negative balances',
      () async {
        final b = await bankRepo.createBank(name: 'Main Bank');
        final try1 = await bankRepo.createAccount(
          bankId: b,
          name: 'TRY 1',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 2800, // 28.00 TRY
        );
        final try2 = await bankRepo.createAccount(
          bankId: b,
          name: 'TRY 2',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 0,
        );
        final usd1 = await bankRepo.createAccount(
          bankId: b,
          name: 'USD 1',
          currency: CurrencyCode.usd,
          openingBalanceMinor: 10000, // $100.00
        );

        final incId = await txRepo.addIncome(
          accountId: try1,
          amountMinor: 5000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 1),
        );
        final expId = await txRepo.addExpense(
          accountId: try1,
          amountMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 2),
        );
        // Negative balance allowed: 2800 + 5000 - 10000 = -2200
        expect(
          (await balanceService.computeAccountSnapshot(
            try1,
          )).currentBalanceMinor,
          -2200,
        );

        // Void expense -> 7800
        await txRepo.voidTransaction(expId, reason: 'Cancelled');
        expect(
          (await balanceService.computeAccountSnapshot(
            try1,
          )).currentBalanceMinor,
          7800,
        );

        // Reverse income -> 2800
        await txRepo.createReversalTransaction(incId, reason: 'Refunded');
        expect(
          (await balanceService.computeAccountSnapshot(
            try1,
          )).currentBalanceMinor,
          2800,
        );

        // Internal transfer 2000 TRY from try1 -> try2 leaves combined TRY unchanged
        await txRepo.addTransfer(
          sourceAccountId: try1,
          destinationAccountId: try2,
          sourceAmountMinor: 2000,
          destinationAmountMinor: 2000,
          date: DateTime(2026, 5, 3),
        );
        final totals = await balanceService.computeTotalsByCurrency(
          activeOnly: true,
        );
        expect(totals.tryMinor, 2800);
        expect(totals.usdMinor, 10000);

        // Archive & restore preserves exact balances
        await bankRepo.archiveAccount(try2);
        expect(
          (await balanceService.computeAccountSnapshot(
            try2,
          )).currentBalanceMinor,
          2000,
        );
        expect(
          (await balanceService.computeTotalsByCurrency(
            activeOnly: true,
          )).tryMinor,
          800,
        );
        expect(
          (await balanceService.computeTotalsByCurrency(
            activeOnly: false,
          )).tryMinor,
          2800,
        );

        await bankRepo.restoreAccount(try2);
        expect(
          (await balanceService.computeTotalsByCurrency(
            activeOnly: true,
          )).tryMinor,
          2800,
        );
        expect(
          (await balanceService.computeAccountSnapshot(
            usd1,
          )).currentBalanceMinor,
          10000,
        );
      },
    );
  });
}
