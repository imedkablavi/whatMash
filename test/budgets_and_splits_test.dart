import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/budget_repository.dart';
import 'package:whatmash/data/repositories/category_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/split_transaction_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/report_service.dart';

void main() {
  late AppDatabase db;
  late BankAccountRepository bankAccountRepo;
  late CategoryRepository categoryRepo;
  late TransactionRepository txRepo;
  late DebtRepository debtRepo;
  late RecurringRepository recurringRepo;
  late SubscriptionRepository subscriptionRepo;
  late BudgetRepository budgetRepo;
  late SplitTransactionRepository splitRepo;
  late ReportService reportService;

  late int tryAccountA;
  late int tryAccountB;
  late int usdAccount;

  late int foodCat;
  late int householdCat;
  late int cleaningCat;
  late int personalCat;
  late int subscriptionsCat;
  late int salaryCat;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankAccountRepo = BankAccountRepository(db);
    categoryRepo = CategoryRepository(db);
    txRepo = TransactionRepository(db);
    debtRepo = DebtRepository(db);
    recurringRepo = RecurringRepository(db);
    subscriptionRepo = SubscriptionRepository(db);
    budgetRepo = BudgetRepository(db);
    splitRepo = SplitTransactionRepository(db);
    reportService = ReportService(db);

    final bankId = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
    tryAccountA = await bankAccountRepo.createAccount(
      bankId: bankId,
      name: 'Vadesiz TL',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 1000000, // 10,000.00 TRY
    );
    tryAccountB = await bankAccountRepo.createAccount(
      bankId: bankId,
      name: 'Günlük TL',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 500000, // 5,000.00 TRY
    );
    usdAccount = await bankAccountRepo.createAccount(
      bankId: bankId,
      name: 'Dolar Hesabı',
      currency: CurrencyCode.usd,
      openingBalanceMinor: 200000, // 2,000.00 USD
    );

    foodCat = await categoryRepo.createCategory(
      nameAr: 'طعام',
      nameTr: 'Gıda',
      kind: 'expense',
    );
    householdCat = await categoryRepo.createCategory(
      nameAr: 'منزل',
      nameTr: 'Ev',
      kind: 'expense',
    );
    cleaningCat = await categoryRepo.createCategory(
      nameAr: 'تنظيف',
      nameTr: 'Temizlik',
      kind: 'expense',
    );
    personalCat = await categoryRepo.createCategory(
      nameAr: 'شخصي',
      nameTr: 'Kişisel',
      kind: 'expense',
    );
    subscriptionsCat = await categoryRepo.createCategory(
      nameAr: 'اشتراكات',
      nameTr: 'Abonelikler',
      kind: 'expense',
    );
    salaryCat = await categoryRepo.createCategory(
      nameAr: 'راتب',
      nameTr: 'Maaş',
      kind: 'income',
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('Budgets (Section 7 B)', () {
    test(
      'creates monthly TRY & USD budgets strictly separated and never alters balances',
      () async {
        final tryBudgetId = await budgetRepo.createBudget(
          name: 'TRY Food Budget',
          categoryId: foodCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 300000, // 3,000.00 TRY
        );
        final usdBudgetId = await budgetRepo.createBudget(
          name: 'USD Food Budget',
          categoryId: foodCat,
          currency: CurrencyCode.usd,
          limitMinor: 20000, // 200.00 USD
        );

        final date = DateTime(2026, 5, 10);
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 120000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'TRY groceries',
        );
        await txRepo.addExpense(
          accountId: usdAccount,
          categoryId: foodCat,
          amountMinor: 5000,
          currency: CurrencyCode.usd,
          date: date,
          description: 'USD dining',
        );

        final allStatuses = await budgetRepo.getBudgetStatusesForMonth(2026, 5);
        expect(allStatuses.length, 2);

        final tryStatus = allStatuses.firstWhere(
          (s) => s.budget.id == tryBudgetId,
        );
        final usdStatus = allStatuses.firstWhere(
          (s) => s.budget.id == usdBudgetId,
        );

        expect(tryStatus.currency, CurrencyCode.tryCurrency);
        expect(tryStatus.spentMinor, 120000);
        expect(tryStatus.remainingMinor, 180000);
        expect(tryStatus.effectiveLimitMinor, 300000);

        expect(usdStatus.currency, CurrencyCode.usd);
        expect(usdStatus.spentMinor, 5000);
        expect(usdStatus.remainingMinor, 15000);
        expect(usdStatus.effectiveLimitMinor, 20000);

        // Currency filtering works strictly.
        final onlyTry = await budgetRepo.getBudgetStatusesForMonth(
          2026,
          5,
          currency: CurrencyCode.tryCurrency,
        );
        expect(onlyTry.map((s) => s.budget.id), [tryBudgetId]);

        final onlyUsd = await budgetRepo.getBudgetStatusesForMonth(
          2026,
          5,
          currency: CurrencyCode.usd,
        );
        expect(onlyUsd.map((s) => s.budget.id), [usdBudgetId]);

        // Planning budgets never create phantom transactions or transfers.
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryAccountA),
          1000000 - 120000,
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(usdAccount),
          200000 - 5000,
        );
        expect((await txRepo.getTransactions()).length, 2);
        expect((await txRepo.getTransfers()).length, 0);
      },
    );

    test(
      'account-specific budget counts only expenses on that account',
      () async {
        final acctABudgetId = await budgetRepo.createBudget(
          name: 'Account A Food',
          categoryId: foodCat,
          accountId: tryAccountA,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
        );
        final globalBudgetId = await budgetRepo.createBudget(
          name: 'Global TRY Food',
          categoryId: foodCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 200000,
        );

        final date = DateTime(2026, 6, 5);
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 40000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'On A',
        );
        await txRepo.addExpense(
          accountId: tryAccountB,
          categoryId: foodCat,
          amountMinor: 65000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'On B',
        );

        final statuses = await budgetRepo.getBudgetStatusesForMonth(2026, 6);
        final acctAStatus = statuses.firstWhere(
          (s) => s.budget.id == acctABudgetId,
        );
        final globalStatus = statuses.firstWhere(
          (s) => s.budget.id == globalBudgetId,
        );

        expect(acctAStatus.account?.id, tryAccountA);
        expect(acctAStatus.spentMinor, 40000);
        expect(acctAStatus.remainingMinor, 60000);

        expect(globalStatus.account, isNull);
        expect(globalStatus.spentMinor, 105000);
        expect(globalStatus.remainingMinor, 95000);

        // Account filter returns only budgets scoped to that account.
        final filtered = await budgetRepo.getBudgetStatusesForMonth(
          2026,
          6,
          accountId: tryAccountA,
        );
        expect(filtered.map((s) => s.budget.id), [acctABudgetId]);
      },
    );

    test(
      'excludes transfers, debt_repayment, debt_collection, income, and unconfirmed recurring occurrences',
      () async {
        final budgetId = await budgetRepo.createBudget(
          name: 'All TRY Expenses',
          currency: CurrencyCode.tryCurrency,
          limitMinor: 500000,
        );

        final date = DateTime(2026, 7, 15);

        // 1. Income (excluded)
        await txRepo.addIncome(
          accountId: tryAccountA,
          categoryId: salaryCat,
          amountMinor: 900000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'Salary',
        );

        // 2. Internal transfer (excluded)
        await txRepo.addTransfer(
          sourceAccountId: tryAccountA,
          destinationAccountId: tryAccountB,
          sourceAmountMinor: 150000,
          destinationAmountMinor: 150000,
          date: date,
          description: 'Internal move',
        );

        // 3. Debt repayment (excluded)
        final debtOwedByMe = await debtRepo.createDebt(
          counterparty: 'Ahmet',
          principalMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: date,
          linkedAccountId: tryAccountA,
        );
        await debtRepo.recordPayment(
          debtId: debtOwedByMe,
          amountMinor: 40000,
          paymentDate: date,
          accountId: tryAccountA,
        );

        // 4. Debt collection (excluded)
        final debtOwedToMe = await debtRepo.createDebt(
          counterparty: 'Mehmet',
          principalMinor: 80000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_to_me',
          createdDate: date,
          linkedAccountId: tryAccountA,
        );
        await debtRepo.recordPayment(
          debtId: debtOwedToMe,
          amountMinor: 30000,
          paymentDate: date,
          accountId: tryAccountA,
        );

        // 5. Unconfirmed (pending) recurring expense occurrence (excluded)
        await recurringRepo.createExpenseRule(
          name: 'Rent',
          amountMinor: 200000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          dayOfMonth: 15,
          accountId: tryAccountA,
          categoryId: householdCat,
          recordingMode: 'confirmation',
          startDate: date,
        );
        final processed = await recurringRepo.processDueOccurrences(now: date);
        expect(processed.pendingCreated, 1);
        expect(processed.autoPosted, 0);

        // 6. Single real confirmed expense (included)
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 25000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'Real expense',
        );

        final beforeConfirm = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          7,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(beforeConfirm.spentMinor, 25000);

        // Confirming the pending recurring occurrence DOES include it now.
        final pending = await recurringRepo.getOccurrences(status: 'pending');
        expect(pending.length, 1);
        await recurringRepo.confirmOccurrence(pending.first.id);

        final afterConfirm = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          7,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(afterConfirm.spentMinor, 225000);
      },
    );

    test(
      '80% warning and 100% exceeded thresholds evaluate accurately',
      () async {
        final budgetId = await budgetRepo.createBudget(
          name: 'Threshold Test',
          categoryId: foodCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
          warningThresholdPercent: 80,
        );

        final customBudgetId = await budgetRepo.createBudget(
          name: 'Custom 50% Threshold',
          categoryId: personalCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
          warningThresholdPercent: 50,
        );

        final d = DateTime(2026, 4, 1);

        // 79,999 minor (< 80%): neither warning nor exceeded.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 79999,
          currency: CurrencyCode.tryCurrency,
          date: d,
        );
        var status = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          4,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(status.isWarning, isFalse);
        expect(status.isExceeded, isFalse);

        // +1 minor -> exact 80%: warning true, exceeded false.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 1,
          currency: CurrencyCode.tryCurrency,
          date: d,
        );
        status = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          4,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(status.spentMinor, 80000);
        expect(status.utilizationRatio, closeTo(0.8, 1e-9));
        expect(status.isWarning, isTrue);
        expect(status.isExceeded, isFalse);

        // +19,999 minor -> 99,999 minor: still warning only.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 19999,
          currency: CurrencyCode.tryCurrency,
          date: d,
        );
        status = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          4,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(status.isWarning, isTrue);
        expect(status.isExceeded, isFalse);

        // +1 minor -> exact 100%: warning true, exceeded true.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 1,
          currency: CurrencyCode.tryCurrency,
          date: d,
        );
        status = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          4,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(status.spentMinor, 100000);
        expect(status.remainingMinor, 0);
        expect(status.utilizationRatio, closeTo(1.0, 1e-9));
        expect(status.isWarning, isTrue);
        expect(status.isExceeded, isTrue);

        // +20,000 minor -> 120,000 minor: negative remaining.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 20000,
          currency: CurrencyCode.tryCurrency,
          date: d,
        );
        status = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          4,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(status.remainingMinor, -20000);
        expect(status.isWarning, isTrue);
        expect(status.isExceeded, isTrue);

        // Custom 50% threshold triggers warning at exactly 50%.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: personalCat,
          amountMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          date: d,
        );
        final customStatus = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          4,
        )).firstWhere((s) => s.budget.id == customBudgetId);
        expect(customStatus.isWarning, isTrue);
        expect(customStatus.isExceeded, isFalse);
      },
    );

    test(
      'markAlertSent is idempotent and preserves first alert timestamp',
      () async {
        final budgetId = await budgetRepo.createBudget(
          name: 'Alert Idempotency',
          categoryId: foodCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
        );

        await budgetRepo.markAlertSent(budgetId, 2026, 5, is100Percent: false);
        final first80 = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          5,
        )).firstWhere((s) => s.budget.id == budgetId).alert80SentAt;
        expect(first80, isNotNull);

        final initial100 = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          5,
        )).firstWhere((s) => s.budget.id == budgetId).alert100SentAt;
        expect(initial100, isNull);

        await Future<void>.delayed(const Duration(milliseconds: 20));
        await budgetRepo.markAlertSent(budgetId, 2026, 5, is100Percent: false);
        final second80 = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          5,
        )).firstWhere((s) => s.budget.id == budgetId).alert80SentAt;
        expect(second80, first80);

        await budgetRepo.markAlertSent(budgetId, 2026, 5, is100Percent: true);
        final first100 = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          5,
        )).firstWhere((s) => s.budget.id == budgetId).alert100SentAt;
        expect(first100, isNotNull);

        await Future<void>.delayed(const Duration(milliseconds: 20));
        await budgetRepo.markAlertSent(budgetId, 2026, 5, is100Percent: true);
        final statusAfterRepeat = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          5,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(statusAfterRepeat.alert80SentAt, first80);
        expect(statusAfterRepeat.alert100SentAt, first100);

        expect(
          () => budgetRepo.markAlertSent(999999, 2026, 5, is100Percent: false),
          throwsA(isA<ValidationException>()),
        );
      },
    );

    test(
      'subscription payment is counted strictly once (no double counting)',
      () async {
        final budgetId = await budgetRepo.createBudget(
          name: 'Subscriptions Budget',
          categoryId: subscriptionsCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
        );

        final dueDate = DateTime(2026, 8, 10);

        // Confirmation-mode subscription: commitment / unpaid period NOT counted.
        final manualSubId = await subscriptionRepo.createSubscription(
          name: 'Spotify',
          amountMinor: 15000,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: dueDate,
          accountId: tryAccountA,
          categoryId: subscriptionsCat,
          recordingMode: 'confirmation',
        );
        await subscriptionRepo.processDueBillingPeriods(now: dueDate);

        var status = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          8,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(status.spentMinor, 0);

        final periods = await subscriptionRepo.getBillingHistory(
          subscriptionId: manualSubId,
        );
        final duePeriod = periods.firstWhere((p) => p.dueDate == dueDate);
        expect(duePeriod.status, 'unpaid');
        await subscriptionRepo.markPeriodPaid(
          duePeriod.id,
          accountId: tryAccountA,
          paidAt: dueDate,
        );

        status = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          8,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(status.spentMinor, 15000);

        // Auto-post subscription: counted strictly once even across re-runs.
        await subscriptionRepo.createSubscription(
          name: 'Cloud Hosting',
          amountMinor: 25000,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: dueDate,
          accountId: tryAccountA,
          categoryId: subscriptionsCat,
          recordingMode: 'automatic',
        );
        await subscriptionRepo.processDueBillingPeriods(now: dueDate);
        await subscriptionRepo.processDueBillingPeriods(now: dueDate);

        status = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          8,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(status.spentMinor, 40000);
      },
    );

    test(
      'rollover carries unused balance forward and never carries negative overspend',
      () async {
        final rolloverId = await budgetRepo.createBudget(
          name: 'Rollover Food',
          categoryId: foodCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
          rolloverEnabled: true,
        );
        final noRolloverId = await budgetRepo.createBudget(
          name: 'No Rollover Household',
          categoryId: householdCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
          rolloverEnabled: false,
        );

        // Month 1 (Jan 2026): spend 70,000 -> unused 30,000.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 70000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 1, 10),
        );
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: householdCat,
          amountMinor: 40000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 1, 10),
        );

        // Month 2 (Feb 2026): rollover adds 30,000 -> effective 130,000.
        // Spend 150,000 -> overspend by 20,000.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 150000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 2, 10),
        );
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: householdCat,
          amountMinor: 25000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 2, 10),
        );

        final febStatuses = await budgetRepo.getBudgetStatusesForMonth(2026, 2);
        final febRollover = febStatuses.firstWhere(
          (s) => s.budget.id == rolloverId,
        );
        final febNoRollover = febStatuses.firstWhere(
          (s) => s.budget.id == noRolloverId,
        );

        expect(febRollover.baseLimitMinor, 100000);
        expect(febRollover.rolloverMinor, 30000);
        expect(febRollover.effectiveLimitMinor, 130000);
        expect(febRollover.spentMinor, 150000);
        expect(febRollover.remainingMinor, -20000);
        expect(febRollover.isExceeded, isTrue);
        expect(febRollover.previousMonthSpentMinor, 70000);
        expect(febRollover.deltaFromPreviousMinor, 80000);

        expect(febNoRollover.rolloverMinor, 0);
        expect(febNoRollover.effectiveLimitMinor, 100000);

        // Month 3 (Mar 2026): overspend in Feb MUST NOT produce negative rollover.
        final marStatuses = await budgetRepo.getBudgetStatusesForMonth(2026, 3);
        final marRollover = marStatuses.firstWhere(
          (s) => s.budget.id == rolloverId,
        );
        expect(marRollover.rolloverMinor, 0);
        expect(marRollover.effectiveLimitMinor, 100000);
        expect(marRollover.spentMinor, 0);
        expect(marRollover.remainingMinor, 100000);
        expect(marRollover.previousMonthSpentMinor, 150000);
        expect(marRollover.deltaFromPreviousMinor, -150000);
      },
    );

    test(
      'multi-month positive rollover compounds accurately across consecutive months',
      () async {
        final budgetId = await budgetRepo.createBudget(
          name: 'Compounding Rollover',
          categoryId: cleaningCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
          rolloverEnabled: true,
        );

        // Month 1 (Jan): spend 60,000 -> unused 40,000.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: cleaningCat,
          amountMinor: 60000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 1, 5),
        );
        // Month 2 (Feb): effective 140,000, spend 20,000 -> unused 120,000.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: cleaningCat,
          amountMinor: 20000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 2, 5),
        );

        final marStatus = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          3,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(marStatus.rolloverMinor, 120000);
        expect(marStatus.effectiveLimitMinor, 220000);
      },
    );

    test(
      'archived category budget is preserved cleanly with isCategoryArchived == true',
      () async {
        final tempCat = await categoryRepo.createCategory(
          nameAr: 'قديمة',
          nameTr: 'Eski',
          kind: 'expense',
        );
        final budgetId = await budgetRepo.createBudget(
          name: 'Archived Cat Budget',
          categoryId: tempCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 50000,
        );
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: tempCat,
          amountMinor: 22000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 12),
          description: 'Historical spend',
        );

        await categoryRepo.setArchived(tempCat, true);

        final status = (await budgetRepo.getBudgetStatusesForMonth(
          2026,
          5,
        )).firstWhere((s) => s.budget.id == budgetId);
        expect(status.isCategoryArchived, isTrue);
        expect(status.category?.id, tempCat);
        expect(status.spentMinor, 22000);
        expect(status.remainingMinor, 28000);
      },
    );

    test(
      'rejects invalid limit, currency mismatch, invalid threshold, and bad CRUD inputs',
      () async {
        // limitMinor <= 0
        await expectLater(
          budgetRepo.createBudget(
            name: 'Zero Limit',
            currency: CurrencyCode.tryCurrency,
            limitMinor: 0,
          ),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          budgetRepo.createBudget(
            name: 'Negative Limit',
            currency: CurrencyCode.tryCurrency,
            limitMinor: -100,
          ),
          throwsA(isA<ValidationException>()),
        );

        // Account currency mismatch
        await expectLater(
          budgetRepo.createBudget(
            name: 'Mismatched Account',
            accountId: usdAccount,
            currency: CurrencyCode.tryCurrency,
            limitMinor: 10000,
          ),
          throwsA(isA<CurrencyMismatchException>()),
        );

        // Invalid warning threshold
        await expectLater(
          budgetRepo.createBudget(
            name: 'Threshold 0',
            currency: CurrencyCode.tryCurrency,
            limitMinor: 10000,
            warningThresholdPercent: 0,
          ),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          budgetRepo.createBudget(
            name: 'Threshold 101',
            currency: CurrencyCode.tryCurrency,
            limitMinor: 10000,
            warningThresholdPercent: 101,
          ),
          throwsA(isA<ValidationException>()),
        );

        // Empty name
        await expectLater(
          budgetRepo.createBudget(
            name: '   ',
            currency: CurrencyCode.tryCurrency,
            limitMinor: 10000,
          ),
          throwsA(isA<ValidationException>()),
        );

        // Non-existent category / account
        await expectLater(
          budgetRepo.createBudget(
            name: 'Bad Cat',
            categoryId: 999999,
            currency: CurrencyCode.tryCurrency,
            limitMinor: 10000,
          ),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          budgetRepo.createBudget(
            name: 'Bad Acct',
            accountId: 999999,
            currency: CurrencyCode.tryCurrency,
            limitMinor: 10000,
          ),
          throwsA(isA<ValidationException>()),
        );

        // Update mismatch rejection + deactivate/reactivate/delete lifecycle
        final id = await budgetRepo.createBudget(
          name: 'Valid Budget',
          accountId: tryAccountA,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 50000,
        );
        await expectLater(
          budgetRepo.updateBudget(id: id, currency: CurrencyCode.usd),
          throwsA(isA<CurrencyMismatchException>()),
        );

        await budgetRepo.setBudgetActive(id, false);
        expect((await budgetRepo.getBudgets()).length, 0);
        expect((await budgetRepo.getBudgets(includeInactive: true)).length, 1);

        await budgetRepo.deleteBudget(id);
        expect(await budgetRepo.getBudgetById(id), isNull);

        // Invalid month / year
        await expectLater(
          budgetRepo.getBudgetStatusesForMonth(2026, 0),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          budgetRepo.getBudgetStatusesForMonth(2026, 13),
          throwsA(isA<ValidationException>()),
        );
      },
    );
  });

  group('Split Transactions (Section 7 G)', () {
    test(
      'supports single allocation and multi-category TRY 1,500 split',
      () async {
        final date = DateTime(2026, 5, 20);
        final singleTxId = await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'Single split',
        );
        await splitRepo.saveAllocations(
          transactionId: singleTxId,
          allocations: [
            SplitAllocationInput(
              categoryId: householdCat,
              amountMinor: 50000,
              notes: 'Reallocated fully',
            ),
          ],
        );
        final singleAllocs = await splitRepo.getAllocationsForTransaction(
          singleTxId,
        );
        expect(singleAllocs.length, 1);
        expect(singleAllocs.first.categoryId, householdCat);
        expect(singleAllocs.first.amountMinor, 50000);
        expect(singleAllocs.first.currency, 'TRY');
        expect(singleAllocs.first.notes, 'Reallocated fully');

        // Multi-allocation: TRY 1,500 split into Food 700, Household 400, Cleaning 250, Personal 150.
        final multiTxId = await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 150000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'Hypermarket receipt',
        );
        await splitRepo.saveAllocations(
          transactionId: multiTxId,
          allocations: [
            SplitAllocationInput(categoryId: foodCat, amountMinor: 70000),
            SplitAllocationInput(categoryId: householdCat, amountMinor: 40000),
            SplitAllocationInput(categoryId: cleaningCat, amountMinor: 25000),
            SplitAllocationInput(categoryId: personalCat, amountMinor: 15000),
          ],
        );

        final multiAllocs = await splitRepo.getAllocationsForTransaction(
          multiTxId,
        );
        expect(multiAllocs.length, 4);
        expect(
          multiAllocs.fold<int>(0, (sum, a) => sum + a.amountMinor),
          150000,
        );

        final counts = await splitRepo.getSplitCountsByTransactionIds([
          singleTxId,
          multiTxId,
        ]);
        expect(counts[singleTxId], 1);
        expect(counts[multiTxId], 4);

        // Income transactions can also be split.
        final incomeTxId = await txRepo.addIncome(
          accountId: tryAccountA,
          categoryId: salaryCat,
          amountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'Split income',
        );
        await splitRepo.saveAllocations(
          transactionId: incomeTxId,
          allocations: [
            SplitAllocationInput(categoryId: salaryCat, amountMinor: 60000),
            SplitAllocationInput(categoryId: personalCat, amountMinor: 40000),
          ],
        );
        expect(
          (await splitRepo.getAllocationsForTransaction(incomeTxId)).length,
          2,
        );
      },
    );

    test(
      'enforces exact sum validation with ValidationException(code: split_mismatch)',
      () async {
        final txId = await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 150000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 21),
        );

        // Valid baseline saved first to verify failed saves are atomic.
        await splitRepo.saveAllocations(
          transactionId: txId,
          allocations: [
            SplitAllocationInput(categoryId: foodCat, amountMinor: 100000),
            SplitAllocationInput(categoryId: householdCat, amountMinor: 50000),
          ],
        );

        // Under-allocated by 1 minor unit.
        await expectLater(
          splitRepo.saveAllocations(
            transactionId: txId,
            allocations: [
              SplitAllocationInput(categoryId: foodCat, amountMinor: 100000),
              SplitAllocationInput(
                categoryId: householdCat,
                amountMinor: 49999,
              ),
            ],
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'split_mismatch',
            ),
          ),
        );

        // Over-allocated by 1 minor unit.
        await expectLater(
          splitRepo.saveAllocations(
            transactionId: txId,
            allocations: [
              SplitAllocationInput(categoryId: foodCat, amountMinor: 100000),
              SplitAllocationInput(
                categoryId: householdCat,
                amountMinor: 50001,
              ),
            ],
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'split_mismatch',
            ),
          ),
        );

        // Empty list.
        await expectLater(
          splitRepo.saveAllocations(transactionId: txId, allocations: const []),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'split_empty',
            ),
          ),
        );

        // Zero or negative amount.
        await expectLater(
          splitRepo.saveAllocations(
            transactionId: txId,
            allocations: [
              SplitAllocationInput(categoryId: foodCat, amountMinor: 150000),
              SplitAllocationInput(categoryId: householdCat, amountMinor: 0),
            ],
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'split_invalid_amount',
            ),
          ),
        );

        // Non-existent category.
        await expectLater(
          splitRepo.saveAllocations(
            transactionId: txId,
            allocations: [
              SplitAllocationInput(categoryId: 999999, amountMinor: 150000),
            ],
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'split_invalid_category',
            ),
          ),
        );

        // Non-existent transaction.
        await expectLater(
          splitRepo.saveAllocations(
            transactionId: 999999,
            allocations: [
              SplitAllocationInput(categoryId: foodCat, amountMinor: 1000),
            ],
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'transaction_not_found',
            ),
          ),
        );

        // Previous valid allocations remain intact after failed attempts.
        final preserved = await splitRepo.getAllocationsForTransaction(txId);
        expect(preserved.length, 2);
        expect(preserved[0].amountMinor, 100000);
        expect(preserved[1].amountMinor, 50000);
      },
    );

    test(
      'rejects splitting debt_repayment and debt_collection with split_unsupported_type',
      () async {
        final date = DateTime(2026, 5, 22);

        final debtOwedByMe = await debtRepo.createDebt(
          counterparty: 'Lender',
          principalMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: date,
          linkedAccountId: tryAccountA,
        );
        await debtRepo.recordPayment(
          debtId: debtOwedByMe,
          amountMinor: 50000,
          paymentDate: date,
          accountId: tryAccountA,
        );

        final debtOwedToMe = await debtRepo.createDebt(
          counterparty: 'Borrower',
          principalMinor: 40000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_to_me',
          createdDate: date,
          linkedAccountId: tryAccountA,
        );
        await debtRepo.recordPayment(
          debtId: debtOwedToMe,
          amountMinor: 40000,
          paymentDate: date,
          accountId: tryAccountA,
        );

        final txs = await txRepo.getTransactions();
        final repaymentTx = txs.firstWhere((t) => t.type == 'debt_repayment');
        final collectionTx = txs.firstWhere((t) => t.type == 'debt_collection');

        await expectLater(
          splitRepo.saveAllocations(
            transactionId: repaymentTx.id,
            allocations: [
              SplitAllocationInput(categoryId: foodCat, amountMinor: 50000),
            ],
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'split_unsupported_type',
            ),
          ),
        );

        await expectLater(
          splitRepo.saveAllocations(
            transactionId: collectionTx.id,
            allocations: [
              SplitAllocationInput(categoryId: foodCat, amountMinor: 40000),
            ],
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'split_unsupported_type',
            ),
          ),
        );
      },
    );

    test(
      'edit and clear allocations safely without corrupting parent tx or account balance',
      () async {
        final date = DateTime(2026, 5, 23);
        final txId = await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 150000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'Editable split',
        );

        await splitRepo.saveAllocations(
          transactionId: txId,
          allocations: [
            SplitAllocationInput(categoryId: foodCat, amountMinor: 70000),
            SplitAllocationInput(categoryId: householdCat, amountMinor: 40000),
            SplitAllocationInput(categoryId: cleaningCat, amountMinor: 25000),
            SplitAllocationInput(categoryId: personalCat, amountMinor: 15000),
          ],
        );

        // Edit allocations to two categories summing to 150,000.
        await splitRepo.saveAllocations(
          transactionId: txId,
          allocations: [
            SplitAllocationInput(categoryId: cleaningCat, amountMinor: 90000),
            SplitAllocationInput(categoryId: personalCat, amountMinor: 60000),
          ],
        );
        final edited = await splitRepo.getAllocationsForTransaction(txId);
        expect(edited.length, 2);
        expect(edited.map((a) => a.categoryId), [cleaningCat, personalCat]);
        expect(edited.map((a) => a.amountMinor), [90000, 60000]);

        // Clear allocations safely.
        final clearedCount = await splitRepo.clearAllocations(txId);
        expect(clearedCount, 2);
        expect(await splitRepo.getAllocationsForTransaction(txId), isEmpty);

        // Parent transaction and account balance remain completely untouched.
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryAccountA),
          1000000 - 150000,
        );
        final breakdownAfterClear = await reportService.getGroupBreakdowns(
          start: DateTime(2026, 5, 1),
          end: DateTime(2026, 5, 31, 23, 59, 59),
          currency: CurrencyCode.tryCurrency,
        );
        expect(breakdownAfterClear.length, 1);
        expect(breakdownAfterClear.first.category?.id, foodCat);
        expect(breakdownAfterClear.first.totalMinor, 150000);

        // Deleting parent cascades allocations cleanly.
        await splitRepo.saveAllocations(
          transactionId: txId,
          allocations: [
            SplitAllocationInput(categoryId: cleaningCat, amountMinor: 150000),
          ],
        );
        await txRepo.deleteTransaction(txId);
        final allAllocRows = await db.select(db.transactionAllocations).get();
        expect(allAllocRows, isEmpty);
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryAccountA),
          1000000,
        );
      },
    );

    test(
      'parent affects balance and PeriodSummary once; ReportService and BudgetRepository have exact split parity',
      () async {
        final date = DateTime(2026, 9, 10);

        // Budgets for every category + global TRY + USD.
        final foodBudgetId = await budgetRepo.createBudget(
          name: 'Food',
          categoryId: foodCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 200000,
        );
        final householdBudgetId = await budgetRepo.createBudget(
          name: 'Household',
          categoryId: householdCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 200000,
        );
        final cleaningBudgetId = await budgetRepo.createBudget(
          name: 'Cleaning',
          categoryId: cleaningCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 200000,
        );
        final personalBudgetId = await budgetRepo.createBudget(
          name: 'Personal',
          categoryId: personalCat,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 200000,
        );
        final globalTryBudgetId = await budgetRepo.createBudget(
          name: 'Global TRY',
          currency: CurrencyCode.tryCurrency,
          limitMinor: 500000,
        );
        final usdBudgetId = await budgetRepo.createBudget(
          name: 'USD Food',
          categoryId: foodCat,
          currency: CurrencyCode.usd,
          limitMinor: 10000,
        );

        // Split TRY 1,500 expense (parent category is Food).
        final splitTxId = await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 150000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'Market split',
        );
        await splitRepo.saveAllocations(
          transactionId: splitTxId,
          allocations: [
            SplitAllocationInput(categoryId: foodCat, amountMinor: 70000),
            SplitAllocationInput(categoryId: householdCat, amountMinor: 40000),
            SplitAllocationInput(categoryId: cleaningCat, amountMinor: 25000),
            SplitAllocationInput(categoryId: personalCat, amountMinor: 15000),
          ],
        );

        // Non-split TRY 300 Food expense.
        await txRepo.addExpense(
          accountId: tryAccountA,
          categoryId: foodCat,
          amountMinor: 30000,
          currency: CurrencyCode.tryCurrency,
          date: date,
          description: 'Bakery',
        );

        // Separate USD 50 Food expense (must stay isolated).
        await txRepo.addExpense(
          accountId: usdAccount,
          categoryId: foodCat,
          amountMinor: 5000,
          currency: CurrencyCode.usd,
          date: date,
          description: 'USD coffee',
        );

        // Account balance reflects parent transactions EXACTLY ONCE.
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryAccountA),
          1000000 - 150000 - 30000,
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(usdAccount),
          200000 - 5000,
        );

        // PeriodSummary counts each parent transaction EXACTLY ONCE.
        final summary = await reportService.getMonthlySummary(2026, 9);
        expect(summary.expense.tryMinor, 180000);
        expect(summary.expense.usdMinor, 5000);
        expect(summary.transactionCount, 3);

        // ReportService.getGroupBreakdowns attributes allocations with exact sum parity.
        final tryBreakdowns = await reportService.getGroupBreakdowns(
          start: DateTime(2026, 9, 1),
          end: DateTime(2026, 9, 30, 23, 59, 59, 999),
          currency: CurrencyCode.tryCurrency,
        );
        final byCat = {for (final b in tryBreakdowns) b.category?.id: b};
        expect(
          byCat[foodCat]?.totalMinor,
          100000,
        ); // 70,000 split + 30,000 plain
        expect(byCat[householdCat]?.totalMinor, 40000);
        expect(byCat[cleaningCat]?.totalMinor, 25000);
        expect(byCat[personalCat]?.totalMinor, 15000);

        final breakdownSum = tryBreakdowns.fold<int>(
          0,
          (sum, b) => sum + b.totalMinor,
        );
        expect(breakdownSum, summary.expense.tryMinor);
        final shareSum = tryBreakdowns.fold<double>(
          0,
          (sum, b) => sum + b.share,
        );
        expect(shareSum, closeTo(1.0, 1e-9));

        // BudgetRepository attributes allocations with zero double counting.
        final statuses = await budgetRepo.getBudgetStatusesForMonth(2026, 9);
        int spentOf(int id) =>
            statuses.firstWhere((s) => s.budget.id == id).spentMinor;

        expect(spentOf(foodBudgetId), 100000);
        expect(spentOf(householdBudgetId), 40000);
        expect(spentOf(cleaningBudgetId), 25000);
        expect(spentOf(personalBudgetId), 15000);
        expect(spentOf(globalTryBudgetId), 180000);
        expect(spentOf(usdBudgetId), 5000);

        final catBudgetSum =
            spentOf(foodBudgetId) +
            spentOf(householdBudgetId) +
            spentOf(cleaningBudgetId) +
            spentOf(personalBudgetId);
        expect(catBudgetSum, summary.expense.tryMinor);
      },
    );
  });
}
