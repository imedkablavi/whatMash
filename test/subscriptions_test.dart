import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/core/recurrence/recurrence_calculator.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/category_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';

void main() {
  late AppDatabase db;
  late BankAccountRepository bankRepo;
  late CategoryRepository catRepo;
  late RecurringRepository recurringRepo;
  late SubscriptionRepository subRepo;

  late int ziraatId;
  late int tryAcc;
  late int usdAcc;
  late int entCatId;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankRepo = BankAccountRepository(db);
    catRepo = CategoryRepository(db);
    recurringRepo = RecurringRepository(db);
    subRepo = SubscriptionRepository(db);

    ziraatId = await bankRepo.createBank(name: 'Ziraat Bankası');
    tryAcc = await bankRepo.createAccount(
      bankId: ziraatId,
      name: 'Ziraat TL',
      currency: CurrencyCode.tryCurrency,
      openingBalanceMinor: 500000, // ₺5,000.00
    );
    usdAcc = await bankRepo.createAccount(
      bankId: ziraatId,
      name: 'Ziraat USD',
      currency: CurrencyCode.usd,
      openingBalanceMinor: 10000, // $100.00
    );
    final expCats = await catRepo.getCategories(kind: 'expense');
    entCatId = expCats.firstWhere((c) => c.iconName == 'movie').id;
  });

  tearDown(() async {
    await db.close();
  });

  group('Subscription Equivalents & Presets', () {
    test(
      'Monthly subscriptions (Netflix TRY, Spotify TRY) preserve exact amounts',
      () async {
        final netflixId = await subRepo.createSubscription(
          name: 'Netflix',
          amountMinor: 22999, // ₺229.99
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: tryAcc,
          categoryId: entCatId,
        );
        final spotifyId = await subRepo.createSubscription(
          name: 'Spotify',
          amountMinor: 5999, // ₺59.99
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 10),
          accountId: tryAcc,
          categoryId: entCatId,
        );

        final netflix = (await subRepo.getSubscriptionWithMeta(netflixId))!;
        final spotify = (await subRepo.getSubscriptionWithMeta(spotifyId))!;

        expect(netflix.subscription.amountMinor, 22999);
        expect(netflix.monthlyEquivalentMinor, 22999);
        expect(netflix.annualEquivalentMinor, 22999 * 12);
        expect(netflix.equivalentFormula, '× 1');

        expect(spotify.subscription.amountMinor, 5999);
        expect(spotify.monthlyEquivalentMinor, 5999);
        expect(spotify.annualEquivalentMinor, 5999 * 12);
        expect(spotify.equivalentFormula, '× 1');

        final summary = await subRepo.getSubscriptionIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31),
        );
        expect(summary.activeCount, 2);
        expect(summary.monthlyCommitment.tryMinor, 22999 + 5999);
        expect(summary.annualCommitment.tryMinor, (22999 + 5999) * 12);
        expect(summary.monthlyCommitment.usdMinor, 0);
        expect(summary.annualCommitment.usdMinor, 0);
        expect(SubscriptionPreset.defaults, isNotEmpty);
      },
    );

    test(
      'Annual Hosting ₺1,200/yr computes monthly equivalent ₺100.00 (÷ 12) and retains original 120000 minor',
      () async {
        final hostingId = await subRepo.createSubscription(
          name: 'Hosting',
          amountMinor: 120000, // ₺1,200.00/yr
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'annual',
          startDate: DateTime(2026, 1, 1),
          accountId: tryAcc,
        );

        final meta = (await subRepo.getSubscriptionWithMeta(hostingId))!;
        expect(meta.subscription.amountMinor, 120000);
        expect(meta.monthlyEquivalentMinor, 10000); // ₺100.00
        expect(meta.annualEquivalentMinor, 120000); // ₺1,200.00
        expect(meta.equivalentFormula, '÷ 12');
      },
    );

    test(
      'Quarterly, semiannual, weekly, and custom-interval equivalents use exact integer half-up rounding',
      () {
        // Quarterly: ÷ 3
        expect(
          RecurrenceCalculator.monthlyEquivalentMinor(
            amountMinor: 30000,
            billingFrequency: 'quarterly',
          ),
          10000,
        );
        expect(
          RecurrenceCalculator.monthlyEquivalentMinor(
            amountMinor: 10000,
            billingFrequency: 'quarterly',
          ),
          3333, // (10000 + 1) ~/ 3
        );
        expect(
          RecurrenceCalculator.monthlyEquivalentMinor(
            amountMinor: 10001,
            billingFrequency: 'quarterly',
          ),
          3334, // (10001 + 1) ~/ 3 (half-up)
        );
        expect(
          RecurrenceCalculator.annualEquivalentMinor(
            amountMinor: 10000,
            billingFrequency: 'quarterly',
          ),
          40000,
        );
        expect(
          RecurrenceCalculator.monthlyEquivalentFormula(
            billingFrequency: 'quarterly',
          ),
          '÷ 3',
        );

        // Semiannual: ÷ 6
        expect(
          RecurrenceCalculator.monthlyEquivalentMinor(
            amountMinor: 60000,
            billingFrequency: 'semiannual',
          ),
          10000,
        );
        expect(
          RecurrenceCalculator.monthlyEquivalentMinor(
            amountMinor: 10000,
            billingFrequency: 'semiannual',
          ),
          1667, // (10000 + 3) ~/ 6 (half-up)
        );
        expect(
          RecurrenceCalculator.annualEquivalentMinor(
            amountMinor: 10000,
            billingFrequency: 'semiannual',
          ),
          20000,
        );
        expect(
          RecurrenceCalculator.monthlyEquivalentFormula(
            billingFrequency: 'semiannual',
          ),
          '÷ 6',
        );

        // Weekly: × 52 ÷ 12
        expect(
          RecurrenceCalculator.monthlyEquivalentMinor(
            amountMinor: 1000, // ₺10.00/wk
            billingFrequency: 'weekly',
          ),
          4333, // (52000 + 6) ~/ 12
        );
        expect(
          RecurrenceCalculator.annualEquivalentMinor(
            amountMinor: 1000,
            billingFrequency: 'weekly',
          ),
          52000,
        );
        expect(
          RecurrenceCalculator.monthlyEquivalentFormula(
            billingFrequency: 'weekly',
          ),
          '× 52 ÷ 12',
        );

        // Custom 45 days: × 365 ÷ (12 × 45)
        expect(
          RecurrenceCalculator.monthlyEquivalentMinor(
            amountMinor: 45000,
            billingFrequency: 'custom',
            customIntervalDays: 45,
          ),
          30417, // (45000 * 365 + 270) ~/ 540
        );
        expect(
          RecurrenceCalculator.annualEquivalentMinor(
            amountMinor: 45000,
            billingFrequency: 'custom',
            customIntervalDays: 45,
          ),
          365000, // (45000 * 365 + 22) ~/ 45
        );
        expect(
          RecurrenceCalculator.monthlyEquivalentFormula(
            billingFrequency: 'custom',
            customIntervalDays: 45,
          ),
          '× 365 ÷ (12 × 45)',
        );

        // Non-positive amounts return 0
        expect(
          RecurrenceCalculator.monthlyEquivalentMinor(
            amountMinor: 0,
            billingFrequency: 'monthly',
          ),
          0,
        );
        expect(
          RecurrenceCalculator.annualEquivalentMinor(
            amountMinor: -500,
            billingFrequency: 'annual',
          ),
          0,
        );
      },
    );
  });

  group('Currency Separation & Lifecycle Status Filtering', () {
    test(
      r'USD subscriptions (iCloud $2.99, Domain $12.00/yr) kept strictly separate from TRY commitments',
      () async {
        await subRepo.createSubscription(
          name: 'Netflix',
          amountMinor: 22999, // ₺229.99/mo
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: tryAcc,
        );
        await subRepo.createSubscription(
          name: 'Hosting',
          amountMinor: 120000, // ₺1,200.00/yr -> ₺100.00/mo eq
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'annual',
          startDate: DateTime(2026, 1, 1),
          accountId: tryAcc,
        );
        await subRepo.createSubscription(
          name: 'iCloud',
          amountMinor: 299, // $2.99/mo
          currency: CurrencyCode.usd,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: usdAcc,
        );
        await subRepo.createSubscription(
          name: 'Domain',
          amountMinor: 1200, // $12.00/yr -> $1.00/mo eq
          currency: CurrencyCode.usd,
          billingFrequency: 'annual',
          startDate: DateTime(2026, 1, 1),
          accountId: usdAcc,
        );

        final summary = await subRepo.getSubscriptionIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31),
        );

        expect(summary.activeCount, 4);
        expect(summary.monthlyCommitment.tryMinor, 22999 + 10000);
        expect(summary.annualCommitment.tryMinor, 22999 * 12 + 120000);
        expect(summary.monthlyCommitment.usdMinor, 299 + 100);
        expect(summary.annualCommitment.usdMinor, 299 * 12 + 1200);

        // Currency-filtered summary
        final usdOnly = await subRepo.getSubscriptionIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31),
          currency: CurrencyCode.usd,
        );
        expect(usdOnly.activeCount, 2);
        expect(usdOnly.monthlyCommitment.tryMinor, 0);
        expect(usdOnly.monthlyCommitment.usdMinor, 399);
      },
    );

    test(
      'Paused and cancelled subscriptions are excluded from activeCount, commitments, and period generation',
      () async {
        final activeId = await subRepo.createSubscription(
          name: 'Active Sub',
          amountMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: tryAcc,
        );
        final pausedId = await subRepo.createSubscription(
          name: 'Paused Sub',
          amountMinor: 25000,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: tryAcc,
        );
        final cancelledId = await subRepo.createSubscription(
          name: 'Cancelled Sub',
          amountMinor: 50000,
          currency: CurrencyCode.usd,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: usdAcc,
        );

        await subRepo.pauseSubscription(pausedId);
        await subRepo.cancelSubscription(
          cancelledId,
          cancellationDate: DateTime(2026, 3, 2),
        );

        final res = await subRepo.processDueBillingPeriods(
          now: DateTime(2026, 3, 15),
        );
        // Active gets 1 unpaid (Mar 1) + 1 upcoming (Apr 1 within 30d lookahead)
        expect(res.periodsCreated, 2);
        expect(res.autoPosted, 0);

        expect(
          await subRepo.getBillingHistory(subscriptionId: activeId),
          hasLength(2),
        );
        expect(
          await subRepo.getBillingHistory(subscriptionId: pausedId),
          isEmpty,
        );
        expect(
          await subRepo.getBillingHistory(subscriptionId: cancelledId),
          isEmpty,
        );

        final summary = await subRepo.getSubscriptionIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31),
        );
        expect(summary.activeCount, 1);
        expect(summary.monthlyCommitment.tryMinor, 10000);
        expect(summary.annualCommitment.tryMinor, 120000);
        expect(summary.monthlyCommitment.usdMinor, 0);
        expect(summary.annualCommitment.usdMinor, 0);

        // Resuming brings it back
        await subRepo.resumeSubscription(pausedId);
        final resumed = (await subRepo.getSubscriptionWithMeta(pausedId))!;
        expect(resumed.subscription.status, 'active');
      },
    );
  });

  group('Billing Period Payments, Auto Mode, Skip & Protections', () {
    test(
      'Commitment before payment does NOT reduce account balance or count as confirmed expense',
      () async {
        final subId = await subRepo.createSubscription(
          name: 'YouTube Premium',
          amountMinor: 7999, // ₺79.99
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: tryAcc,
          recordingMode: 'confirmation',
        );

        await subRepo.processDueBillingPeriods(now: DateTime(2026, 3, 10));

        final periods = await subRepo.getBillingHistory(subscriptionId: subId);
        expect(periods.any((p) => p.status == 'unpaid'), isTrue);
        expect(periods.any((p) => p.status == 'upcoming'), isTrue);

        // Balance MUST remain untouched (₺5,000.00 = 500000)
        expect(await bankRepo.computeAccountBalanceMinor(tryAcc), 500000);

        // Confirmed expenses MUST be 0
        final outcome = await recurringRepo.getOutcomeIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );
        expect(outcome.actualConfirmed.tryMinor, 0);
        expect(outcome.subscriptionConfirmed.tryMinor, 0);
      },
    );

    test(
      'markPeriodPaid creates exactly one subscription_confirmed expense, updates balance, and blocks duplicates',
      () async {
        final subId = await subRepo.createSubscription(
          name: 'Netflix',
          amountMinor: 22999,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: tryAcc,
          categoryId: entCatId,
          recordingMode: 'confirmation',
        );

        await subRepo.processDueBillingPeriods(now: DateTime(2026, 3, 5));
        final unpaid = (await subRepo.getBillingHistory(
          subscriptionId: subId,
        )).firstWhere((p) => p.status == 'unpaid');

        final txId = await subRepo.markPeriodPaid(
          unpaid.id,
          accountId: tryAcc,
          paidAt: DateTime(2026, 3, 5),
          notes: 'Card charge',
        );

        final tx = await (db.select(
          db.transactions,
        )..where((t) => t.id.equals(txId))).getSingleOrNull();
        expect(tx, isNotNull);
        expect(tx!.type, 'expense');
        expect(tx.source, 'subscription_confirmed');
        expect(tx.amountMinor, 22999);
        expect(tx.currency, 'TRY');
        expect(tx.dedupeKey, unpaid.idempotencyKey);

        final updatedPeriod = (await subRepo.getBillingHistory(
          subscriptionId: subId,
        )).firstWhere((p) => p.id == unpaid.id);
        expect(updatedPeriod.status, 'paid');
        expect(updatedPeriod.isAutoEntry, isFalse);
        expect(updatedPeriod.transactionId, txId);

        // Exact balance: 500000 - 22999 = 477001
        expect(await bankRepo.computeAccountBalanceMinor(tryAcc), 477001);

        // Duplicate payment MUST throw DuplicateOperationException
        await expectLater(
          () => subRepo.markPeriodPaid(unpaid.id, accountId: tryAcc),
          throwsA(isA<DuplicateOperationException>()),
        );

        // Skipping an already paid period MUST throw DuplicateOperationException
        await expectLater(
          () => subRepo.skipPeriod(unpaid.id),
          throwsA(isA<DuplicateOperationException>()),
        );

        // Outcome summary reports it under subscriptionConfirmed
        final outcome = await recurringRepo.getOutcomeIndicatorSummary(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );
        expect(outcome.subscriptionConfirmed.tryMinor, 22999);
        expect(outcome.actualConfirmed.tryMinor, 22999);

        // Protected deletion blocks deleting subscription with paid periods
        await expectLater(
          () => subRepo.deleteSubscription(subId),
          throwsA(isA<ProtectedEntityException>()),
        );
      },
    );

    test(
      'Automatic mode posts auto_posted with isAutoEntry: true and transaction source subscription_auto idempotently',
      () async {
        final subId = await subRepo.createSubscription(
          name: 'Google One',
          amountMinor: 4999, // ₺49.99
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: tryAcc,
          recordingMode: 'automatic',
        );

        // First run: Mar 1 due -> auto_posted, Apr 1 -> upcoming
        final run1 = await subRepo.processDueBillingPeriods(
          now: DateTime(2026, 3, 10),
        );
        expect(run1, (periodsCreated: 2, autoPosted: 1));

        // Re-run on same day -> idempotent
        final run2 = await subRepo.processDueBillingPeriods(
          now: DateTime(2026, 3, 10),
        );
        expect(run2, (periodsCreated: 0, autoPosted: 0));

        final marPeriod = (await subRepo.getBillingHistory(
          subscriptionId: subId,
        )).firstWhere((p) => p.dueDate == DateTime(2026, 3, 1));
        expect(marPeriod.status, 'auto_posted');
        expect(marPeriod.isAutoEntry, isTrue);
        expect(marPeriod.transactionId, isNotNull);

        final tx =
            await (db.select(db.transactions)
                  ..where((t) => t.id.equals(marPeriod.transactionId!)))
                .getSingleOrNull();
        expect(tx!.source, 'subscription_auto');
        expect(tx.amountMinor, 4999);
        expect(
          await bankRepo.computeAccountBalanceMinor(tryAcc),
          500000 - 4999,
        );

        // Advance to Apr 2 -> promotes previously 'upcoming' Apr 1 period to 'auto_posted'
        final run3 = await subRepo.processDueBillingPeriods(
          now: DateTime(2026, 4, 2),
        );
        expect(run3.autoPosted, 1);

        final aprPeriod = (await subRepo.getBillingHistory(
          subscriptionId: subId,
        )).firstWhere((p) => p.dueDate == DateTime(2026, 4, 1));
        expect(aprPeriod.status, 'auto_posted');
        expect(aprPeriod.isAutoEntry, isTrue);
        expect(
          await bankRepo.computeAccountBalanceMinor(tryAcc),
          500000 - 4999 * 2,
        );
      },
    );

    test(
      'Skip period leaves balance untouched and currency mismatch is rejected',
      () async {
        final subId = await subRepo.createSubscription(
          name: 'iCloud',
          amountMinor: 299, // $2.99
          currency: CurrencyCode.usd,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: usdAcc,
        );

        await subRepo.processDueBillingPeriods(now: DateTime(2026, 3, 5));
        final unpaid = (await subRepo.getBillingHistory(
          subscriptionId: subId,
        )).firstWhere((p) => p.status == 'unpaid');

        // Currency mismatch on payment rejected
        await expectLater(
          () => subRepo.markPeriodPaid(unpaid.id, accountId: tryAcc),
          throwsA(isA<CurrencyMismatchException>()),
        );

        // Currency mismatch on create rejected
        await expectLater(
          () => subRepo.createSubscription(
            name: 'Bad Currency Sub',
            amountMinor: 500,
            currency: CurrencyCode.usd,
            billingFrequency: 'monthly',
            startDate: DateTime(2026, 3, 1),
            accountId: tryAcc,
          ),
          throwsA(isA<CurrencyMismatchException>()),
        );

        await subRepo.skipPeriod(unpaid.id, notes: 'Free promo month');
        final skipped = (await subRepo.getBillingHistory(
          subscriptionId: subId,
        )).firstWhere((p) => p.id == unpaid.id);
        expect(skipped.status, 'skipped');
        expect(skipped.transactionId, isNull);
        expect(await bankRepo.computeAccountBalanceMinor(usdAcc), 10000);

        // Subscription with only skipped/upcoming periods CAN be deleted
        await subRepo.deleteSubscription(subId);
        expect(await subRepo.getSubscriptionWithMeta(subId), isNull);
      },
    );
  });
}
