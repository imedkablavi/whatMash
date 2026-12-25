import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/export/review_exporter.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/budget_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/savings_repository.dart';
import 'package:whatmash/data/repositories/split_transaction_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/todo_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/insights_service.dart';
import 'package:whatmash/services/monthly_review_service.dart';
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('InsightsService — Offline Deterministic Engine', () {
    late AppDatabase db;
    late BankAccountRepository bankRepo;
    late TransactionRepository txRepo;
    late SplitTransactionRepository splitRepo;
    late BudgetRepository budgetRepo;
    late DebtRepository debtRepo;
    late RecurringRepository recurringRepo;
    late SubscriptionRepository subRepo;
    late SavingsRepository savingsRepo;
    late InsightsService insightsService;

    late int tryAccId;
    late int usdAccId;
    late int catFoodId;
    late int catHomeId;
    late int catBillsId;
    late int catShoppingId;
    late int catSalaryId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      bankRepo = BankAccountRepository(db);
      txRepo = TransactionRepository(db);
      splitRepo = SplitTransactionRepository(db);
      budgetRepo = BudgetRepository(db);
      debtRepo = DebtRepository(db);
      recurringRepo = RecurringRepository(db);
      subRepo = SubscriptionRepository(db);
      savingsRepo = SavingsRepository(db);
      insightsService = InsightsService(db);

      final bankId = await bankRepo.createBank(name: 'Ziraat Bankası');
      tryAccId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'TRY Ana',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 5000000,
      );
      usdAccId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'USD Birikim',
        currency: CurrencyCode.usd,
        openingBalanceMinor: 100000,
      );

      final categories = await db.select(db.categories).get();
      catFoodId = categories.firstWhere((c) => c.nameTr == 'Yemek').id;
      catHomeId = categories.firstWhere((c) => c.nameTr == 'Ev / Hane').id;
      catBillsId = categories.firstWhere((c) => c.nameTr == 'Faturalar').id;
      catShoppingId = categories.firstWhere((c) => c.nameTr == 'Alışveriş').id;
      catSalaryId = categories.firstWhere((c) => c.nameTr == 'Maaş').id;
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'MoM expense increase >= 15% cites exact baseline and supporting transaction IDs',
      () async {
        final prevTx1 = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 4, 10),
          categoryId: catFoodId,
          description: 'April Groceries 1',
        );
        final prevTx2 = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 4, 20),
          categoryId: catFoodId,
          description: 'April Groceries 2',
        );
        final currTx1 = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 150000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 5),
          categoryId: catFoodId,
          description: 'May Groceries 1',
        );
        final currTx2 = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 18),
          categoryId: catFoodId,
          description: 'May Groceries 2',
        );

        // Transfers and debt repayments must NEVER distort ordinary expense MoM.
        final secondTryAccId = await bankRepo.createAccount(
          bankId: (await bankRepo.getAccountById(tryAccId))!.bankId,
          name: 'TRY Secondary',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 0,
        );
        await txRepo.addTransfer(
          sourceAccountId: tryAccId,
          destinationAccountId: secondTryAccId,
          sourceAmountMinor: 900000,
          destinationAmountMinor: 900000,
          date: DateTime(2026, 5, 12),
          description: 'Internal transfer',
        );

        final insights = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 31),
          currency: CurrencyCode.tryCurrency,
        );

        final mom = insights.singleWhere((i) => i.kind == 'expense_mom_change');
        expect(mom.currency, CurrencyCode.tryCurrency);
        expect(
          mom.severity,
          InsightSeverity.warning,
        ); // +25% (between 15% and 35%)
        expect(mom.baselineStart, DateTime(2026, 4, 1));
        expect(mom.baselineEnd, DateTime(2026, 4, 30, 23, 59, 59, 999));
        expect(mom.periodStart, DateTime(2026, 5, 1));
        expect(mom.calculationDetail, contains('currMinor=250000'));
        expect(mom.calculationDetail, contains('prevMinor=200000'));
        expect(mom.calculationDetail, contains('25.00%'));
        expect(
          mom.supportingTransactionIds,
          equals(([prevTx1, prevTx2, currTx1, currTx2]..sort())),
        );
      },
    );

    test(
      'Income MoM comparison and recurring salary pattern detection',
      () async {
        final salFeb = await txRepo.addIncome(
          accountId: tryAccId,
          amountMinor: 3000000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 2, 1),
          categoryId: catSalaryId,
          description: 'ACME Maaş',
        );
        final salMar = await txRepo.addIncome(
          accountId: tryAccId,
          amountMinor: 3050000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 1),
          categoryId: catSalaryId,
          description: 'ACME Maaş',
        );
        final salApr = await txRepo.addIncome(
          accountId: tryAccId,
          amountMinor: 3000000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 4, 1),
          categoryId: catSalaryId,
          description: 'ACME Maaş',
        );
        final salMay = await txRepo.addIncome(
          accountId: tryAccId,
          amountMinor: 3000000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 1),
          categoryId: catSalaryId,
          description: 'ACME Maaş',
        );
        // Extra bonus in May triggers income MoM increase >= 15%.
        final bonusMay = await txRepo.addIncome(
          accountId: tryAccId,
          amountMinor: 1000000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 15),
          categoryId: catSalaryId,
          description: 'Performans Primi',
        );

        final insights = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 31),
          currency: CurrencyCode.tryCurrency,
        );

        final momIncome = insights.singleWhere(
          (i) => i.kind == 'income_mom_change',
        );
        expect(momIncome.severity, InsightSeverity.positive);
        expect(momIncome.calculationDetail, contains('currMinor=4000000'));
        expect(momIncome.calculationDetail, contains('prevMinor=3000000'));
        expect(
          momIncome.supportingTransactionIds,
          equals(([salApr, salMay, bonusMay]..sort())),
        );

        final pattern = insights.singleWhere(
          (i) => i.kind == 'recurring_income_pattern',
        );
        expect(pattern.confidence, InsightConfidence.high);
        expect(pattern.titleTr, contains('ACME Maaş'));
        expect(pattern.calculationDetail, contains('distinctMonths=4'));
        expect(
          pattern.supportingTransactionIds,
          equals(([salFeb, salMar, salApr, salMay]..sort())),
        );
      },
    );

    test(
      'Split-aware top spending categories use child allocations, not parent category',
      () async {
        // Parent category is "Alışveriş" (catShoppingId), split into Food (700) + Bills (300).
        final splitTxId = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 10),
          categoryId: catShoppingId,
          description: 'Hypermarket Split',
        );
        await splitRepo.saveAllocations(
          transactionId: splitTxId,
          allocations: [
            SplitAllocationInput(categoryId: catFoodId, amountMinor: 70000),
            SplitAllocationInput(categoryId: catBillsId, amountMinor: 30000),
          ],
        );

        final insights = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 31),
          currency: CurrencyCode.tryCurrency,
        );

        final topCats = insights.singleWhere(
          (i) => i.kind == 'top_spending_categories',
        );
        expect(topCats.calculationDetail, contains('splitTxCount=1'));
        expect(
          topCats.calculationDetail,
          contains('cat=$catFoodId:70000/100000'),
        );
        expect(
          topCats.calculationDetail,
          contains('cat=$catBillsId:30000/100000'),
        );
        expect(
          topCats.calculationDetail,
          isNot(contains('cat=$catShoppingId:')),
        );
        expect(
          topCats.supportingEntityIds,
          containsAll([catFoodId, catBillsId]),
        );
        expect(topCats.supportingEntityIds, isNot(contains(catShoppingId)));
        expect(topCats.supportingTransactionIds, [splitTxId]);
      },
    );

    test(
      'Subscription insight is strictly factual and never claims unused/waste',
      () async {
        final sub1Id = await subRepo.createSubscription(
          name: 'Cloud Backup',
          amountMinor: 20000,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 1, 5),
          nextBillingDate: DateTime(2026, 6, 5),
          accountId: tryAccId,
        );
        final sub2Id = await subRepo.createSubscription(
          name: 'Streaming Pro',
          amountMinor: 120000,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'annual',
          startDate: DateTime(2026, 1, 10),
          nextBillingDate: DateTime(2027, 1, 10),
          accountId: tryAccId,
        );

        // Record paid period for previous and current month to trigger trend copy.
        await db
            .into(db.subscriptionBillingPeriods)
            .insert(
              SubscriptionBillingPeriodsCompanion.insert(
                subscriptionId: sub1Id,
                periodStart: DateTime(2026, 4, 1),
                periodEnd: DateTime(2026, 4, 30),
                dueDate: DateTime(2026, 4, 5),
                paidAt: Value(DateTime(2026, 4, 5)),
                amountMinor: 20000,
                currency: 'TRY',
                status: const Value('paid'),
                idempotencyKey: 'sub1-2026-04',
              ),
            );
        await db
            .into(db.subscriptionBillingPeriods)
            .insert(
              SubscriptionBillingPeriodsCompanion.insert(
                subscriptionId: sub1Id,
                periodStart: DateTime(2026, 5, 1),
                periodEnd: DateTime(2026, 5, 31),
                dueDate: DateTime(2026, 5, 5),
                paidAt: Value(DateTime(2026, 5, 5)),
                amountMinor: 26000,
                currency: 'TRY',
                status: const Value('paid'),
                idempotencyKey: 'sub1-2026-05',
              ),
            );

        final insights = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 20),
          currency: CurrencyCode.tryCurrency,
        );

        final subInsight = insights.singleWhere(
          (i) => i.kind == 'subscription_commitments',
        );
        expect(
          subInsight.supportingEntityIds,
          equals(([sub1Id, sub2Id]..sort())),
        );
        // 20000 + (120000 / 12) = 30000 monthly equivalent.
        expect(
          subInsight.calculationDetail,
          contains('monthlyEquivalentMinor=30000'),
        );

        final claimedCopy = [
          subInsight.titleAr,
          subInsight.summaryAr,
          subInsight.titleTr,
          subInsight.summaryTr,
        ].join(' ').toLowerCase();

        for (final forbidden in [
          'unused',
          'waste',
          'cancel it',
          'غير مستخدم',
          'غير مستعمل',
          'هدر',
          'مهدر',
          'kullanılmayan',
          'kullanılmıyor',
          'israf',
          'boşa',
        ]) {
          expect(
            claimedCopy,
            isNot(contains(forbidden)),
            reason: 'Subscription insight copy must never contain "$forbidden"',
          );
        }
        // Coverage note honestly states usage is not measured.
        expect(subInsight.coverageNoteAr, contains('ولا يقيس'));
        expect(subInsight.coverageNoteTr, contains('ölçmez'));
      },
    );

    test(
      'Unusual expense outlier requires >= 5 prior expenses and flags spike with exact tx ID',
      () async {
        // With only 4 prior expenses, NO outlier should be emitted.
        for (var i = 1; i <= 4; i++) {
          await txRepo.addExpense(
            accountId: tryAccId,
            amountMinor: 10000,
            currency: CurrencyCode.tryCurrency,
            date: DateTime(2026, 4, i * 3),
            categoryId: catFoodId,
            description: 'Regular $i',
          );
        }
        final spikeId = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 150000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 10),
          categoryId: catFoodId,
          description: 'Unexpected Repair',
        );

        var insights = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 31),
          currency: CurrencyCode.tryCurrency,
        );
        expect(insights.where((i) => i.kind == 'expense_outlier'), isEmpty);

        // Add a 5th prior expense so priorCount == 5.
        await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 10500,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 4, 25),
          categoryId: catFoodId,
          description: 'Regular 5',
        );

        insights = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 31),
          currency: CurrencyCode.tryCurrency,
        );
        final outlier = insights.singleWhere(
          (i) => i.kind == 'expense_outlier',
        );
        expect(outlier.supportingTransactionIds, [spikeId]);
        expect(outlier.severity, InsightSeverity.alert);
        expect(outlier.calculationDetail, contains('txId=$spikeId'));
        expect(outlier.calculationDetail, contains('n=5'));
      },
    );

    test(
      'Budget warning and overrun insights reflect split-aware spending',
      () async {
        final warnBudgetId = await budgetRepo.createBudget(
          name: 'Food Budget',
          categoryId: catFoodId,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 100000,
          warningThresholdPercent: 80,
        );
        final overBudgetId = await budgetRepo.createBudget(
          name: 'Home Budget',
          categoryId: catHomeId,
          currency: CurrencyCode.tryCurrency,
          limitMinor: 50000,
          warningThresholdPercent: 80,
        );

        // 85% of Food budget via split + 120% of Home budget.
        final splitTx = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 145000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 11),
          categoryId: catShoppingId,
          description: 'Split Market',
        );
        await splitRepo.saveAllocations(
          transactionId: splitTx,
          allocations: [
            SplitAllocationInput(categoryId: catFoodId, amountMinor: 85000),
            SplitAllocationInput(categoryId: catHomeId, amountMinor: 60000),
          ],
        );

        final insights = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 25),
          currency: CurrencyCode.tryCurrency,
        );

        final warn = insights.singleWhere((i) => i.kind == 'budget_warning');
        expect(warn.supportingEntityIds, [warnBudgetId]);
        expect(warn.supportingTransactionIds, [splitTx]);
        expect(warn.severity, InsightSeverity.warning);
        expect(warn.calculationDetail, contains('spentMinor=85000'));

        final over = insights.singleWhere((i) => i.kind == 'budget_overrun');
        expect(over.supportingEntityIds, [overBudgetId]);
        expect(over.supportingTransactionIds, [splitTx]);
        expect(over.severity, InsightSeverity.alert);
        expect(over.calculationDetail, contains('spentMinor=60000'));
      },
    );

    test(
      'Upcoming obligations captures installment, recurring expense, and subscription within 14 days',
      () async {
        final refDate = DateTime(2026, 5, 10);

        // Debt installment due in 5 days (included) & 30 days (excluded).
        await debtRepo.createDebt(
          counterparty: 'Kredi Kartı',
          principalMinor: 200000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 4, 1),
          customInstallments: [
            InstallmentInput(
              installmentNumber: 1,
              amountMinor: 100000,
              dueDate: DateTime(2026, 5, 15),
            ),
            InstallmentInput(
              installmentNumber: 2,
              amountMinor: 100000,
              dueDate: DateTime(2026, 6, 15),
            ),
          ],
        );

        // Recurring expense due in 10 days (included).
        await recurringRepo.createExpenseRule(
          name: 'Kira',
          amountMinor: 1500000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: tryAccId,
          startDate: DateTime(2026, 4, 20),
          nextScheduledDate: DateTime(2026, 5, 20),
        );

        // Subscription due in 14 days (included) & one due in 20 days (excluded).
        await subRepo.createSubscription(
          name: 'Fiber Internet',
          amountMinor: 45000,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 1, 24),
          nextBillingDate: DateTime(2026, 5, 24),
          accountId: tryAccId,
        );
        await subRepo.createSubscription(
          name: 'Far Away Sub',
          amountMinor: 99999,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 1, 30),
          nextBillingDate: DateTime(2026, 5, 30),
          accountId: tryAccId,
        );

        final insights = await insightsService.generateInsights(
          referenceDate: refDate,
          currency: CurrencyCode.tryCurrency,
        );

        final upcoming = insights.singleWhere(
          (i) => i.kind == 'upcoming_obligations',
        );
        expect(
          upcoming.calculationDetail,
          contains('debtInstallmentsMinor=100000'),
        );
        expect(
          upcoming.calculationDetail,
          contains('recurringExpenseMinor=1500000'),
        );
        expect(
          upcoming.calculationDetail,
          contains('subscriptionsMinor=45000'),
        );
        expect(upcoming.calculationDetail, contains('totalMinor=1645000'));
        expect(upcoming.summaryTr, contains('1 borç taksiti'));
        expect(upcoming.summaryTr, contains('1 düzenli gider'));
        expect(upcoming.summaryTr, contains('1 abonelik'));
      },
    );

    test(
      'Sparse data handling on empty DB and strict TRY/USD currency separation',
      () async {
        final emptyInsights = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 15),
        );
        expect(emptyInsights, isNotEmpty);
        expect(
          emptyInsights
              .singleWhere((i) => i.kind == 'insufficient_history')
              .confidence,
          InsightConfidence.insufficientData,
        );

        // Now add distinct TRY and USD transactions to verify zero mixing.
        final tryPrev = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 4, 10),
          categoryId: catFoodId,
        );
        final tryCurr = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 200000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 10),
          categoryId: catFoodId,
        );
        final usdPrev = await txRepo.addExpense(
          accountId: usdAccId,
          amountMinor: 10000,
          currency: CurrencyCode.usd,
          date: DateTime(2026, 4, 10),
          categoryId: catBillsId,
        );
        final usdCurr = await txRepo.addExpense(
          accountId: usdAccId,
          amountMinor: 5000,
          currency: CurrencyCode.usd,
          date: DateTime(2026, 5, 10),
          categoryId: catBillsId,
        );

        final mixed = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 31),
        );
        final tryMom = mixed.singleWhere(
          (i) =>
              i.kind == 'expense_mom_change' &&
              i.currency == CurrencyCode.tryCurrency,
        );
        final usdMom = mixed.singleWhere(
          (i) =>
              i.kind == 'expense_mom_change' && i.currency == CurrencyCode.usd,
        );

        expect(tryMom.calculationDetail, contains('currMinor=200000'));
        expect(tryMom.calculationDetail, contains('prevMinor=100000'));
        expect(
          tryMom.supportingTransactionIds,
          equals(([tryPrev, tryCurr]..sort())),
        );

        expect(usdMom.calculationDetail, contains('currMinor=5000'));
        expect(usdMom.calculationDetail, contains('prevMinor=10000'));
        expect(
          usdMom.supportingTransactionIds,
          equals(([usdPrev, usdCurr]..sort())),
        );

        // Savings goal progress check (bonus coverage).
        final goalId = await savingsRepo.createGoal(
          name: 'USD Reserve',
          targetAmountMinor: 50000,
          currency: CurrencyCode.usd,
        );
        await savingsRepo.addContribution(
          goalId: goalId,
          amountMinor: 12500,
          date: DateTime(2026, 5, 12),
        );
        final withSavings = await insightsService.generateInsights(
          referenceDate: DateTime(2026, 5, 31),
          currency: CurrencyCode.usd,
        );
        final savInsight = withSavings.singleWhere(
          (i) => i.kind == 'savings_goal_progress',
        );
        expect(savInsight.calculationDetail, contains('totalSavedMinor=12500'));
        expect(
          savInsight.calculationDetail,
          contains('totalTargetMinor=50000'),
        );
      },
    );
  });

  group('MonthlyReviewService & ReviewExporter', () {
    late AppDatabase db;
    late BankAccountRepository bankRepo;
    late TransactionRepository txRepo;
    late SplitTransactionRepository splitRepo;
    late BudgetRepository budgetRepo;
    late DebtRepository debtRepo;
    late SubscriptionRepository subRepo;
    late RecurringRepository recurringRepo;
    late SavingsRepository savingsRepo;
    late TodoRepository todoRepo;
    late MonthlyReviewService reviewService;
    const exporter = ReviewExporter();

    late int tryAccId;
    late int usdAccId;
    late int catFoodId;
    late int catHomeId;
    late int catShoppingId;
    late int catSalaryId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      bankRepo = BankAccountRepository(db);
      txRepo = TransactionRepository(db);
      splitRepo = SplitTransactionRepository(db);
      budgetRepo = BudgetRepository(db);
      debtRepo = DebtRepository(db);
      subRepo = SubscriptionRepository(db);
      recurringRepo = RecurringRepository(db);
      savingsRepo = SavingsRepository(db);
      todoRepo = TodoRepository(db);
      reviewService = MonthlyReviewService(db);

      final bankId = await bankRepo.createBank(name: 'Yapı Kredi');
      tryAccId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'TL Vadesiz',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 1000000,
      );
      usdAccId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'USD Hesap',
        currency: CurrencyCode.usd,
        openingBalanceMinor: 200000,
      );

      final categories = await db.select(db.categories).get();
      catFoodId = categories.firstWhere((c) => c.nameTr == 'Yemek').id;
      catHomeId = categories.firstWhere((c) => c.nameTr == 'Ev / Hane').id;
      catShoppingId = categories.firstWhere((c) => c.nameTr == 'Alışveriş').id;
      catSalaryId = categories.firstWhere((c) => c.nameTr == 'Maaş').id;
    });

    tearDown(() async {
      await db.close();
    });

    Future<void> seedRichMonth() async {
      // Previous month (April 2026) baseline.
      await txRepo.addIncome(
        accountId: tryAccId,
        amountMinor: 1000000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 4, 2),
        categoryId: catSalaryId,
        description: 'Nisan Maaş',
      );
      await txRepo.addExpense(
        accountId: tryAccId,
        amountMinor: 300000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 4, 15),
        categoryId: catFoodId,
        description: 'Nisan Market',
      );

      // Current month (May 2026).
      await txRepo.addIncome(
        accountId: tryAccId,
        amountMinor: 1200000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 5, 2),
        categoryId: catSalaryId,
        description: 'Mayıs Maaş',
      );
      await txRepo.addIncome(
        accountId: usdAccId,
        amountMinor: 50000,
        currency: CurrencyCode.usd,
        date: DateTime(2026, 5, 5),
        categoryId: catSalaryId,
        description: 'USD Freelance',
      );
      // Split expense in TRY (parent = Shopping, children = Food 2500 + Home 1500).
      final splitTxId = await txRepo.addExpense(
        accountId: tryAccId,
        amountMinor: 400000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 5, 10),
        categoryId: catShoppingId,
        description: 'Migros "Büyük", Alışveriş',
      );
      await splitRepo.saveAllocations(
        transactionId: splitTxId,
        allocations: [
          SplitAllocationInput(categoryId: catFoodId, amountMinor: 250000),
          SplitAllocationInput(categoryId: catHomeId, amountMinor: 150000),
        ],
      );
      await txRepo.addExpense(
        accountId: usdAccId,
        amountMinor: 10000,
        currency: CurrencyCode.usd,
        date: DateTime(2026, 5, 12),
        categoryId: catHomeId,
        description: 'Cloud Hosting',
      );

      // Subscriptions.
      final subTryId = await subRepo.createSubscription(
        name: 'Music Plus',
        amountMinor: 10000,
        currency: CurrencyCode.tryCurrency,
        billingFrequency: 'monthly',
        startDate: DateTime(2026, 1, 1),
        nextBillingDate: DateTime(2026, 6, 1),
        accountId: tryAccId,
      );
      await db
          .into(db.subscriptionBillingPeriods)
          .insert(
            SubscriptionBillingPeriodsCompanion.insert(
              subscriptionId: subTryId,
              periodStart: DateTime(2026, 5, 1),
              periodEnd: DateTime(2026, 5, 31),
              dueDate: DateTime(2026, 5, 1),
              paidAt: Value(DateTime(2026, 5, 1)),
              amountMinor: 10000,
              currency: 'TRY',
              status: const Value('paid'),
              idempotencyKey: 'subtry-2026-05',
            ),
          );
      await subRepo.createSubscription(
        name: 'Dev Tool',
        amountMinor: 12000,
        currency: CurrencyCode.usd,
        billingFrequency: 'annual',
        startDate: DateTime(2026, 1, 1),
        nextBillingDate: DateTime(2027, 1, 1),
        accountId: usdAccId,
      );

      // Debt & repayment.
      final debtId = await debtRepo.createDebt(
        counterparty: 'Ahmet',
        principalMinor: 500000,
        currency: CurrencyCode.tryCurrency,
        direction: 'owed_by_me',
        createdDate: DateTime(2026, 4, 1),
        dueDate: DateTime(2026, 7, 1),
      );
      await debtRepo.recordPayment(
        debtId: debtId,
        amountMinor: 100000,
        paymentDate: DateTime(2026, 5, 8),
        accountId: tryAccId,
      );

      // Budget (quoted + comma name for CSV escaping test).
      await budgetRepo.createBudget(
        name: 'Yemek, "Aile" Bütçesi',
        categoryId: catFoodId,
        currency: CurrencyCode.tryCurrency,
        limitMinor: 200000,
      );

      // Savings.
      final goalId = await savingsRepo.createGoal(
        name: 'Tatil Fonu',
        targetAmountMinor: 500000,
        currency: CurrencyCode.tryCurrency,
      );
      await savingsRepo.addContribution(
        goalId: goalId,
        amountMinor: 75000,
        date: DateTime(2026, 5, 14),
      );

      // Recurring rules.
      await recurringRepo.createIncomeRule(
        name: 'Aylık Maaş',
        amountMinor: 1200000,
        currency: CurrencyCode.tryCurrency,
        frequency: 'monthly',
        accountId: tryAccId,
        startDate: DateTime(2026, 1, 2),
      );
      await recurringRepo.createExpenseRule(
        name: 'İnternet',
        amountMinor: 40000,
        currency: CurrencyCode.tryCurrency,
        frequency: 'monthly',
        accountId: tryAccId,
        startDate: DateTime(2026, 1, 15),
      );

      // Todo tasks.
      final task1 = await todoRepo.createTask(
        title: 'Faturaları öde',
        dueDate: DateTime(2026, 5, 20),
      );
      await todoRepo.completeTask(task1);
      await todoRepo.createTask(
        title: 'Vergi kontrolü',
        dueDate: DateTime(2026, 5, 5), // overdue relative to end of May
      );
    }

    test(
      'Generates accurate review across all modules with TRY/USD separation and split awareness',
      () async {
        await seedRichMonth();

        final review = await reviewService.generateReview(2026, 5);
        expect(review.year, 2026);
        expect(review.month, 5);
        expect(review.isOutdated, isFalse);

        // Income / Expense / Net strictly separated.
        expect(review.summary.income.tryMinor, 1200000);
        expect(review.summary.income.usdMinor, 50000);
        expect(review.summary.expense.tryMinor, 400000);
        expect(review.summary.expense.usdMinor, 10000);
        expect(review.summary.net.tryMinor, 800000);
        expect(review.summary.net.usdMinor, 40000);

        // MoM deltas.
        expect(review.incomeDelta.tryMinor, 200000); // 12000 - 10000
        expect(review.incomeDelta.usdMinor, 50000);
        expect(review.expenseDelta.tryMinor, 100000); // 4000 - 3000
        expect(review.expenseDelta.usdMinor, 10000);

        // Subscriptions.
        expect(review.activeSubscriptionsCount, 2);
        expect(review.subscriptionsPaid.tryMinor, 10000);
        expect(review.subscriptionsPaid.usdMinor, 0);
        expect(review.subscriptionsMonthlyCommitment.tryMinor, 10000);
        expect(
          review.subscriptionsMonthlyCommitment.usdMinor,
          1000,
        ); // 12000/12

        // Debt report.
        expect(review.debtReport.outstandingOwedByMe.tryMinor, 400000);
        expect(review.debtReport.periodRepayments.tryMinor, 100000);

        // Budgets (split-aware: 250000 spent vs 200000 limit => over budget).
        expect(review.budgetRows, hasLength(1));
        final foodRow = review.budgetRows.single;
        expect(foodRow.spentMinor, 250000);
        expect(foodRow.isOverBudget, isTrue);

        // Savings.
        expect(review.savingsGoalsCount, 1);
        expect(review.savingsCompletedCount, 0);
        expect(review.savingsContributions.tryMinor, 75000);
        expect(review.savingsContributions.usdMinor, 0);

        // Split-aware category distributions (no Shopping parent row!).
        expect(
          review.categoryBreakdownsTry.map((g) => g.category?.id).toList(),
          [catFoodId, catHomeId],
        );
        expect(review.categoryBreakdownsTry[0].totalMinor, 250000);
        expect(review.categoryBreakdownsTry[1].totalMinor, 150000);
        expect(review.categoryBreakdownsUsd, hasLength(1));
        expect(review.categoryBreakdownsUsd[0].category?.id, catHomeId);
        expect(review.categoryBreakdownsUsd[0].totalMinor, 10000);

        // Recurring counts & Todo summary.
        expect(review.recurringIncomeCount, 1);
        expect(review.recurringExpenseCount, 1);
        expect(review.todoTotal, 2);
        expect(review.todoCompleted, 1);
        expect(review.todoOverdue, 1);
      },
    );

    test(
      'Staleness invalidation flips isOutdated to true after adding or editing a transaction',
      () async {
        await seedRichMonth();

        final initial = await reviewService.generateReview(2026, 5);
        expect(initial.isOutdated, isFalse);

        final cachedFresh = await reviewService.getStoredSnapshot(2026, 5);
        expect(cachedFresh, isNotNull);
        expect(cachedFresh!.isOutdated, isFalse);

        // 1. Add a transaction -> cached snapshot MUST become outdated.
        final extraTxId = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 5000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 22),
          categoryId: catFoodId,
          description: 'Kahve',
        );
        final cachedAfterAdd = await reviewService.getStoredSnapshot(2026, 5);
        expect(cachedAfterAdd, isNotNull);
        expect(cachedAfterAdd!.isOutdated, isTrue);

        // Regenerate -> fresh again.
        final refreshed = await reviewService.generateReview(2026, 5);
        expect(refreshed.isOutdated, isFalse);
        expect(refreshed.summary.expense.tryMinor, 405000);

        // 2. Edit a transaction -> cached snapshot MUST become outdated.
        await txRepo.updateTransaction(id: extraTxId, amountMinor: 7500);
        final cachedAfterEdit = await reviewService.getStoredSnapshot(2026, 5);
        expect(cachedAfterEdit, isNotNull);
        expect(cachedAfterEdit!.isOutdated, isTrue);
      },
    );

    test(
      'Read-only guarantee: generating and refreshing review never mutates financial tables',
      () async {
        await seedRichMonth();

        Future<Map<String, dynamic>> captureState() async {
          final txs = await db.select(db.transactions).get();
          final transfers = await db.select(db.transfers).get();
          final allocs = await db.select(db.transactionAllocations).get();
          final debts = await db.select(db.debts).get();
          final payments = await db.select(db.debtPayments).get();
          final budgets = await db.select(db.budgets).get();
          final goals = await db.select(db.savingsGoals).get();
          final contribs = await db.select(db.savingsContributions).get();
          final subs = await db.select(db.subscriptions).get();
          final todos = await db.select(db.todoTasks).get();
          final balTry = await bankRepo.computeAccountBalanceMinor(tryAccId);
          final balUsd = await bankRepo.computeAccountBalanceMinor(usdAccId);

          return {
            'txCount': txs.length,
            'txSum': txs.fold<int>(0, (s, t) => s + t.amountMinor),
            'transferCount': transfers.length,
            'allocCount': allocs.length,
            'debtCount': debts.length,
            'paymentCount': payments.length,
            'budgetCount': budgets.length,
            'goalCount': goals.length,
            'contribCount': contribs.length,
            'subCount': subs.length,
            'todoCount': todos.length,
            'balTry': balTry,
            'balUsd': balUsd,
          };
        }

        final before = await captureState();
        await reviewService.generateReview(2026, 5);
        await reviewService.getStoredSnapshot(2026, 5);
        await reviewService.generateReview(2026, 5, saveSnapshot: false);
        await reviewService.generateReview(2026, 5, saveSnapshot: true);
        final after = await captureState();

        expect(after, equals(before));
      },
    );

    test(
      'ReviewExporter.exportCsv emits UTF-8 BOM, preserves Arabic & Turkish, escapes commas/quotes',
      () async {
        await seedRichMonth();
        final review = await reviewService.generateReview(2026, 5);

        final csv = exporter.exportCsv(review);
        expect(csv.startsWith('\uFEFF'), isTrue);
        // Arabic & Turkish category names preserved.
        expect(csv, contains('الطعام'));
        expect(csv, contains('المنزل'));
        expect(csv, contains('Yemek'));
        expect(csv, contains('Ev / Hane'));
        // Quotes and commas properly RFC-4180 escaped.
        expect(csv, contains('"Yemek, ""Aile"" Bütçesi"'));
        // Strict TRY & USD values present.
        expect(csv, contains('12000.00,500.00'));
        expect(csv, contains('4000.00,100.00'));
        // Confirm UTF-8 round-trip preserves BOM bytes EF BB BF.
        final utf8Bytes = utf8.encode(csv);
        expect(utf8Bytes.sublist(0, 3), equals([0xEF, 0xBB, 0xBF]));
      },
    );

    test(
      'ReviewExporter.exportXlsx produces valid OOXML zip with all 5 sheets',
      () async {
        await seedRichMonth();
        final review = await reviewService.generateReview(2026, 5);

        final xlsxBytes = exporter.exportXlsx(review);
        expect(xlsxBytes.length, greaterThan(500));

        final archive = ZipDecoder().decodeBytes(xlsxBytes);
        final entryNames = archive.files.map((f) => f.name).toSet();

        expect(
          entryNames,
          containsAll([
            '[Content_Types].xml',
            '_rels/.rels',
            'xl/workbook.xml',
            'xl/_rels/workbook.xml.rels',
            'xl/styles.xml',
            'xl/worksheets/sheet1.xml',
            'xl/worksheets/sheet2.xml',
            'xl/worksheets/sheet3.xml',
            'xl/worksheets/sheet4.xml',
            'xl/worksheets/sheet5.xml',
          ]),
        );

        // Every XML file must parse cleanly.
        for (final file in archive.files) {
          final content = utf8.decode(file.content as List<int>);
          expect(
            () => XmlDocument.parse(content),
            returnsNormally,
            reason: '${file.name} must be well-formed XML',
          );
        }

        // sheet2.xml (Categories) must preserve full UTF-8 Arabic & Turkish text.
        final sheet2 = utf8.decode(
          archive.findFile('xl/worksheets/sheet2.xml')!.content as List<int>,
        );
        expect(sheet2, contains('الطعام'));
        expect(sheet2, contains('Ev / Hane'));
      },
    );

    test(
      'ReviewExporter.exportPdf produces valid PDF 1.4 structure with xref/startxref/%%EOF',
      () async {
        await seedRichMonth();
        final review = await reviewService.generateReview(2026, 5);

        final pdfBytes = exporter.exportPdf(review);
        expect(pdfBytes.length, greaterThan(800));

        final ascii = latin1.decode(pdfBytes);
        expect(ascii.startsWith('%PDF-1.4\n'), isTrue);
        expect(ascii, contains('\nxref\n'));
        expect(ascii, contains('\nstartxref\n'));
        expect(ascii.trimRight().endsWith('%%EOF'), isTrue);
        expect(ascii, contains('/Type /Catalog'));
        expect(ascii, contains('/Type /Page'));
        expect(ascii, contains('WhatMash Monthly Review'));

        // Also ensure writing to disk works cleanly (smoke sanity).
        final tempDir = await Directory.systemTemp.createTemp('wm_pdf_test_');
        try {
          final f = File('${tempDir.path}/review.pdf');
          await f.writeAsBytes(pdfBytes, flush: true);
          expect(await f.length(), pdfBytes.length);
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );
  });
}
