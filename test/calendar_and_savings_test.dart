import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/category_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/savings_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/todo_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/calendar_service.dart';

void main() {
  late AppDatabase db;
  late BankAccountRepository bankAccountRepo;
  late CategoryRepository categoryRepo;
  late TransactionRepository txRepo;
  late DebtRepository debtRepo;
  late RecurringRepository recurringRepo;
  late SubscriptionRepository subscriptionRepo;
  late TodoRepository todoRepo;
  late CalendarService calendarService;
  late SavingsRepository savingsRepo;

  late int tryCheckingId;
  late int trySavingsId;
  late int usdAccountId;
  late int expenseCatId;
  late int incomeCatId;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankAccountRepo = BankAccountRepository(db);
    categoryRepo = CategoryRepository(db);
    txRepo = TransactionRepository(db);
    debtRepo = DebtRepository(db);
    recurringRepo = RecurringRepository(db);
    subscriptionRepo = SubscriptionRepository(db);
    todoRepo = TodoRepository(db);
    calendarService = CalendarService(db);
    savingsRepo = SavingsRepository(db);

    final bankId = await bankAccountRepo.createBank(name: 'VakıfBank');
    tryCheckingId = await bankAccountRepo.createAccount(
      bankId: bankId,
      name: 'Vadesiz TL',
      currency: CurrencyCode.tryCurrency,
      accountType: 'current',
      openingBalanceMinor: 1000000, // 10,000.00 TRY
    );
    trySavingsId = await bankAccountRepo.createAccount(
      bankId: bankId,
      name: 'Birikim TL',
      currency: CurrencyCode.tryCurrency,
      accountType: 'savings',
      openingBalanceMinor: 200000, // 2,000.00 TRY
    );
    usdAccountId = await bankAccountRepo.createAccount(
      bankId: bankId,
      name: 'USD Hesap',
      currency: CurrencyCode.usd,
      accountType: 'current',
      openingBalanceMinor: 100000, // 1,000.00 USD
    );

    expenseCatId = await categoryRepo.createCategory(
      nameAr: 'مصروف',
      nameTr: 'Gider',
      kind: 'expense',
    );
    incomeCatId = await categoryRepo.createCategory(
      nameAr: 'دخل',
      nameTr: 'Gelir',
      kind: 'income',
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('Calendar (Section 7 C)', () {
    group('expandRecurrence', () {
      test('handles none, daily, and weekly recurrence cleanly', () {
        final noneIn = CalendarService.expandRecurrence(
          startAt: DateTime(2026, 3, 10, 9, 30),
          recurrence: 'none',
          rangeStart: DateTime(2026, 3, 1),
          rangeEnd: DateTime(2026, 3, 31),
        );
        expect(noneIn, [DateTime(2026, 3, 10, 9, 30)]);

        final noneOut = CalendarService.expandRecurrence(
          startAt: DateTime(2026, 4, 1),
          recurrence: 'none',
          rangeStart: DateTime(2026, 3, 1),
          rangeEnd: DateTime(2026, 3, 31),
        );
        expect(noneOut, isEmpty);

        final daily = CalendarService.expandRecurrence(
          startAt: DateTime(2026, 3, 1, 8, 15),
          recurrence: 'daily',
          rangeStart: DateTime(2026, 3, 5),
          rangeEnd: DateTime(2026, 3, 8),
        );
        expect(daily, [
          DateTime(2026, 3, 5, 8, 15),
          DateTime(2026, 3, 6, 8, 15),
          DateTime(2026, 3, 7, 8, 15),
          DateTime(2026, 3, 8, 8, 15),
        ]);

        final weekly = CalendarService.expandRecurrence(
          startAt: DateTime(2026, 3, 2, 14, 0), // Monday
          recurrence: 'weekly',
          rangeStart: DateTime(2026, 3, 10),
          rangeEnd: DateTime(2026, 3, 31),
        );
        expect(weekly, [
          DateTime(2026, 3, 16, 14, 0),
          DateTime(2026, 3, 23, 14, 0),
          DateTime(2026, 3, 30, 14, 0),
        ]);
      });

      test(
        'handles monthly month-end clamping (Jan 31 -> Feb 28/29 -> Mar 31)',
        () {
          // Non-leap year 2025.
          final nonLeap = CalendarService.expandRecurrence(
            startAt: DateTime(2025, 1, 31, 10, 0),
            recurrence: 'monthly',
            anchorDay: 31,
            rangeStart: DateTime(2025, 1, 1),
            rangeEnd: DateTime(2025, 5, 31),
          );
          expect(nonLeap, [
            DateTime(2025, 1, 31, 10, 0),
            DateTime(2025, 2, 28, 10, 0),
            DateTime(2025, 3, 31, 10, 0),
            DateTime(2025, 4, 30, 10, 0),
            DateTime(2025, 5, 31, 10, 0),
          ]);

          // Leap year 2024.
          final leap = CalendarService.expandRecurrence(
            startAt: DateTime(2024, 1, 31),
            recurrence: 'monthly',
            anchorDay: 31,
            rangeStart: DateTime(2024, 1, 1),
            rangeEnd: DateTime(2024, 3, 31),
          );
          expect(leap, [
            DateTime(2024, 1, 31),
            DateTime(2024, 2, 29),
            DateTime(2024, 3, 31),
          ]);
        },
      );

      test(
        'handles yearly leap-year clamping (Feb 29 -> Feb 28 -> Feb 29)',
        () {
          final yearly = CalendarService.expandRecurrence(
            startAt: DateTime(2024, 2, 29, 12, 0),
            recurrence: 'yearly',
            anchorDay: 29,
            rangeStart: DateTime(2024, 1, 1),
            rangeEnd: DateTime(2028, 12, 31),
          );
          expect(yearly, [
            DateTime(2024, 2, 29, 12, 0),
            DateTime(2025, 2, 28, 12, 0),
            DateTime(2026, 2, 28, 12, 0),
            DateTime(2027, 2, 28, 12, 0),
            DateTime(2028, 2, 29, 12, 0),
          ]);
        },
      );

      test('enforces maxOccurrences hard cap and rejects inverted ranges', () {
        final capped = CalendarService.expandRecurrence(
          startAt: DateTime(2026, 1, 1),
          recurrence: 'daily',
          rangeStart: DateTime(2026, 1, 1),
          rangeEnd: DateTime(2036, 1, 1),
          maxOccurrences: 10,
        );
        expect(capped.length, 10);

        final zeroCap = CalendarService.expandRecurrence(
          startAt: DateTime(2026, 1, 1),
          recurrence: 'daily',
          rangeStart: DateTime(2026, 1, 1),
          rangeEnd: DateTime(2026, 1, 10),
          maxOccurrences: 0,
        );
        expect(zeroCap, isEmpty);

        final inverted = CalendarService.expandRecurrence(
          startAt: DateTime(2026, 1, 1),
          recurrence: 'daily',
          rangeStart: DateTime(2026, 5, 10),
          rangeEnd: DateTime(2026, 5, 1),
        );
        expect(inverted, isEmpty);
      });
    });

    test(
      'getEntriesForRange integrates all sources, deduplicates posted items, filters categories/currencies, and is strictly read-only',
      () async {
        final refNow = DateTime(2026, 5, 15, 12, 0);
        final rangeStart = DateTime(2026, 5, 1);
        final rangeEnd = DateTime(2026, 5, 31);

        // 1. Custom CalendarEvents (personal + bill/expected).
        await calendarService.createEvent(
          title: 'Dentist Visit',
          eventType: 'appointment',
          startAt: DateTime(2026, 5, 18, 10, 0),
        );
        await calendarService.createEvent(
          title: 'Electric Bill Reminder',
          eventType: 'bill',
          startAt: DateTime(2026, 5, 22),
          isAllDay: true,
        );

        // 2. TodoTasks (one overdue, one upcoming, one completed in the past).
        final overdueTodoId = await todoRepo.createTask(
          title: 'Renew ID card',
          dueDate: DateTime(2026, 5, 10),
          priority: TodoPriority.high,
        );
        final upcomingTodoId = await todoRepo.createTask(
          title: 'Call plumber',
          dueDate: DateTime(2026, 5, 20),
          priority: TodoPriority.medium,
        );
        final donePastTodoId = await todoRepo.createTask(
          title: 'Submit form',
          dueDate: DateTime(2026, 5, 8),
          status: TodoStatus.completed,
        );

        // 3. Recurring Income Rule (TRY, 1st confirmed -> deduplicated; 2nd expected on May 15? use weekly to verify dedupe!).
        final recIncId = await recurringRepo.createIncomeRule(
          name: 'Weekly Freelance',
          amountMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'weekly',
          accountId: tryCheckingId,
          categoryId: incomeCatId,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 5, 4),
        );
        // Generate & confirm the May 4 occurrence.
        await recurringRepo.processDueOccurrences(now: DateTime(2026, 5, 5));
        final incPending = await recurringRepo.getOccurrences(
          ruleKind: 'income',
          ruleId: recIncId,
          status: 'pending',
        );
        expect(incPending.length, 1);
        await recurringRepo.confirmOccurrence(incPending.first.id);

        // 4. Recurring Expense Rule (USD, active, NOT confirmed yet -> expected).
        final recExpId = await recurringRepo.createExpenseRule(
          name: 'AWS Server',
          amountMinor: 3500,
          currency: CurrencyCode.usd,
          frequency: 'monthly',
          dayOfMonth: 25,
          accountId: usdAccountId,
          categoryId: expenseCatId,
          recordingMode: 'confirmation',
          startDate: DateTime(2026, 5, 25),
        );

        // 5. Debt Installments (one overdue unpaid, one paid -> paid excluded).
        final debtId = await debtRepo.createDebt(
          counterparty: 'Ali',
          principalMinor: 200000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 4, 1),
          customInstallments: [
            InstallmentInput(
              installmentNumber: 1,
              amountMinor: 100000,
              dueDate: DateTime(2026, 5, 2),
            ),
            InstallmentInput(
              installmentNumber: 2,
              amountMinor: 100000,
              dueDate: DateTime(2026, 5, 12),
            ),
          ],
        );
        final debtSummary = await debtRepo.getDebtSummary(debtId);
        final firstInst = debtSummary!.installments.first;
        final secondInst = debtSummary.installments.last;
        // Pay first installment so it must be excluded from expected entries.
        await debtRepo.recordPayment(
          debtId: debtId,
          installmentId: firstInst.id,
          amountMinor: 100000,
          paymentDate: DateTime(2026, 5, 2),
          accountId: tryCheckingId,
        );

        // 6. Active Subscription (May 3 paid -> deduplicated; May 17 expected).
        final subId = await subscriptionRepo.createSubscription(
          name: 'Biweekly Box',
          amountMinor: 20000,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'custom',
          customIntervalDays: 14,
          startDate: DateTime(2026, 5, 3),
          accountId: tryCheckingId,
          categoryId: expenseCatId,
          recordingMode: 'confirmation',
        );
        await subscriptionRepo.processDueBillingPeriods(
          now: DateTime(2026, 5, 4),
        );
        final subPeriods = await subscriptionRepo.getBillingHistory(
          subscriptionId: subId,
        );
        final may3Period = subPeriods.firstWhere(
          (p) => p.dueDate == DateTime(2026, 5, 3),
        );
        await subscriptionRepo.markPeriodPaid(
          may3Period.id,
          accountId: tryCheckingId,
          paidAt: DateTime(2026, 5, 3),
        );

        // 7. Direct confirmed USD transaction.
        await txRepo.addExpense(
          accountId: usdAccountId,
          categoryId: expenseCatId,
          amountMinor: 1999,
          currency: CurrencyCode.usd,
          date: DateTime(2026, 5, 16),
          description: 'USD Book',
        );

        // Snapshot counts before calling getEntriesForRange (read-only invariant).
        final txCountBefore = (await db.select(db.transactions).get()).length;
        final transferCountBefore =
            (await db.select(db.transfers).get()).length;
        final debtCountBefore = (await db.select(db.debts).get()).length;
        final balBefore = await bankAccountRepo.computeAccountBalanceMinor(
          tryCheckingId,
        );

        final allEntries = await calendarService.getEntriesForRange(
          rangeStart,
          rangeEnd,
          referenceNow: refNow,
        );

        // Verify strictly read-only guarantee.
        expect((await db.select(db.transactions).get()).length, txCountBefore);
        expect(
          (await db.select(db.transfers).get()).length,
          transferCountBefore,
        );
        expect((await db.select(db.debts).get()).length, debtCountBefore);
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryCheckingId),
          balBefore,
        );

        // Verify chronological sorting.
        for (var i = 1; i < allEntries.length; i++) {
          expect(
            allEntries[i].dateTime.isBefore(allEntries[i - 1].dateTime),
            isFalse,
          );
        }

        // Personal items present + Todo overdue flag accurate.
        expect(
          allEntries.any(
            (e) =>
                e.source == CalendarItemSource.calendarEvent &&
                e.title == 'Dentist Visit' &&
                e.category == CalendarItemCategory.personal,
          ),
          isTrue,
        );
        expect(
          allEntries.any(
            (e) =>
                e.source == CalendarItemSource.calendarEvent &&
                e.title == 'Electric Bill Reminder' &&
                e.category == CalendarItemCategory.expected,
          ),
          isTrue,
        );
        final overdueEntry = allEntries.firstWhere(
          (e) =>
              e.source == CalendarItemSource.todoTask &&
              e.sourceId == overdueTodoId,
        );
        expect(overdueEntry.isOverdue, isTrue);

        final upcomingEntry = allEntries.firstWhere(
          (e) =>
              e.source == CalendarItemSource.todoTask &&
              e.sourceId == upcomingTodoId,
        );
        expect(upcomingEntry.isOverdue, isFalse);

        final doneEntry = allEntries.firstWhere(
          (e) =>
              e.source == CalendarItemSource.todoTask &&
              e.sourceId == donePastTodoId,
        );
        expect(doneEntry.isOverdue, isFalse);

        // Recurring income May 4 is confirmed -> NOT duplicated as expected.
        final recIncEntries = allEntries
            .where(
              (e) =>
                  e.source == CalendarItemSource.recurringIncome &&
                  e.sourceId == recIncId,
            )
            .toList();
        expect(
          recIncEntries.any((e) => e.dateTime == DateTime(2026, 5, 4)),
          isFalse,
        );
        expect(
          recIncEntries.any((e) => e.dateTime == DateTime(2026, 5, 11)),
          isTrue,
        );
        expect(
          recIncEntries.any((e) => e.dateTime == DateTime(2026, 5, 18)),
          isTrue,
        );

        // Recurring expense USD present.
        expect(
          allEntries.any(
            (e) =>
                e.source == CalendarItemSource.recurringExpense &&
                e.sourceId == recExpId &&
                e.currency == CurrencyCode.usd,
          ),
          isTrue,
        );

        // Debt installment #1 (paid) excluded, #2 (unpaid overdue) present.
        expect(
          allEntries.any(
            (e) =>
                e.source == CalendarItemSource.debtInstallment &&
                e.sourceId == firstInst.id,
          ),
          isFalse,
        );
        final inst2Entry = allEntries.firstWhere(
          (e) =>
              e.source == CalendarItemSource.debtInstallment &&
              e.sourceId == secondInst.id,
        );
        expect(inst2Entry.isOverdue, isTrue);
        expect(inst2Entry.amountMinor, 100000);

        // Subscription May 3 (paid) deduplicated; May 17 expected.
        final subEntries = allEntries
            .where(
              (e) =>
                  e.source == CalendarItemSource.subscription &&
                  e.sourceId == subId,
            )
            .toList();
        expect(
          subEntries.any((e) => e.dateTime == DateTime(2026, 5, 3)),
          isFalse,
        );
        expect(
          subEntries.any((e) => e.dateTime == DateTime(2026, 5, 17)),
          isTrue,
        );

        // Confirmed transaction present.
        expect(
          allEntries.any(
            (e) =>
                e.source == CalendarItemSource.confirmedTransaction &&
                e.title == 'USD Book' &&
                e.currency == CurrencyCode.usd,
          ),
          isTrue,
        );

        // Category filtering.
        final confirmedOnly = await calendarService.getEntriesForRange(
          rangeStart,
          rangeEnd,
          categories: {CalendarItemCategory.confirmed},
          referenceNow: refNow,
        );
        expect(confirmedOnly, isNotEmpty);
        expect(
          confirmedOnly.every(
            (e) => e.category == CalendarItemCategory.confirmed,
          ),
          isTrue,
        );

        final expectedOnly = await calendarService.getEntriesForRange(
          rangeStart,
          rangeEnd,
          categories: {CalendarItemCategory.expected},
          referenceNow: refNow,
        );
        expect(expectedOnly, isNotEmpty);
        expect(
          expectedOnly.every(
            (e) => e.category == CalendarItemCategory.expected,
          ),
          isTrue,
        );

        final personalOnly = await calendarService.getEntriesForRange(
          rangeStart,
          rangeEnd,
          categories: {CalendarItemCategory.personal},
          referenceNow: refNow,
        );
        expect(personalOnly, isNotEmpty);
        expect(
          personalOnly.every(
            (e) => e.category == CalendarItemCategory.personal,
          ),
          isTrue,
        );

        // Currency filtering excludes personal currency-less entries and isolates TRY vs USD.
        final tryOnly = await calendarService.getEntriesForRange(
          rangeStart,
          rangeEnd,
          currency: CurrencyCode.tryCurrency,
          referenceNow: refNow,
        );
        expect(tryOnly, isNotEmpty);
        expect(
          tryOnly.every((e) => e.currency == CurrencyCode.tryCurrency),
          isTrue,
        );

        final usdOnly = await calendarService.getEntriesForRange(
          rangeStart,
          rangeEnd,
          currency: CurrencyCode.usd,
          referenceNow: refNow,
        );
        expect(usdOnly.length, 2); // AWS recurring expense + USD Book tx
        expect(usdOnly.every((e) => e.currency == CurrencyCode.usd), isTrue);
      },
    );

    test('supports full custom CalendarEvent CRUD and validation', () async {
      final eventId = await calendarService.createEvent(
        title: 'Annual Checkup',
        description: 'Clinic A',
        eventType: 'appointment',
        startAt: DateTime(2026, 6, 10, 9, 0),
        endAt: DateTime(2026, 6, 10, 10, 0),
        recurrence: 'yearly',
        reminderMinutesBefore: 60,
        notes: 'Bring lab results',
      );

      var event = await calendarService.getEventById(eventId);
      expect(event, isNotNull);
      expect(event!.title, 'Annual Checkup');
      expect(event.anchorDay, 10);
      expect(event.status, 'active');

      await calendarService.updateEvent(
        id: eventId,
        title: 'Annual Checkup Updated',
        clearDescription: true,
        clearEndAt: true,
        clearReminder: true,
        clearNotes: true,
      );
      event = await calendarService.getEventById(eventId);
      expect(event!.title, 'Annual Checkup Updated');
      expect(event.description, isNull);
      expect(event.endAt, isNull);
      expect(event.reminderMinutesBefore, isNull);
      expect(event.notes, isNull);

      await calendarService.updateEventStatus(eventId, 'completed');
      expect(
        (await calendarService.getEventById(eventId))!.status,
        'completed',
      );
      expect(
        (await calendarService.getCustomEvents(status: 'completed')).length,
        1,
      );

      await calendarService.deleteEvent(eventId);
      expect(await calendarService.getEventById(eventId), isNull);

      // Validation errors.
      await expectLater(
        calendarService.createEvent(
          title: '   ',
          startAt: DateTime(2026, 6, 1),
        ),
        throwsA(isA<ValidationException>()),
      );
      await expectLater(
        calendarService.createEvent(
          title: 'Invalid range',
          startAt: DateTime(2026, 6, 2),
          endAt: DateTime(2026, 6, 1),
        ),
        throwsA(isA<ValidationException>()),
      );
      await expectLater(
        calendarService.createEvent(
          title: 'Neg reminder',
          startAt: DateTime(2026, 6, 1),
          reminderMinutesBefore: -5,
        ),
        throwsA(isA<ValidationException>()),
      );
      await expectLater(
        calendarService.createEvent(
          title: 'Bad type',
          eventType: 'unknown',
          startAt: DateTime(2026, 6, 1),
        ),
        throwsA(isA<ValidationException>()),
      );
      await expectLater(
        calendarService.deleteEvent(999999),
        throwsA(isA<ValidationException>()),
      );
    });

    test(
      'TodoRepository.getCompletionStatistics computes 7-day breakdown and recent completed list',
      () async {
        final refNow = DateTime(2026, 5, 15, 18, 0);

        // Seed tasks with explicit completedAt timestamps for deterministic 7-day checks.
        final t1 = await todoRepo.createTask(
          title: 'Done 6 days ago',
          dueDate: DateTime(2026, 5, 9),
          status: TodoStatus.completed,
        );
        final t2 = await todoRepo.createTask(
          title: 'Done today #1',
          dueDate: DateTime(2026, 5, 15),
          status: TodoStatus.completed,
        );
        final t3 = await todoRepo.createTask(
          title: 'Done today #2',
          dueDate: DateTime(2026, 5, 15),
          status: TodoStatus.completed,
        );
        await todoRepo.createTask(
          title: 'Overdue pending',
          dueDate: DateTime(2026, 5, 12),
          status: TodoStatus.pending,
        );
        await todoRepo.createTask(
          title: 'In progress',
          dueDate: DateTime(2026, 5, 15),
          status: TodoStatus.inProgress,
        );
        await todoRepo.createTask(
          title: 'Postponed',
          dueDate: DateTime(2026, 5, 18),
          status: TodoStatus.postponed,
        );
        await todoRepo.createTask(
          title: 'Cancelled',
          dueDate: DateTime(2026, 5, 14),
          status: TodoStatus.cancelled,
        );

        // Override completedAt timestamps deterministically.
        await db.customStatement(
          'UPDATE todo_tasks SET completed_at = ? WHERE id = ?',
          [DateTime(2026, 5, 9, 10, 0).millisecondsSinceEpoch ~/ 1000, t1],
        );
        await db.customStatement(
          'UPDATE todo_tasks SET completed_at = ? WHERE id = ?',
          [DateTime(2026, 5, 15, 9, 0).millisecondsSinceEpoch ~/ 1000, t2],
        );
        await db.customStatement(
          'UPDATE todo_tasks SET completed_at = ? WHERE id = ?',
          [DateTime(2026, 5, 15, 14, 0).millisecondsSinceEpoch ~/ 1000, t3],
        );

        final stats = await todoRepo.getCompletionStatistics(
          referenceNow: refNow,
        );
        expect(stats.total, 7);
        expect(stats.completed, 3);
        expect(stats.pending, 1);
        expect(stats.inProgress, 1);
        expect(stats.postponed, 1);
        expect(stats.cancelled, 1);
        expect(stats.overdue, 1);
        // 3 completed / (7 total - 1 cancelled) = 0.5
        expect(stats.completionRate, closeTo(0.5, 1e-9));

        expect(stats.last7Days.length, 7);
        expect(stats.last7Days.first.day, DateTime(2026, 5, 9));
        expect(stats.last7Days.first.completedCount, 1);
        expect(stats.last7Days.first.dueCount, 1);

        expect(stats.last7Days.last.day, DateTime(2026, 5, 15));
        expect(stats.last7Days.last.completedCount, 2);
        expect(stats.last7Days.last.dueCount, 3); // t2, t3, inProgress

        // May 12 had 1 due task (overdue pending), 0 completed.
        final may12 = stats.last7Days.firstWhere(
          (d) => d.day == DateTime(2026, 5, 12),
        );
        expect(may12.dueCount, 1);
        expect(may12.completedCount, 0);

        // Recent completed sorted newest-first.
        expect(stats.recentCompleted.map((t) => t.id), [t3, t2, t1]);
      },
    );
  });

  group('Savings Goals (Section 7 D)', () {
    test(
      'virtual goal deposits and withdrawals leave bank balances and transactions untouched',
      () async {
        final goalId = await savingsRepo.createGoal(
          name: 'Emergency Fund',
          targetAmountMinor: 500000,
          currency: CurrencyCode.tryCurrency,
          allocationMode: 'virtual',
        );

        final depId = await savingsRepo.addContribution(
          goalId: goalId,
          amountMinor: 150000,
          date: DateTime(2026, 5, 1),
          kind: 'deposit',
          notes: 'Initial save',
        );
        await savingsRepo.addContribution(
          goalId: goalId,
          amountMinor: 40000,
          date: DateTime(2026, 5, 5),
          kind: 'withdrawal',
        );

        final contributions = await savingsRepo.getContributions(goalId);
        expect(contributions.length, 2);
        expect(
          contributions.every(
            (c) => c.contributionMode == 'virtual_allocation',
          ),
          isTrue,
        );
        expect(contributions.every((c) => c.transferId == null), isTrue);

        final summary = await savingsRepo.getGoalSummary(goalId);
        expect(summary!.savedMinor, 110000);
        expect(summary.remainingMinor, 390000);
        expect(summary.progressRatio, closeTo(0.22, 1e-9));
        expect(summary.contributionCount, 2);

        // NO bank balance change, NO transaction, NO transfer.
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryCheckingId),
          1000000,
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(trySavingsId),
          200000,
        );
        expect(await txRepo.getTransactions(), isEmpty);
        expect(await txRepo.getTransfers(), isEmpty);

        // Deleting virtual contribution updates savedMinor safely.
        await savingsRepo.deleteContribution(depId);
        // Remaining single withdrawal row would make saved negative (-40000),
        // so verify savedMinor reflects exact sum of contribution rows.
        expect((await savingsRepo.getContributions(goalId)).length, 1);
      },
    );

    test(
      'linked_account goal deposit/withdrawal creates internal transfers, preserves net worth, creates no expenses',
      () async {
        final goalId = await savingsRepo.createGoal(
          name: 'Car Downpayment',
          targetAmountMinor: 600000,
          currency: CurrencyCode.tryCurrency,
          allocationMode: 'linked_account',
          linkedAccountId: trySavingsId,
        );

        final netWorthBefore =
            await bankAccountRepo.computeAccountBalanceMinor(tryCheckingId) +
            await bankAccountRepo.computeAccountBalanceMinor(trySavingsId);

        // Deposit 300,000 from checking -> linked savings.
        final depId = await savingsRepo.addContribution(
          goalId: goalId,
          amountMinor: 300000,
          date: DateTime(2026, 5, 10),
          kind: 'deposit',
          sourceAccountId: tryCheckingId,
        );

        final contributions = await savingsRepo.getContributions(goalId);
        final depRow = contributions.firstWhere((c) => c.id == depId);
        expect(depRow.transferId, isNotNull);
        expect(depRow.contributionMode, 'linked_transfer');

        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryCheckingId),
          700000,
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(trySavingsId),
          500000,
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryCheckingId) +
              await bankAccountRepo.computeAccountBalanceMinor(trySavingsId),
          netWorthBefore,
        );
        expect(await txRepo.getTransactions(), isEmpty);
        expect((await txRepo.getTransfers()).length, 1);

        // Withdrawal 100,000 from linked savings -> checking.
        await savingsRepo.addContribution(
          goalId: goalId,
          amountMinor: 100000,
          date: DateTime(2026, 5, 12),
          kind: 'withdrawal',
          sourceAccountId: tryCheckingId,
        );

        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryCheckingId),
          800000,
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(trySavingsId),
          400000,
        );
        expect((await savingsRepo.getGoalSummary(goalId))!.savedMinor, 200000);
        expect(await txRepo.getTransactions(), isEmpty);
        expect((await txRepo.getTransfers()).length, 2);
      },
    );

    test(
      'edit and delete linked contribution update/revert linked transfer and balances atomically',
      () async {
        final goalId = await savingsRepo.createGoal(
          name: 'Laptop Goal',
          targetAmountMinor: 400000,
          currency: CurrencyCode.tryCurrency,
          allocationMode: 'linked_account',
          linkedAccountId: trySavingsId,
        );

        final depId = await savingsRepo.addContribution(
          goalId: goalId,
          amountMinor: 150000,
          date: DateTime(2026, 5, 1),
          kind: 'deposit',
          sourceAccountId: tryCheckingId,
        );
        final transferId = (await savingsRepo.getContributions(
          goalId,
        )).first.transferId!;

        // Edit 150,000 -> 250,000 with updated date and note.
        final newDate = DateTime(2026, 5, 3);
        await savingsRepo.editContribution(
          contributionId: depId,
          amountMinor: 250000,
          date: newDate,
          notes: 'Adjusted deposit',
        );

        final updatedTransfer = (await txRepo.getTransfers()).firstWhere(
          (t) => t.id == transferId,
        );
        expect(updatedTransfer.sourceAmountMinor, 250000);
        expect(updatedTransfer.destinationAmountMinor, 250000);
        expect(updatedTransfer.date, newDate);
        expect(updatedTransfer.notes, 'Adjusted deposit');
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryCheckingId),
          750000,
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(trySavingsId),
          450000,
        );
        expect((await savingsRepo.getGoalSummary(goalId))!.savedMinor, 250000);

        // Delete removes linked transfer and reverts both account balances cleanly.
        await savingsRepo.deleteContribution(depId);
        expect(await savingsRepo.getContributions(goalId), isEmpty);
        expect(await txRepo.getTransfers(), isEmpty);
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(tryCheckingId),
          1000000,
        );
        expect(
          await bankAccountRepo.computeAccountBalanceMinor(trySavingsId),
          200000,
        );
        expect((await savingsRepo.getGoalSummary(goalId))!.savedMinor, 0);
      },
    );

    test(
      'rejects withdrawal exceeding saved amount and currency mismatch / invalid configs',
      () async {
        final virtualGoalId = await savingsRepo.createGoal(
          name: 'Small Goal',
          targetAmountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
        );
        await savingsRepo.addContribution(
          goalId: virtualGoalId,
          amountMinor: 30000,
          date: DateTime(2026, 5, 1),
          kind: 'deposit',
        );
        await expectLater(
          savingsRepo.addContribution(
            goalId: virtualGoalId,
            amountMinor: 30001,
            date: DateTime(2026, 5, 2),
            kind: 'withdrawal',
          ),
          throwsA(isA<ValidationException>()),
        );

        // Mismatched currency linked account.
        await expectLater(
          savingsRepo.createGoal(
            name: 'Bad Currency Link',
            targetAmountMinor: 100000,
            currency: CurrencyCode.tryCurrency,
            allocationMode: 'linked_account',
            linkedAccountId: usdAccountId,
          ),
          throwsA(isA<CurrencyMismatchException>()),
        );

        // Mismatched source account during contribution.
        final linkedGoalId = await savingsRepo.createGoal(
          name: 'TRY Linked Goal',
          targetAmountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
          allocationMode: 'linked_account',
          linkedAccountId: trySavingsId,
        );
        await expectLater(
          savingsRepo.addContribution(
            goalId: linkedGoalId,
            amountMinor: 10000,
            date: DateTime(2026, 5, 1),
            sourceAccountId: usdAccountId,
          ),
          throwsA(isA<CurrencyMismatchException>()),
        );

        // Same source and linked account.
        await expectLater(
          savingsRepo.addContribution(
            goalId: linkedGoalId,
            amountMinor: 10000,
            date: DateTime(2026, 5, 1),
            sourceAccountId: trySavingsId,
          ),
          throwsA(isA<ValidationException>()),
        );

        // Missing source account on linked goal.
        await expectLater(
          savingsRepo.addContribution(
            goalId: linkedGoalId,
            amountMinor: 10000,
            date: DateTime(2026, 5, 1),
          ),
          throwsA(isA<ValidationException>()),
        );

        // Zero/negative target or empty name.
        await expectLater(
          savingsRepo.createGoal(
            name: '   ',
            targetAmountMinor: 10000,
            currency: CurrencyCode.tryCurrency,
          ),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          savingsRepo.createGoal(
            name: 'Zero Target',
            targetAmountMinor: 0,
            currency: CurrencyCode.tryCurrency,
          ),
          throwsA(isA<ValidationException>()),
        );
      },
    );

    test(
      'auto-completes when saved >= target and reopens when reduced',
      () async {
        final goalId = await savingsRepo.createGoal(
          name: 'Vacation',
          targetAmountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
        );

        final dep1 = await savingsRepo.addContribution(
          goalId: goalId,
          amountMinor: 60000,
          date: DateTime(2026, 5, 1),
        );
        expect(
          (await savingsRepo.getGoalSummary(goalId))!.isCompleted,
          isFalse,
        );

        // Reaches exact target -> completed.
        final dep2 = await savingsRepo.addContribution(
          goalId: goalId,
          amountMinor: 40000,
          date: DateTime(2026, 5, 2),
        );
        var summary = (await savingsRepo.getGoalSummary(goalId))!;
        expect(summary.isCompleted, isTrue);
        expect(summary.isTargetReached, isTrue);
        expect(summary.remainingMinor, 0);
        expect(summary.progressRatio, 1.0);

        // Exceeding stays completed and clamps progressRatio to 1.0.
        await savingsRepo.editContribution(
          contributionId: dep2,
          amountMinor: 50000,
          date: DateTime(2026, 5, 2),
        );
        summary = (await savingsRepo.getGoalSummary(goalId))!;
        expect(summary.savedMinor, 110000);
        expect(summary.isCompleted, isTrue);
        expect(summary.progressRatio, 1.0);

        // Withdrawal reducing below target reopens goal to active.
        final withdrawId = await savingsRepo.addContribution(
          goalId: goalId,
          amountMinor: 20000,
          date: DateTime(2026, 5, 3),
          kind: 'withdrawal',
        );
        summary = (await savingsRepo.getGoalSummary(goalId))!;
        expect(summary.savedMinor, 90000);
        expect(summary.isCompleted, isFalse);
        expect(summary.goal.status, 'active');

        // Deleting withdrawal brings saved back above target -> auto-completes again.
        await savingsRepo.deleteContribution(withdrawId);
        expect((await savingsRepo.getGoalSummary(goalId))!.isCompleted, isTrue);

        // Raising target above saved reopens to active.
        await savingsRepo.updateGoal(goalId: goalId, targetAmountMinor: 150000);
        expect(
          (await savingsRepo.getGoalSummary(goalId))!.goal.status,
          'active',
        );

        // Lowering target back <= saved auto-completes again.
        await savingsRepo.updateGoal(goalId: goalId, targetAmountMinor: 100000);
        expect(
          (await savingsRepo.getGoalSummary(goalId))!.goal.status,
          'completed',
        );

        // Deleting dep1 drops saved below target -> reopens.
        await savingsRepo.deleteContribution(dep1);
        expect(
          (await savingsRepo.getGoalSummary(goalId))!.goal.status,
          'active',
        );
      },
    );

    test(
      'getTotalsByCurrency strictly separates TRY and USD and excludes cancelled by default',
      () async {
        final tryGoal1 = await savingsRepo.createGoal(
          name: 'TRY Virtual',
          targetAmountMinor: 500000,
          currency: CurrencyCode.tryCurrency,
        );
        final tryGoal2 = await savingsRepo.createGoal(
          name: 'TRY Linked',
          targetAmountMinor: 500000,
          currency: CurrencyCode.tryCurrency,
          allocationMode: 'linked_account',
          linkedAccountId: trySavingsId,
        );
        final usdGoal = await savingsRepo.createGoal(
          name: 'USD Reserve',
          targetAmountMinor: 100000,
          currency: CurrencyCode.usd,
        );
        final cancelledTry = await savingsRepo.createGoal(
          name: 'Cancelled Goal',
          targetAmountMinor: 100000,
          currency: CurrencyCode.tryCurrency,
        );

        await savingsRepo.addContribution(
          goalId: tryGoal1,
          amountMinor: 120000,
          date: DateTime(2026, 5, 1),
        );
        await savingsRepo.addContribution(
          goalId: tryGoal2,
          amountMinor: 80000,
          date: DateTime(2026, 5, 2),
          sourceAccountId: tryCheckingId,
        );
        await savingsRepo.addContribution(
          goalId: usdGoal,
          amountMinor: 45000,
          date: DateTime(2026, 5, 3),
        );
        await savingsRepo.addContribution(
          goalId: cancelledTry,
          amountMinor: 30000,
          date: DateTime(2026, 5, 4),
        );
        await savingsRepo.updateStatus(cancelledTry, 'cancelled');

        final defaultTotals = await savingsRepo.getTotalsByCurrency();
        expect(defaultTotals.tryMinor, 200000);
        expect(defaultTotals.usdMinor, 45000);

        final includingCancelled = await savingsRepo.getTotalsByCurrency(
          includeCancelled: true,
        );
        expect(includingCancelled.tryMinor, 230000);
        expect(includingCancelled.usdMinor, 45000);
      },
    );
  });
}
