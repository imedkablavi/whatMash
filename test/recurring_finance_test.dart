import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/core/recurrence/recurrence_calculator.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/category_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';

void main() {
  late AppDatabase db;
  late BankAccountRepository bankRepo;
  late CategoryRepository catRepo;
  late TransactionRepository txRepo;
  late DebtRepository debtRepo;
  late RecurringRepository recurringRepo;
  late SubscriptionRepository subRepo;

  late int ziraatId;
  late int ykbId;
  late int tryAcc;
  late int trySavingsAcc;
  late int usdAcc;
  late int salaryCatId;
  late int freelanceCatId;
  late int billsCatId;
  late int homeCatId;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankRepo = BankAccountRepository(db);
    catRepo = CategoryRepository(db);
    txRepo = TransactionRepository(db);
    debtRepo = DebtRepository(db);
    recurringRepo = RecurringRepository(db);
    subRepo = SubscriptionRepository(db);

    ziraatId = await bankRepo.createBank(name: 'Ziraat Bankası');
    ykbId = await bankRepo.createBank(name: 'Yapı Kredi');
    tryAcc = await bankRepo.createAccount(
      bankId: ziraatId,
      name: 'Ziraat TL',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 100000, // ₺1,000.00
    );
    trySavingsAcc = await bankRepo.createAccount(
      bankId: ykbId,
      name: 'YKB Birikim TL',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 50000, // ₺500.00
    );
    usdAcc = await bankRepo.createAccount(
      bankId: ykbId,
      name: 'YKB USD',
      currency: CurrencyCode.usd,
      openingBalanceMinor: 25000, // $250.00
    );

    final incCats = await catRepo.getCategories(kind: 'income');
    salaryCatId = incCats[0].id;
    freelanceCatId = incCats[1].id;
    final expCats = await catRepo.getCategories(kind: 'expense');
    homeCatId = expCats[0].id;
    billsCatId = expCats[5].id;
  });

  tearDown(() async {
    await db.close();
  });

  group('RecurrenceCalculator — Month-end & Leap-year Calculations', () {
    test(
      'Month-end day 31 clamps cleanly in 2026 (non-leap): Jan 31 -> Feb 28 -> Mar 31 -> Apr 30 -> May 31',
      () {
        final jan31 = DateTime(2026, 1, 31);
        final feb = RecurrenceCalculator.nextRecurringDate(
          current: jan31,
          frequency: 'monthly',
          anchorDay: 31,
        );
        expect(feb, DateTime(2026, 2, 28));

        final mar = RecurrenceCalculator.nextRecurringDate(
          current: feb,
          frequency: 'monthly',
          anchorDay: 31,
        );
        expect(mar, DateTime(2026, 3, 31));

        final apr = RecurrenceCalculator.nextRecurringDate(
          current: mar,
          frequency: 'monthly',
          anchorDay: 31,
        );
        expect(apr, DateTime(2026, 4, 30));

        final may = RecurrenceCalculator.nextRecurringDate(
          current: apr,
          frequency: 'monthly',
          anchorDay: 31,
        );
        expect(may, DateTime(2026, 5, 31));

        final generated = RecurrenceCalculator.generateDueRecurringDates(
          startFrom: jan31,
          upToDate: DateTime(2026, 5, 31),
          frequency: 'monthly',
          anchorDay: 31,
        );
        expect(generated, [
          DateTime(2026, 1, 31),
          DateTime(2026, 2, 28),
          DateTime(2026, 3, 31),
          DateTime(2026, 4, 30),
          DateTime(2026, 5, 31),
        ]);
      },
    );

    test(
      'Month-end day 31 clamps cleanly in 2024 (leap): Jan 31 -> Feb 29 -> Mar 31 -> Apr 30',
      () {
        final jan31 = DateTime(2024, 1, 31);
        final generated = RecurrenceCalculator.generateDueRecurringDates(
          startFrom: jan31,
          upToDate: DateTime(2024, 4, 30),
          frequency: 'monthly',
          anchorDay: 31,
        );
        expect(generated, [
          DateTime(2024, 1, 31),
          DateTime(2024, 2, 29),
          DateTime(2024, 3, 31),
          DateTime(2024, 4, 30),
        ]);
      },
    );

    test(
      'Leap-year anchor Feb 29, 2024 + 12 months -> Feb 28, 2025 -> Feb 28, 2026 -> Feb 28, 2027 -> Feb 29, 2028',
      () {
        final y2024 = DateTime(2024, 2, 29);
        final y2025 = RecurrenceCalculator.addMonthsClamped(
          y2024,
          12,
          anchorDay: 29,
        );
        final y2026 = RecurrenceCalculator.addMonthsClamped(
          y2025,
          12,
          anchorDay: 29,
        );
        final y2027 = RecurrenceCalculator.addMonthsClamped(
          y2026,
          12,
          anchorDay: 29,
        );
        final y2028 = RecurrenceCalculator.addMonthsClamped(
          y2027,
          12,
          anchorDay: 29,
        );

        expect(y2025, DateTime(2025, 2, 28));
        expect(y2026, DateTime(2026, 2, 28));
        expect(y2027, DateTime(2027, 2, 28));
        expect(y2028, DateTime(2028, 2, 29));

        // Also verify via annual billing date helper
        expect(
          RecurrenceCalculator.nextBillingDate(
            current: y2024,
            billingFrequency: 'annual',
            anchorDay: 29,
          ),
          DateTime(2025, 2, 28),
        );
        expect(
          RecurrenceCalculator.nextBillingDate(
            current: y2027,
            billingFrequency: 'annual',
            anchorDay: 29,
          ),
          DateTime(2028, 2, 29),
        );
      },
    );

    test(
      'Weekly, biweekly, and custom frequencies advance exact calendar days',
      () {
        final start = DateTime(2026, 3, 1);
        expect(
          RecurrenceCalculator.nextRecurringDate(
            current: start,
            frequency: 'weekly',
          ),
          DateTime(2026, 3, 8),
        );
        expect(
          RecurrenceCalculator.nextRecurringDate(
            current: start,
            frequency: 'biweekly',
          ),
          DateTime(2026, 3, 15),
        );
        expect(
          RecurrenceCalculator.nextRecurringDate(
            current: start,
            frequency: 'custom',
            customIntervalDays: 45,
          ),
          DateTime(2026, 4, 15),
        );
        expect(
          () => RecurrenceCalculator.nextRecurringDate(
            current: start,
            frequency: 'invalid',
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    test(
      'Month-end day 31 recurring rule advances Feb 28 -> Mar 31 in repository',
      () async {
        final ruleId = await recurringRepo.createIncomeRule(
          name: 'Month-end Salary',
          amountMinor: 1450000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 31,
          accountId: tryAcc,
          categoryId: salaryCatId,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 1, 31),
        );

        final res = await recurringRepo.processDueOccurrences(
          now: DateTime(2026, 4, 30, 12, 0),
        );
        expect(res.autoPosted, 4);
        expect(res.pendingCreated, 0);

        final occs = await recurringRepo.getOccurrences(
          ruleKind: 'income',
          ruleId: ruleId,
        );
        final dates = occs.map((o) => o.scheduledDate).toList()..sort();
        expect(dates, [
          DateTime(2026, 1, 31),
          DateTime(2026, 2, 28),
          DateTime(2026, 3, 31),
          DateTime(2026, 4, 30),
        ]);

        final updatedRule = (await recurringRepo.getIncomeRuleById(ruleId))!;
        expect(updatedRule.nextScheduledDate, DateTime(2026, 5, 31));
        expect(updatedRule.lastGeneratedDate, DateTime(2026, 4, 30));
      },
    );
  });

  group('Recurring Income & Idempotency', () {
    test(
      'Monthly salary ₺14,500 posted exactly once across repeated processDueOccurrences calls',
      () async {
        final ruleId = await recurringRepo.createIncomeRule(
          name: 'Monthly Salary',
          amountMinor: 1450000, // ₺14,500.00
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 1,
          accountId: tryAcc,
          categoryId: salaryCatId,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 3, 1),
        );

        final run1 = await recurringRepo.processDueOccurrences(
          now: DateTime(2026, 3, 15, 10, 0),
        );
        final run2 = await recurringRepo.processDueOccurrences(
          now: DateTime(2026, 3, 15, 10, 5),
        );
        final run3 = await recurringRepo.processDueOccurrences(
          now: DateTime(2026, 3, 31, 23, 59),
        );

        expect(run1, (autoPosted: 1, pendingCreated: 0));
        expect(run2, (autoPosted: 0, pendingCreated: 0));
        expect(run3, (autoPosted: 0, pendingCreated: 0));

        final txs = await txRepo.getTransactions(
          filter: const TransactionFilter(type: 'income'),
        );
        expect(txs.length, 1);
        expect(txs.single.amountMinor, 1450000);
        expect(txs.single.currency, 'TRY');
        expect(txs.single.source, 'recurring_auto');
        expect(
          txs.single.dedupeKey,
          RecurrenceCalculator.recurringIncomeIdempotencyKey(
            ruleId,
            DateTime(2026, 3, 1),
          ),
        );

        final occs = await recurringRepo.getOccurrences(
          ruleKind: 'income',
          ruleId: ruleId,
        );
        expect(occs.length, 1);
        expect(occs.single.status, 'auto_posted');
        expect(occs.single.isAutoEntry, isTrue);
        expect(occs.single.transactionId, txs.single.id);

        // Exact balance: ₺1,000.00 opening + ₺14,500.00 salary = ₺15,500.00
        expect(await bankRepo.computeAccountBalanceMinor(tryAcc), 1550000);
      },
    );

    test(
      'getIncomeIndicatorSummary separates recurringReceived (₺14,500) vs oneTimeReceived (₺2,000) -> actualReceived (₺16,500) + expectedUpcoming',
      () async {
        await recurringRepo.createIncomeRule(
          name: 'Salary',
          amountMinor: 1450000, // ₺14,500.00
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 1,
          accountId: tryAcc,
          categoryId: salaryCatId,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 3, 1),
        );

        // Second recurring income later in the same month (confirmation mode, not yet received)
        await recurringRepo.createIncomeRule(
          name: 'Rental Bonus',
          amountMinor: 350000, // ₺3,500.00
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 25,
          accountId: tryAcc,
          categoryId: freelanceCatId,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 3, 25),
        );

        await recurringRepo.processDueOccurrences(now: DateTime(2026, 3, 10));

        // One-time bonus ₺2,000.00
        await txRepo.addIncome(
          accountId: tryAcc,
          amountMinor: 200000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 12),
          categoryId: freelanceCatId,
          description: 'Side gig',
        );

        // Transfer into account must NOT count as income
        await txRepo.addTransfer(
          sourceAccountId: trySavingsAcc,
          destinationAccountId: tryAcc,
          sourceAmountMinor: 40000,
          destinationAmountMinor: 40000,
          date: DateTime(2026, 3, 14),
          description: 'Self transfer',
        );

        final summary = await recurringRepo.getIncomeIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );

        expect(summary.recurringReceived.tryMinor, 1450000);
        expect(summary.oneTimeReceived.tryMinor, 200000);
        expect(summary.actualReceived.tryMinor, 1650000);
        expect(summary.expectedUpcoming.tryMinor, 350000);
        expect(summary.recurringReceived.usdMinor, 0);
        expect(summary.oneTimeReceived.usdMinor, 0);
        expect(summary.actualReceived.usdMinor, 0);
        expect(summary.expectedUpcoming.usdMinor, 0);
        expect(summary.pendingCount, 0);
        expect(summary.incomeHistory.length, 2);
      },
    );

    test(
      'Automatic mode posts immediately (isAutoEntry: true); confirmation mode holds pending with balance unchanged until confirmOccurrence',
      () async {
        final autoRuleId = await recurringRepo.createIncomeRule(
          name: 'Auto Stipend',
          amountMinor: 500000, // ₺5,000.00
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 5,
          accountId: tryAcc,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 3, 5),
        );

        final confirmRuleId = await recurringRepo.createIncomeRule(
          name: 'Confirm Salary',
          amountMinor: 1450000, // ₺14,500.00
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 5,
          accountId: tryAcc,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 3, 5),
        );

        final res = await recurringRepo.processDueOccurrences(
          now: DateTime(2026, 3, 6),
        );
        expect(res, (autoPosted: 1, pendingCreated: 1));

        // Balance reflects ONLY opening (100000) + auto stipend (500000) = 600000
        expect(await bankRepo.computeAccountBalanceMinor(tryAcc), 600000);

        final autoOcc = (await recurringRepo.getOccurrences(
          ruleKind: 'income',
          ruleId: autoRuleId,
        )).single;
        expect(autoOcc.status, 'auto_posted');
        expect(autoOcc.isAutoEntry, isTrue);
        expect(autoOcc.transactionId, isNotNull);

        final pendingOcc = (await recurringRepo.getOccurrences(
          ruleKind: 'income',
          ruleId: confirmRuleId,
        )).single;
        expect(pendingOcc.status, 'pending');
        expect(pendingOcc.isAutoEntry, isFalse);
        expect(pendingOcc.transactionId, isNull);

        // Summary before confirmation shows pending in expectedUpcoming
        final beforeSummary = await recurringRepo.getIncomeIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );
        expect(beforeSummary.recurringReceived.tryMinor, 500000);
        expect(beforeSummary.expectedUpcoming.tryMinor, 1450000);
        expect(beforeSummary.pendingCount, 1);

        // Confirm pending occurrence
        final confirmedTxId = await recurringRepo.confirmOccurrence(
          pendingOcc.id,
          notes: 'Received on time',
        );
        final confirmedTx = await (db.select(
          db.transactions,
        )..where((t) => t.id.equals(confirmedTxId))).getSingleOrNull();
        expect(confirmedTx, isNotNull);
        expect(confirmedTx!.source, 'recurring_confirmed');
        expect(confirmedTx.amountMinor, 1450000);

        final updatedOcc = (await recurringRepo.getOccurrences(
          ruleKind: 'income',
          ruleId: confirmRuleId,
        )).single;
        expect(updatedOcc.status, 'confirmed');
        expect(updatedOcc.isAutoEntry, isFalse);
        expect(updatedOcc.transactionId, confirmedTxId);

        // Balance now includes confirmed salary: 600000 + 1450000 = 2050000
        expect(await bankRepo.computeAccountBalanceMinor(tryAcc), 2050000);

        final afterSummary = await recurringRepo.getIncomeIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );
        expect(afterSummary.recurringReceived.tryMinor, 1950000);
        expect(afterSummary.actualReceived.tryMinor, 1950000);
        expect(afterSummary.expectedUpcoming.tryMinor, 0);
        expect(afterSummary.pendingCount, 0);
      },
    );

    test(
      'Double confirmation, confirm-after-skip, and skip-after-confirm throw DuplicateOperationException',
      () async {
        final rule1 = await recurringRepo.createIncomeRule(
          name: 'Double Confirm Guard',
          amountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: tryAcc,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 3, 1),
        );
        final rule2 = await recurringRepo.createIncomeRule(
          name: 'Skip Guard',
          amountMinor: 200000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: tryAcc,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 3, 1),
        );

        await recurringRepo.processDueOccurrences(now: DateTime(2026, 3, 2));

        final occ1 = (await recurringRepo.getOccurrences(ruleId: rule1)).single;
        await recurringRepo.confirmOccurrence(occ1.id);

        await expectLater(
          () => recurringRepo.confirmOccurrence(occ1.id),
          throwsA(isA<DuplicateOperationException>()),
        );
        await expectLater(
          () => recurringRepo.skipOccurrence(occ1.id),
          throwsA(isA<DuplicateOperationException>()),
        );

        final occ2 = (await recurringRepo.getOccurrences(ruleId: rule2)).single;
        await recurringRepo.skipOccurrence(
          occ2.id,
          notes: 'Skipped this month',
        );
        expect(await bankRepo.computeAccountBalanceMinor(tryAcc), 200000);

        await expectLater(
          () => recurringRepo.confirmOccurrence(occ2.id),
          throwsA(isA<DuplicateOperationException>()),
        );
        await expectLater(
          () => recurringRepo.skipOccurrence(occ2.id),
          throwsA(isA<DuplicateOperationException>()),
        );
      },
    );

    test(
      'Multiple recurring income sources keep TRY and USD strictly separated',
      () async {
        await recurringRepo.createIncomeRule(
          name: 'TRY Salary',
          amountMinor: 1450000, // ₺14,500.00
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 1,
          accountId: tryAcc,
          categoryId: salaryCatId,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 3, 1),
        );
        await recurringRepo.createIncomeRule(
          name: 'USD Freelance',
          amountMinor: 120050, // $1,200.50
          currency: CurrencyCode.usd,
          frequency: 'monthly',
          dayOfMonth: 5,
          accountId: usdAcc,
          categoryId: freelanceCatId,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 3, 5),
        );
        await recurringRepo.createIncomeRule(
          name: 'USD Retainer Pending',
          amountMinor: 50000, // $500.00
          currency: CurrencyCode.usd,
          frequency: 'monthly',
          dayOfMonth: 20,
          accountId: usdAcc,
          categoryId: freelanceCatId,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 3, 20),
        );

        await recurringRepo.processDueOccurrences(now: DateTime(2026, 3, 10));

        // One-time USD income
        await txRepo.addIncome(
          accountId: usdAcc,
          amountMinor: 7525, // $75.25
          currency: CurrencyCode.usd,
          date: DateTime(2026, 3, 11),
          description: 'USD tip',
        );

        final summary = await recurringRepo.getIncomeIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );

        expect(summary.recurringReceived.tryMinor, 1450000);
        expect(summary.recurringReceived.usdMinor, 120050);
        expect(summary.oneTimeReceived.tryMinor, 0);
        expect(summary.oneTimeReceived.usdMinor, 7525);
        expect(summary.actualReceived.tryMinor, 1450000);
        expect(summary.actualReceived.usdMinor, 127575);
        expect(summary.expectedUpcoming.tryMinor, 0);
        expect(summary.expectedUpcoming.usdMinor, 50000);

        // Account balances exact
        expect(await bankRepo.computeAccountBalanceMinor(tryAcc), 1550000);
        expect(
          await bankRepo.computeAccountBalanceMinor(usdAcc),
          25000 + 120050 + 7525,
        );

        // Currency mismatch on rule creation rejected
        await expectLater(
          () => recurringRepo.createIncomeRule(
            name: 'Mismatched Currency',
            amountMinor: 10000,
            currency: CurrencyCode.usd,
            frequency: 'monthly',
            accountId: tryAcc,
            startDate: DateTime(2026, 3, 1),
          ),
          throwsA(isA<CurrencyMismatchException>()),
        );
      },
    );
  });

  group('Recurring Expenses & Outcome Indicator', () {
    test(
      'Recurring expenses separated from one-time & subscription expenses; transfers and debt repayments excluded',
      () async {
        // Recurring rent (automatic)
        await recurringRepo.createExpenseRule(
          name: 'Rent',
          amountMinor: 850000, // ₺8,500.00
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 1,
          accountId: tryAcc,
          categoryId: homeCatId,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 3, 1),
        );
        // Recurring internet (confirmation, pending until confirmed)
        final internetRuleId = await recurringRepo.createExpenseRule(
          name: 'Internet',
          amountMinor: 45000, // ₺450.00
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 5,
          accountId: tryAcc,
          categoryId: billsCatId,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 3, 5),
        );
        // Future recurring bill in same month
        await recurringRepo.createExpenseRule(
          name: 'Electricity',
          amountMinor: 60000, // ₺600.00
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 25,
          accountId: tryAcc,
          categoryId: billsCatId,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 3, 25),
        );
        // USD recurring expense
        await recurringRepo.createExpenseRule(
          name: 'Cloud Server',
          amountMinor: 2000, // $20.00
          currency: CurrencyCode.usd,
          frequency: 'monthly',
          dayOfMonth: 2,
          accountId: usdAcc,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 3, 2),
        );

        await recurringRepo.processDueOccurrences(now: DateTime(2026, 3, 10));

        // Confirm internet bill
        final internetOcc = (await recurringRepo.getOccurrences(
          ruleKind: 'expense',
          ruleId: internetRuleId,
        )).single;
        await recurringRepo.confirmOccurrence(internetOcc.id);

        // Subscription payment (source: subscription_confirmed)
        final subId = await subRepo.createSubscription(
          name: 'Spotify',
          amountMinor: 6000, // ₺60.00
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 3),
          accountId: tryAcc,
        );
        await subRepo.processDueBillingPeriods(now: DateTime(2026, 3, 10));
        final subPeriod = (await subRepo.getBillingHistory(
          subscriptionId: subId,
        )).firstWhere((p) => p.status == 'unpaid');
        await subRepo.markPeriodPaid(
          subPeriod.id,
          accountId: tryAcc,
          paidAt: DateTime(2026, 3, 3),
        );

        // One-time expense
        await txRepo.addExpense(
          accountId: tryAcc,
          amountMinor: 12500, // ₺125.00
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 8),
          description: 'Coffee beans',
        );

        // Transfer (MUST be excluded from Outcome)
        await txRepo.addTransfer(
          sourceAccountId: tryAcc,
          destinationAccountId: trySavingsAcc,
          sourceAmountMinor: 30000,
          destinationAmountMinor: 30000,
          date: DateTime(2026, 3, 9),
          description: 'Savings transfer',
        );

        // Debt repayment (MUST be excluded from Outcome)
        final debtId = await debtRepo.createDebt(
          counterparty: 'Friend',
          principalMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 3, 1),
          linkedAccountId: tryAcc,
        );
        await debtRepo.recordPayment(
          debtId: debtId,
          amountMinor: 15000,
          accountId: tryAcc,
          paymentDate: DateTime(2026, 3, 9),
        );

        final outcome = await recurringRepo.getOutcomeIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );

        expect(outcome.recurringConfirmed.tryMinor, 850000 + 45000);
        expect(outcome.oneTimeConfirmed.tryMinor, 12500);
        expect(outcome.subscriptionConfirmed.tryMinor, 6000);
        expect(outcome.actualConfirmed.tryMinor, 850000 + 45000 + 12500 + 6000);
        expect(outcome.expectedUpcoming.tryMinor, 60000);

        expect(outcome.recurringConfirmed.usdMinor, 2000);
        expect(outcome.oneTimeConfirmed.usdMinor, 0);
        expect(outcome.subscriptionConfirmed.usdMinor, 0);
        expect(outcome.actualConfirmed.usdMinor, 2000);
        expect(outcome.expectedUpcoming.usdMinor, 0);
      },
    );
  });

  group('Missed Occurrences Catch-up, Statuses & Protected Deletion', () {
    test(
      'Catch-up after app restart generates 3 missed monthly occurrences with zero duplicates across reopen',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'wm_rec_catchup_',
        );
        final dbFile = File(p.join(tempDir.path, 'catchup.db'));

        try {
          // Session 1: rule created starting 3 months ago
          final db1 = AppDatabase.forTesting(NativeDatabase(dbFile));
          final bankRepo1 = BankAccountRepository(db1);
          final recRepo1 = RecurringRepository(db1);

          final bankId = await bankRepo1.createBank(name: 'Ziraat');
          final accId = await bankRepo1.createAccount(
            bankId: bankId,
            name: 'Salary TL',
            currency: CurrencyCode.tryCurrency,
            openingBalanceMinor: 0,
          );
          final ruleId = await recRepo1.createIncomeRule(
            name: 'Salary',
            amountMinor: 1450000,
            currency: CurrencyCode.tryCurrency,
            frequency: 'monthly',
            dayOfMonth: 1,
            accountId: accId,
            recordingMode: 'automatic',
            startDate: DateTime(2026, 1, 1),
          );
          await db1.close();

          // Session 2: app reopened 3 months later -> catch up Jan, Feb, Mar
          final db2 = AppDatabase.forTesting(NativeDatabase(dbFile));
          final bankRepo2 = BankAccountRepository(db2);
          final recRepo2 = RecurringRepository(db2);
          final txRepo2 = TransactionRepository(db2);

          final catchup = await recRepo2.processDueOccurrences(
            now: DateTime(2026, 3, 15),
          );
          expect(catchup, (autoPosted: 3, pendingCreated: 0));

          // Re-run immediately: zero duplicates
          final rerun = await recRepo2.processDueOccurrences(
            now: DateTime(2026, 3, 15),
          );
          expect(rerun, (autoPosted: 0, pendingCreated: 0));

          final occs = await recRepo2.getOccurrences(
            ruleKind: 'income',
            ruleId: ruleId,
          );
          expect(occs.length, 3);
          expect(occs.map((o) => o.scheduledDate).toSet(), {
            DateTime(2026, 1, 1),
            DateTime(2026, 2, 1),
            DateTime(2026, 3, 1),
          });

          final txs = await txRepo2.getTransactions(
            filter: const TransactionFilter(type: 'income'),
          );
          expect(txs.length, 3);
          expect(
            await bankRepo2.computeAccountBalanceMinor(accId),
            1450000 * 3,
          );
          await db2.close();
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );

    test('Paused and stopped rules generate NO occurrences', () async {
      final pausedInc = await recurringRepo.createIncomeRule(
        name: 'Paused Income',
        amountMinor: 500000,
        currency: CurrencyCode.tryCurrency,
        frequency: 'monthly',
        accountId: tryAcc,
        recordingMode: 'automatic',
        startDate: DateTime(2026, 1, 1),
      );
      await recurringRepo.setIncomeRuleStatus(pausedInc, 'paused');

      final stoppedExp = await recurringRepo.createExpenseRule(
        name: 'Stopped Expense',
        amountMinor: 200000,
        currency: CurrencyCode.tryCurrency,
        frequency: 'monthly',
        accountId: tryAcc,
        recordingMode: 'automatic',
        startDate: DateTime(2026, 1, 1),
      );
      await recurringRepo.setExpenseRuleStatus(stoppedExp, 'stopped');

      final res = await recurringRepo.processDueOccurrences(
        now: DateTime(2026, 4, 15),
      );
      expect(res, (autoPosted: 0, pendingCreated: 0));
      expect(await recurringRepo.getOccurrences(), isEmpty);
      expect(await bankRepo.computeAccountBalanceMinor(tryAcc), 100000);
    });

    test(
      'Protected deletion blocks deleting rules with posted/confirmed occurrences and accounts linked to rules',
      () async {
        // Dedicated account for rule linkage test (no transactions!)
        final linkedAcc = await bankRepo.createAccount(
          bankId: ziraatId,
          name: 'Rule-only Account',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 0,
        );

        final pendingRule = await recurringRepo.createIncomeRule(
          name: 'Pending Only Rule',
          amountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: linkedAcc,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 3, 1),
        );

        // Account cannot be deleted while linked to recurring rule (even before any occurrences)
        await expectLater(
          () => bankRepo.deleteAccount(linkedAcc),
          throwsA(isA<ProtectedEntityException>()),
        );

        await recurringRepo.processDueOccurrences(now: DateTime(2026, 3, 2));

        // Pending-only rule CAN be deleted (cleans up pending occurrences)
        await recurringRepo.deleteIncomeRule(pendingRule);
        expect(await recurringRepo.getIncomeRuleById(pendingRule), isNull);
        expect(
          await recurringRepo.getOccurrences(ruleId: pendingRule),
          isEmpty,
        );

        // Now account has no rules and can be deleted
        await bankRepo.deleteAccount(linkedAcc);
        expect(await bankRepo.getAccountById(linkedAcc), isNull);

        // Posted income rule CANNOT be deleted
        final autoIncRule = await recurringRepo.createIncomeRule(
          name: 'Posted Income Rule',
          amountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: tryAcc,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 3, 1),
        );
        // Confirmed expense rule CANNOT be deleted
        final confirmExpRule = await recurringRepo.createExpenseRule(
          name: 'Confirmed Expense Rule',
          amountMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: tryAcc,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 3, 1),
        );
        await recurringRepo.processDueOccurrences(now: DateTime(2026, 3, 2));

        await expectLater(
          () => recurringRepo.deleteIncomeRule(autoIncRule),
          throwsA(isA<ProtectedEntityException>()),
        );

        final expOcc = (await recurringRepo.getOccurrences(
          ruleKind: 'expense',
          ruleId: confirmExpRule,
        )).single;
        await recurringRepo.confirmOccurrence(expOcc.id);

        await expectLater(
          () => recurringRepo.deleteExpenseRule(confirmExpRule),
          throwsA(isA<ProtectedEntityException>()),
        );
      },
    );
  });
}
