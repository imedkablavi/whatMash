import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/category_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';

void main() {
  late AppDatabase db;
  late BankAccountRepository bankAccountRepo;
  late CategoryRepository categoryRepo;
  late TransactionRepository txRepo;
  late DebtRepository debtRepo;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankAccountRepo = BankAccountRepository(db);
    categoryRepo = CategoryRepository(db);
    txRepo = TransactionRepository(db);
    debtRepo = DebtRepository(db);
    // Ensure schema is created and seeded before tests run.
    await bankAccountRepo.getBanks();
  });

  tearDown(() async {
    await db.close();
  });

  group('Banks, Accounts, and Currency Separation (Scenarios 1–3)', () {
    test('1. Adds Turkish banks, custom bank, and cash wallet', () async {
      final ziraatId = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
      final ykbId = await bankAccountRepo.createBank(name: 'Yapı Kredi');
      final vakifId = await bankAccountRepo.createBank(name: 'VakıfBank');
      final customId = await bankAccountRepo.createBank(
        name: 'Aile Birikim',
        type: 'personal_wallet',
        notes: 'Özel cüzdan',
      );
      final cashId = await bankAccountRepo.createBank(
        name: 'Nakit Cüzdan',
        type: 'cash',
      );

      final banks = await bankAccountRepo.getBanks();
      expect(banks.length, 5);
      expect(banks.map((b) => b.id).toSet(), {
        ziraatId,
        ykbId,
        vakifId,
        customId,
        cashId,
      });
      expect((await bankAccountRepo.getBankById(cashId))!.type, 'cash');
      expect(
        (await bankAccountRepo.getBankById(customId))!.type,
        'personal_wallet',
      );

      expect(
        () => bankAccountRepo.createBank(name: '   '),
        throwsA(isA<ValidationException>()),
      );
      expect(
        () => bankAccountRepo.createBank(name: 'Bad', type: 'crypto'),
        throwsA(isA<ValidationException>()),
      );
    });

    test('2. Adds multiple accounts to a single bank', () async {
      final ziraatId = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
      final currentId = await bankAccountRepo.createAccount(
        bankId: ziraatId,
        name: 'Vadesiz TL',
        currency: CurrencyCode.tryCurrency,
        accountType: 'current',
        openingBalanceMinor: 100000,
      );
      final savingsId = await bankAccountRepo.createAccount(
        bankId: ziraatId,
        name: 'Birikim TL',
        currency: CurrencyCode.tryCurrency,
        accountType: 'savings',
        openingBalanceMinor: 250050,
      );
      final usdId = await bankAccountRepo.createAccount(
        bankId: ziraatId,
        name: 'Dolar Hesabı',
        currency: CurrencyCode.usd,
        accountType: 'current',
        openingBalanceMinor: 50025,
      );

      final accounts = await bankAccountRepo.getAccounts(bankId: ziraatId);
      expect(accounts.length, 3);
      expect(accounts.map((a) => a.id).toSet(), {currentId, savingsId, usdId});
      expect(
        await bankAccountRepo.computeAccountBalanceMinor(currentId),
        100000,
      );
      expect(
        await bankAccountRepo.computeAccountBalanceMinor(savingsId),
        250050,
      );
      expect(await bankAccountRepo.computeAccountBalanceMinor(usdId), 50025);
    });

    test('3. Strictly separates TRY and USD in CurrencyTotals', () async {
      final ziraatId = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
      final ykbId = await bankAccountRepo.createBank(name: 'Yapı Kredi');

      await bankAccountRepo.createAccount(
        bankId: ziraatId,
        name: 'Ziraat TL',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 3540000, // ₺35,400.00
      );
      await bankAccountRepo.createAccount(
        bankId: ykbId,
        name: 'YKB TL',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 460050, // ₺4,600.50
      );
      await bankAccountRepo.createAccount(
        bankId: ziraatId,
        name: 'Ziraat USD',
        currency: CurrencyCode.usd,
        openingBalanceMinor: 125075, // $1,250.75
      );
      await bankAccountRepo.createAccount(
        bankId: ykbId,
        name: 'YKB USD',
        currency: CurrencyCode.usd,
        openingBalanceMinor: 24925, // $249.25
      );

      final totals = await bankAccountRepo.computeTotalsByCurrency();
      expect(totals.tryMinor, 4000050);
      expect(totals.usdMinor, 150000);
      expect(totals[CurrencyCode.tryCurrency], 4000050);
      expect(totals[CurrencyCode.usd], 150000);

      final tryOnly = await bankAccountRepo.computeTotalsByCurrency(
        currency: CurrencyCode.tryCurrency,
      );
      expect(tryOnly.tryMinor, 4000050);
      expect(tryOnly.usdMinor, 0);

      final usdOnly = await bankAccountRepo.computeTotalsByCurrency(
        currency: CurrencyCode.usd,
      );
      expect(usdOnly.tryMinor, 0);
      expect(usdOnly.usdMinor, 150000);
    });
  });

  group('Transactions & MoneyFormatter (Scenarios 4–7)', () {
    test(
      '4. Parses Turkish/English/Arabic decimals and adds income accurately',
      () async {
        expect(MoneyFormatter.parseToMinor('1.250,50'), 125050);
        expect(MoneyFormatter.parseToMinor('250.75'), 25075);
        expect(MoneyFormatter.parseToMinor('١٢٥٠٫٥٠'), 125050);
        expect(MoneyFormatter.parseToMinor('١٬٢٥٠٫٧٥'), 125075);
        expect(MoneyFormatter.parseToMinor('₺1.000,05'), 100005);
        expect(MoneyFormatter.parseToMinor(r'$42.5'), 4250);
        expect(MoneyFormatter.parseToMinor('250,75'), 25075);

        final bankId = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
        final tryAcc = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'Maaş Hesabı',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 0,
        );
        final usdAcc = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'USD Hesabı',
          currency: CurrencyCode.usd,
          openingBalanceMinor: 0,
        );
        final salaryCat = (await categoryRepo.getCategories(
          kind: 'income',
        )).first;

        await txRepo.addIncome(
          accountId: tryAcc,
          amountMinor: MoneyFormatter.parseToMinor('1.250,50')!,
          currency: CurrencyCode.tryCurrency,
          categoryId: salaryCat.id,
          date: DateTime(2026, 3, 1),
          description: 'Turkish formatted income',
        );
        await txRepo.addIncome(
          accountId: tryAcc,
          amountMinor: MoneyFormatter.parseToMinor('١٠٠٠٫٢٥')!,
          currency: CurrencyCode.tryCurrency,
          categoryId: salaryCat.id,
          date: DateTime(2026, 3, 2),
          description: 'Arabic digit income',
        );
        await txRepo.addIncome(
          accountId: usdAcc,
          amountMinor: MoneyFormatter.parseToMinor('250.75')!,
          currency: CurrencyCode.usd,
          date: DateTime(2026, 3, 3),
          description: 'USD freelance',
        );

        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryAcc),
          225075,
        );
        expect(await bankAccountRepo.computeAccountBalanceMinor(usdAcc), 25075);
      },
    );

    test(
      '5. Adds expenses and updates exact integer minor-unit balance',
      () async {
        final bankId = await bankAccountRepo.createBank(name: 'Yapı Kredi');
        final acc = await bankAccountRepo.createAccount(
          bankId: bankId,
          name: 'TL Ana',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 500000, // ₺5,000.00
        );
        final expCat = (await categoryRepo.getCategories(
          kind: 'expense',
        )).first;

        await txRepo.addExpense(
          accountId: acc,
          amountMinor: 123456, // ₺1,234.56
          currency: CurrencyCode.tryCurrency,
          categoryId: expCat.id,
          date: DateTime(2026, 3, 5),
          description: 'Kira',
        );
        await txRepo.addExpense(
          accountId: acc,
          amountMinor: 76544, // ₺765.44
          currency: CurrencyCode.tryCurrency,
          categoryId: expCat.id,
          date: DateTime(2026, 3, 6),
          description: 'Market',
        );

        expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 300000);
      },
    );

    test('6. Edits a transaction and updates balance accurately', () async {
      final bankId = await bankAccountRepo.createBank(name: 'VakıfBank');
      final acc1 = await bankAccountRepo.createAccount(
        bankId: bankId,
        name: 'Hesap 1',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 100000,
      );
      final acc2 = await bankAccountRepo.createAccount(
        bankId: bankId,
        name: 'Hesap 2',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 50000,
      );

      final txId = await txRepo.addExpense(
        accountId: acc1,
        amountMinor: 25000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 3, 10),
        description: 'Old description',
      );
      expect(await bankAccountRepo.computeAccountBalanceMinor(acc1), 75000);

      // Edit amount only
      await txRepo.updateTransaction(
        id: txId,
        amountMinor: 40050,
        description: 'Updated description',
      );
      expect(await bankAccountRepo.computeAccountBalanceMinor(acc1), 59950);

      // Move transaction to acc2
      await txRepo.updateTransaction(id: txId, accountId: acc2);
      expect(await bankAccountRepo.computeAccountBalanceMinor(acc1), 100000);
      expect(await bankAccountRepo.computeAccountBalanceMinor(acc2), 9950);
    });

    test('7. Deletes a transaction and restores exact balance', () async {
      final bankId = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
      final acc = await bankAccountRepo.createAccount(
        bankId: bankId,
        name: 'TL',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 200000,
      );

      final incId = await txRepo.addIncome(
        accountId: acc,
        amountMinor: 75050,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 3, 10),
      );
      final expId = await txRepo.addExpense(
        accountId: acc,
        amountMinor: 25025,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 3, 11),
      );
      expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 250025);

      await txRepo.deleteTransaction(expId);
      expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 275050);

      await txRepo.deleteTransaction(incId);
      expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 200000);
    });
  });

  group('Internal Transfers (Scenarios 8–9)', () {
    test(
      '8. Supports same-currency and cross-currency transfers with validations',
      () async {
        final ziraat = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
        final ykb = await bankAccountRepo.createBank(name: 'Yapı Kredi');

        final trySrc = await bankAccountRepo.createAccount(
          bankId: ziraat,
          name: 'Ziraat TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 500000, // ₺5,000.00
        );
        final tryDst = await bankAccountRepo.createAccount(
          bankId: ykb,
          name: 'YKB TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 100000, // ₺1,000.00
        );
        final usdDst = await bankAccountRepo.createAccount(
          bankId: ykb,
          name: 'YKB USD',
          currency: CurrencyCode.usd,
          openingBalanceMinor: 5000, // $50.00
        );

        // Same-currency transfer sets exchangeRate = 1.0
        final sameId = await txRepo.addTransfer(
          sourceAccountId: trySrc,
          destinationAccountId: tryDst,
          sourceAmountMinor: 100000,
          destinationAmountMinor: 100000,
          date: DateTime(2026, 3, 12),
          description: 'Same currency move',
        );
        final sameTransfer = (await txRepo.getTransfers()).firstWhere(
          (t) => t.id == sameId,
        );
        expect(sameTransfer.exchangeRate, 1.0);
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(trySrc),
          400000,
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryDst),
          200000,
        );

        // Cross-currency TRY -> USD with explicit manual rate
        final fxId = await txRepo.addTransfer(
          sourceAccountId: trySrc,
          destinationAccountId: usdDst,
          sourceAmountMinor: 350000, // ₺3,500.00
          destinationAmountMinor: 10000, // $100.00
          exchangeRate: 35.0,
          date: DateTime(2026, 3, 13),
          description: 'FX conversion',
        );
        final fxTransfer = (await txRepo.getTransfers()).firstWhere(
          (t) => t.id == fxId,
        );
        expect(fxTransfer.exchangeRate, 35.0);
        expect(fxTransfer.sourceCurrency, 'TRY');
        expect(fxTransfer.destinationCurrency, 'USD');
        expect(await bankAccountRepo.computeAccountBalanceMinor(trySrc), 50000);
        expect(await bankAccountRepo.computeAccountBalanceMinor(usdDst), 15000);

        // Reject same-account transfer
        expect(
          () => txRepo.addTransfer(
            sourceAccountId: trySrc,
            destinationAccountId: trySrc,
            sourceAmountMinor: 1000,
            destinationAmountMinor: 1000,
            date: DateTime(2026, 3, 14),
          ),
          throwsA(isA<ValidationException>()),
        );

        // Reject same-currency unequal amounts
        expect(
          () => txRepo.addTransfer(
            sourceAccountId: trySrc,
            destinationAccountId: tryDst,
            sourceAmountMinor: 1000,
            destinationAmountMinor: 1200,
            date: DateTime(2026, 3, 14),
          ),
          throwsA(isA<ValidationException>()),
        );

        // Reject cross-currency without rate, with zero/negative/NaN/infinite rate
        for (final badRate in <double?>[
          null,
          0,
          -35.0,
          double.nan,
          double.infinity,
        ]) {
          expect(
            () => txRepo.addTransfer(
              sourceAccountId: trySrc,
              destinationAccountId: usdDst,
              sourceAmountMinor: 35000,
              destinationAmountMinor: 1000,
              exchangeRate: badRate,
              date: DateTime(2026, 3, 14),
            ),
            throwsA(isA<ValidationException>()),
          );
        }
      },
    );

    test(
      '9. Transfers NEVER inflate income/expense totals or double-count',
      () async {
        final bank = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
        final a = await bankAccountRepo.createAccount(
          bankId: bank,
          name: 'A',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 100000,
        );
        final b = await bankAccountRepo.createAccount(
          bankId: bank,
          name: 'B',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 20000,
        );

        await txRepo.addIncome(
          accountId: a,
          amountMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 10),
        );
        await txRepo.addExpense(
          accountId: b,
          amountMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 11),
        );
        await txRepo.addTransfer(
          sourceAccountId: a,
          destinationAccountId: b,
          sourceAmountMinor: 80000,
          destinationAmountMinor: 80000,
          date: DateTime(2026, 3, 12),
        );

        final period = await txRepo.computePeriodIncomeExpense(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );
        expect(period.income.tryMinor, 50000);
        expect(period.expense.tryMinor, 10000);

        // Total money across both accounts is unchanged by transfer:
        // 100000 + 20000 + 50000 - 10000 = 160000
        final totals = await bankAccountRepo.computeTotalsByCurrency();
        expect(totals.tryMinor, 160000);
        expect(await bankAccountRepo.computeAccountBalanceMinor(a), 70000);
        expect(await bankAccountRepo.computeAccountBalanceMinor(b), 90000);

        // Verify transactions table has zero transfer records
        final txs = await txRepo.getTransactions();
        expect(txs.length, 2);
        expect((await txRepo.getTransfers()).length, 1);
      },
    );
  });

  group('Debts, Installments, Payments & Audit Trail (Scenarios 10–16)', () {
    test(
      '10. Creating owed_by_me and owed_to_me debts leaves balances UNCHANGED',
      () async {
        final bank = await bankAccountRepo.createBank(name: 'VakıfBank');
        final acc = await bankAccountRepo.createAccount(
          bankId: bank,
          name: 'TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 300000,
        );

        await debtRepo.createDebt(
          counterparty: 'Bank Loan',
          principalMinor: 1200000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 3, 1),
          linkedAccountId: acc,
        );
        await debtRepo.createDebt(
          counterparty: 'Ahmet',
          principalMinor: 450000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_to_me',
          createdDate: DateTime(2026, 3, 2),
          linkedAccountId: acc,
        );

        expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 300000);
        expect(await txRepo.getTransactions(), isEmpty);

        final outstanding = await debtRepo
            .computeOutstandingByDirectionAndCurrency();
        expect(outstanding.owedByMe.tryMinor, 1200000);
        expect(outstanding.owedToMe.tryMinor, 450000);
      },
    );

    test(
      '11. Generates exact remainder on last installment and pays one fully',
      () async {
        final bank = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
        final acc = await bankAccountRepo.createAccount(
          bankId: bank,
          name: 'TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 100000,
        );

        // 10000 / 3 = 3333 each with remainder 1 on last installment -> [3333, 3333, 3334]
        final debtId = await debtRepo.createDebt(
          counterparty: 'Mağaza Taksit',
          principalMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 3, 1),
          installmentCount: 3,
          firstInstallmentDate: DateTime(2026, 4, 1),
        );

        final summaryBefore = (await debtRepo.getDebtSummary(debtId))!;
        expect(summaryBefore.installments.length, 3);
        expect(summaryBefore.installments.map((i) => i.amountMinor).toList(), [
          3333,
          3333,
          3334,
        ]);
        expect(
          summaryBefore.installments.fold<int>(0, (s, i) => s + i.amountMinor),
          10000,
        );

        // Pay first installment fully
        final firstInst = summaryBefore.installments.first;
        await debtRepo.recordPayment(
          debtId: debtId,
          amountMinor: firstInst.amountMinor,
          paymentDate: DateTime(2026, 4, 1),
          installmentId: firstInst.id,
          accountId: acc,
        );

        final summaryAfter = (await debtRepo.getDebtSummary(debtId))!;
        expect(summaryAfter.paidMinor, 3333);
        expect(summaryAfter.remainingMinor, 6667);
        expect(summaryAfter.installments.first.status, 'paid');
        expect(summaryAfter.installments.first.paidMinor, 3333);
        expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 96667);
      },
    );

    test('12. Records partial debt payments accurately', () async {
      final bank = await bankAccountRepo.createBank(name: 'Yapı Kredi');
      final acc = await bankAccountRepo.createAccount(
        bankId: bank,
        name: 'TL',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 500000,
      );

      final debtId = await debtRepo.createDebt(
        counterparty: 'Kredi',
        principalMinor: 100000,
        currency: CurrencyCode.tryCurrency,
        direction: 'owed_by_me',
        createdDate: DateTime(2026, 3, 1),
        installmentCount: 2,
        firstInstallmentDate: DateTime(2027, 4, 1),
      );

      await debtRepo.recordPayment(
        debtId: debtId,
        amountMinor: 20000,
        paymentDate: DateTime(2026, 3, 10),
        accountId: acc,
        notes: 'Partial 1',
      );
      await debtRepo.recordPayment(
        debtId: debtId,
        amountMinor: 15000,
        paymentDate: DateTime(2026, 3, 15),
        accountId: acc,
        notes: 'Partial 2',
      );

      final summary = (await debtRepo.getDebtSummary(debtId))!;
      expect(summary.paidMinor, 35000);
      expect(summary.remainingMinor, 65000);
      expect(summary.debt.status, 'partially_paid');
      expect(summary.installments[0].paidMinor, 35000);
      expect(summary.installments[0].status, 'partially_paid');
      expect(summary.installments[1].paidMinor, 0);
      expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 465000);
    });

    test(
      '13. Collection on owed_to_me increases balance, decreases receivable, and excludes ordinary income',
      () async {
        final bank = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
        final acc = await bankAccountRepo.createAccount(
          bankId: bank,
          name: 'USD',
          currency: CurrencyCode.usd,
          openingBalanceMinor: 10000,
        );

        final debtId = await debtRepo.createDebt(
          counterparty: 'Mehmet',
          principalMinor: 50000,
          currency: CurrencyCode.usd,
          direction: 'owed_to_me',
          createdDate: DateTime(2026, 3, 1),
        );

        await debtRepo.recordPayment(
          debtId: debtId,
          amountMinor: 20000,
          paymentDate: DateTime(2026, 3, 10),
          accountId: acc,
        );

        expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 30000);
        final outstanding = await debtRepo
            .computeOutstandingByDirectionAndCurrency();
        expect(outstanding.owedToMe.usdMinor, 30000);

        final period = await txRepo.computePeriodIncomeExpense(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );
        expect(period.income.usdMinor, 0);
        expect(period.expense.usdMinor, 0);

        final txs = await txRepo.getTransactions();
        expect(txs.single.type, 'debt_collection');
      },
    );

    test(
      '14. Pays multiple installments atomically via payMultipleInstallments',
      () async {
        final bank = await bankAccountRepo.createBank(name: 'VakıfBank');
        final acc = await bankAccountRepo.createAccount(
          bankId: bank,
          name: 'TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 500000,
        );

        final debtId = await debtRepo.createDebt(
          counterparty: 'Elektronik Taksit',
          principalMinor: 300000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 1, 1),
          installmentCount: 3,
          firstInstallmentDate: DateTime(2026, 2, 1),
        );
        final installments = (await debtRepo.getDebtSummary(
          debtId,
        ))!.installments;

        final paymentIds = await debtRepo.payMultipleInstallments(
          debtId: debtId,
          installmentIds: [installments[0].id, installments[1].id],
          accountId: acc,
          paymentDate: DateTime(2026, 3, 15),
          idempotencyPrefix: 'batch_1',
        );
        expect(paymentIds.length, 2);

        final after = (await debtRepo.getDebtSummary(debtId))!;
        expect(after.paidMinor, 200000);
        expect(after.remainingMinor, 100000);
        expect(after.installments[0].status, 'paid');
        expect(after.installments[1].status, 'paid');
        expect(after.installments[2].status, isNot('paid'));
        expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 300000);

        // Attempting to re-pay already-paid installment rolls back atomically.
        await expectLater(
          () => debtRepo.payMultipleInstallments(
            debtId: debtId,
            installmentIds: [installments[1].id, installments[2].id],
            accountId: acc,
            paymentDate: DateTime(2026, 3, 16),
          ),
          throwsA(isA<ValidationException>()),
        );
        // Verify installment #2 remained unpaid (atomic rollback).
        final afterFailed = (await debtRepo.getDebtSummary(debtId))!;
        expect(afterFailed.paidMinor, 200000);
        expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 300000);
      },
    );

    test('15. Prevents duplicate debt payments via idempotencyKey', () async {
      final bank = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
      final acc = await bankAccountRepo.createAccount(
        bankId: bank,
        name: 'TL',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 100000,
      );
      final debtId = await debtRepo.createDebt(
        counterparty: 'Ali',
        principalMinor: 50000,
        currency: CurrencyCode.tryCurrency,
        direction: 'owed_by_me',
        createdDate: DateTime(2026, 3, 1),
      );

      await debtRepo.recordPayment(
        debtId: debtId,
        amountMinor: 10000,
        paymentDate: DateTime(2026, 3, 5),
        accountId: acc,
        idempotencyKey: 'pay-key-001',
      );

      await expectLater(
        () => debtRepo.recordPayment(
          debtId: debtId,
          amountMinor: 10000,
          paymentDate: DateTime(2026, 3, 5),
          accountId: acc,
          idempotencyKey: 'pay-key-001',
        ),
        throwsA(isA<DuplicateOperationException>()),
      );

      expect((await debtRepo.getDebtSummary(debtId))!.paidMinor, 10000);
      expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 90000);
    });

    test(
      '16. Overdue detection via refreshOverdueStatuses and adjustment/settlement audit trail',
      () async {
        final bank = await bankAccountRepo.createBank(name: 'Yapı Kredi');
        final acc = await bankAccountRepo.createAccount(
          bankId: bank,
          name: 'TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 100000,
        );

        final debtId = await debtRepo.createDebt(
          counterparty: 'Tedarikçi',
          principalMinor: 60000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 1, 1),
          installmentCount: 3,
          firstInstallmentDate: DateTime(2026, 2, 1),
        );

        await debtRepo.refreshOverdueStatuses(DateTime(2026, 3, 10));
        final overdueSummary = (await debtRepo.getDebtSummary(debtId))!;
        expect(overdueSummary.debt.status, 'overdue');
        expect(overdueSummary.installments[0].status, 'overdue');
        expect(overdueSummary.installments[1].status, 'overdue');
        expect(overdueSummary.installments[2].status, 'pending');

        final upcoming = await debtRepo.getUpcomingInstallments(
          daysAhead: 30,
          now: DateTime(2026, 3, 10),
        );
        expect(upcoming.where((u) => u.isOverdue).length, 2);

        // Record manual adjustment (does not create cash transaction or alter balance)
        await debtRepo.recordPayment(
          debtId: debtId,
          amountMinor: 10000,
          paymentDate: DateTime(2026, 3, 10),
          paymentKind: 'adjustment',
          notes: 'Discount agreed',
        );
        expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 100000);

        // Record settlement for the remaining balance
        await debtRepo.recordPayment(
          debtId: debtId,
          amountMinor: 50000,
          paymentDate: DateTime(2026, 3, 11),
          paymentKind: 'settlement',
          notes: 'Settled offline',
        );
        expect(await bankAccountRepo.computeAccountBalanceMinor(acc), 100000);
        expect(await txRepo.getTransactions(), isEmpty);

        final finalSummary = (await debtRepo.getDebtSummary(debtId))!;
        expect(finalSummary.debt.status, 'paid');
        expect(finalSummary.paidMinor, 60000);
        expect(finalSummary.remainingMinor, 0);
        expect(finalSummary.payments.map((p) => p.paymentKind).toSet(), {
          'adjustment',
          'settlement',
        });
      },
    );
  });

  group('Custom Spending Groups (Scenario 17)', () {
    test(
      'Create, budget progress (including over-budget), rename, reorder, and archive preserving history',
      () async {
        final bank = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
        final acc = await bankAccountRepo.createAccount(
          bankId: bank,
          name: 'TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 500000,
        );

        final g1 = await categoryRepo.createCategory(
          nameAr: 'اشتراك النادي',
          nameTr: 'Spor Salonu',
          monthlyBudgetMinor: 100000, // ₺1,000.00
          budgetCurrency: CurrencyCode.tryCurrency,
        );
        final g2 = await categoryRepo.createCategory(
          nameAr: 'القهوة',
          nameTr: 'Kahve',
          monthlyBudgetMinor: 20000, // ₺200.00
          budgetCurrency: CurrencyCode.tryCurrency,
        );

        await txRepo.addExpense(
          accountId: acc,
          amountMinor: 60000,
          currency: CurrencyCode.tryCurrency,
          categoryId: g1,
          date: DateTime(2026, 3, 5),
          description: 'Gym fee',
        );
        await txRepo.addExpense(
          accountId: acc,
          amountMinor: 25000,
          currency: CurrencyCode.tryCurrency,
          categoryId: g2,
          date: DateTime(2026, 3, 6),
          description: 'Coffee beans',
        );

        final progress = await categoryRepo.getBudgetProgress(
          year: 2026,
          month: 3,
          currency: CurrencyCode.tryCurrency,
        );
        final p1 = progress.firstWhere((p) => p.category.id == g1);
        final p2 = progress.firstWhere((p) => p.category.id == g2);
        expect(p1.spentMinor, 60000);
        expect(p1.progress, closeTo(0.6, 1e-9));
        expect(p1.isOverBudget, isFalse);
        expect(p2.spentMinor, 25000);
        expect(p2.progress, closeTo(1.25, 1e-9));
        expect(p2.isOverBudget, isTrue);

        // Rename
        await categoryRepo.renameCategory(g2, 'Özel Kahve');
        expect(
          (await categoryRepo.getCategoryById(g2))!.customName,
          'Özel Kahve',
        );

        // Reorder
        await categoryRepo.reorderCategories([g2, g1]);
        expect((await categoryRepo.getCategoryById(g2))!.sortOrder, 1);
        expect((await categoryRepo.getCategoryById(g1))!.sortOrder, 2);

        // Archive preserves transaction history
        await categoryRepo.setArchived(g2, true);
        final activeCats = await categoryRepo.getCategories(
          kind: 'expense',
          includeArchived: false,
        );
        expect(activeCats.any((c) => c.id == g2), isFalse);

        final histTxs = await txRepo.getTransactions(
          filter: TransactionFilter(categoryId: g2),
        );
        expect(histTxs.length, 1);
        expect(histTxs.single.amountMinor, 25000);
      },
    );
  });

  group('Edge Cases & Integrity Guards (Scenario 18)', () {
    test(
      'Handles zero/negative balances, invalid inputs, and currency mismatch',
      () async {
        final bank = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
        final tryAcc = await bankAccountRepo.createAccount(
          bankId: bank,
          name: 'Zero TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 0,
        );
        expect(await bankAccountRepo.computeAccountBalanceMinor(tryAcc), 0);

        // Overdraft leads to negative balance
        await txRepo.addExpense(
          accountId: tryAcc,
          amountMinor: 12345,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 1),
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryAcc),
          -12345,
        );
        expect(
          MoneyFormatter.format(-12345, CurrencyCode.tryCurrency),
          '-₺123.45',
        );

        // Invalid amounts
        expect(MoneyFormatter.parseToMinor(''), isNull);
        expect(MoneyFormatter.parseToMinor('abc'), isNull);
        expect(MoneyFormatter.parseToMinor('-10.00'), isNull);
        expect(
          MoneyFormatter.parseToMinor('-10.00', allowNegative: true),
          -1000,
        );
        expect(MoneyFormatter.parseToMinor('12.34.56'), isNull);

        expect(
          () => txRepo.addIncome(
            accountId: tryAcc,
            amountMinor: 0,
            currency: CurrencyCode.tryCurrency,
            date: DateTime(2026, 3, 1),
          ),
          throwsA(isA<ValidationException>()),
        );
        expect(
          () => txRepo.addExpense(
            accountId: tryAcc,
            amountMinor: -50,
            currency: CurrencyCode.tryCurrency,
            date: DateTime(2026, 3, 1),
          ),
          throwsA(isA<ValidationException>()),
        );

        // Currency mismatch on transaction
        expect(
          () => txRepo.addIncome(
            accountId: tryAcc,
            amountMinor: 1000,
            currency: CurrencyCode.usd,
            date: DateTime(2026, 3, 1),
          ),
          throwsA(isA<CurrencyMismatchException>()),
        );
      },
    );

    test(
      'Blocks deletion of bank/account with records, currency change on used account, and direct deletion of debt transactions',
      () async {
        final bankWithTx = await bankAccountRepo.createBank(
          name: 'Ziraat Bankası',
        );
        final accWithTx = await bankAccountRepo.createAccount(
          bankId: bankWithTx,
          name: 'TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 50000,
        );
        await txRepo.addExpense(
          accountId: accWithTx,
          amountMinor: 5000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 1),
        );

        expect(
          () => bankAccountRepo.deleteAccount(accWithTx),
          throwsA(isA<ProtectedEntityException>()),
        );
        expect(
          () => bankAccountRepo.deleteBank(bankWithTx),
          throwsA(isA<ProtectedEntityException>()),
        );
        expect(
          () => bankAccountRepo.updateAccount(
            id: accWithTx,
            currency: CurrencyCode.usd,
          ),
          throwsA(isA<CurrencyMismatchException>()),
        );

        // Account with transfer blocked from deletion & currency change
        final bankWithTr = await bankAccountRepo.createBank(name: 'Yapı Kredi');
        final srcAcc = await bankAccountRepo.createAccount(
          bankId: bankWithTr,
          name: 'Src',
          currency: CurrencyCode.tryCurrency,
        );
        final dstAcc = await bankAccountRepo.createAccount(
          bankId: bankWithTr,
          name: 'Dst',
          currency: CurrencyCode.tryCurrency,
        );
        await txRepo.addTransfer(
          sourceAccountId: srcAcc,
          destinationAccountId: dstAcc,
          sourceAmountMinor: 1000,
          destinationAmountMinor: 1000,
          date: DateTime(2026, 3, 2),
        );
        expect(
          () => bankAccountRepo.deleteAccount(srcAcc),
          throwsA(isA<ProtectedEntityException>()),
        );
        expect(
          () => bankAccountRepo.deleteBank(bankWithTr),
          throwsA(isA<ProtectedEntityException>()),
        );
        expect(
          () => bankAccountRepo.updateAccount(
            id: srcAcc,
            currency: CurrencyCode.usd,
          ),
          throwsA(isA<CurrencyMismatchException>()),
        );

        // Account with debt payment blocked + direct delete of debt_repayment/debt_collection blocked
        final bankWithDebt = await bankAccountRepo.createBank(
          name: 'VakıfBank',
        );
        final debtAcc = await bankAccountRepo.createAccount(
          bankId: bankWithDebt,
          name: 'Debt TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 100000,
        );
        final owedByMeId = await debtRepo.createDebt(
          counterparty: 'Creditor',
          principalMinor: 30000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 3, 1),
        );
        final owedToMeId = await debtRepo.createDebt(
          counterparty: 'Debtor',
          principalMinor: 20000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_to_me',
          createdDate: DateTime(2026, 3, 1),
        );
        await debtRepo.recordPayment(
          debtId: owedByMeId,
          amountMinor: 5000,
          paymentDate: DateTime(2026, 3, 3),
          accountId: debtAcc,
        );
        await debtRepo.recordPayment(
          debtId: owedToMeId,
          amountMinor: 4000,
          paymentDate: DateTime(2026, 3, 4),
          accountId: debtAcc,
        );

        expect(
          () => bankAccountRepo.deleteAccount(debtAcc),
          throwsA(isA<ProtectedEntityException>()),
        );
        expect(
          () => bankAccountRepo.deleteBank(bankWithDebt),
          throwsA(isA<ProtectedEntityException>()),
        );

        final allTxs = await txRepo.getTransactions();
        final repaymentTx = allTxs.firstWhere(
          (t) => t.type == 'debt_repayment',
        );
        final collectionTx = allTxs.firstWhere(
          (t) => t.type == 'debt_collection',
        );

        expect(
          () => txRepo.deleteTransaction(repaymentTx.id),
          throwsA(isA<ProtectedEntityException>()),
        );
        expect(
          () => txRepo.deleteTransaction(collectionTx.id),
          throwsA(isA<ProtectedEntityException>()),
        );
        expect(
          () => txRepo.updateTransaction(id: repaymentTx.id, amountMinor: 100),
          throwsA(isA<ProtectedEntityException>()),
        );
      },
    );
  });
}
