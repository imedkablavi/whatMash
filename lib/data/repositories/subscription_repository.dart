import 'dart:async';

import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../../core/recurrence/recurrence_calculator.dart';
import '../database/app_database.dart';

class SubscriptionPreset {
  const SubscriptionPreset({
    required this.name,
    required this.billingFrequency,
    required this.iconHint,
  });

  final String name;
  final String billingFrequency;
  final String iconHint;

  static const List<SubscriptionPreset> defaults = [
    SubscriptionPreset(
      name: 'Netflix',
      billingFrequency: 'monthly',
      iconHint: 'movie',
    ),
    SubscriptionPreset(
      name: 'Spotify',
      billingFrequency: 'monthly',
      iconHint: 'music_note',
    ),
    SubscriptionPreset(
      name: 'YouTube Premium',
      billingFrequency: 'monthly',
      iconHint: 'play_circle',
    ),
    SubscriptionPreset(
      name: 'iCloud',
      billingFrequency: 'monthly',
      iconHint: 'cloud',
    ),
    SubscriptionPreset(
      name: 'Google One',
      billingFrequency: 'monthly',
      iconHint: 'cloud_queue',
    ),
    SubscriptionPreset(
      name: 'Hosting',
      billingFrequency: 'monthly',
      iconHint: 'dns',
    ),
    SubscriptionPreset(
      name: 'Domain',
      billingFrequency: 'annual',
      iconHint: 'language',
    ),
  ];
}

class SubscriptionWithMeta {
  const SubscriptionWithMeta({
    required this.subscription,
    required this.monthlyEquivalentMinor,
    required this.annualEquivalentMinor,
    required this.equivalentFormula,
    this.bank,
    this.account,
    this.category,
    required this.periods,
  });

  final Subscription subscription;
  final int monthlyEquivalentMinor;
  final int annualEquivalentMinor;
  final String equivalentFormula;
  final Bank? bank;
  final Account? account;
  final Category? category;
  final List<SubscriptionBillingPeriod> periods;

  CurrencyCode get currency => CurrencyCode.fromCode(subscription.currency);
}

class SubscriptionIndicatorSummary {
  const SubscriptionIndicatorSummary({
    required this.activeCount,
    required this.monthlyCommitment,
    required this.annualCommitment,
    required this.paidInPeriod,
    required this.dueInPeriod,
    this.nextBillingDate,
    required this.upcomingPeriods,
    required this.unpaidPeriods,
  });

  final int activeCount;
  final CurrencyTotals monthlyCommitment;
  final CurrencyTotals annualCommitment;
  final CurrencyTotals paidInPeriod;
  final CurrencyTotals dueInPeriod;
  final DateTime? nextBillingDate;
  final List<SubscriptionBillingPeriod> upcomingPeriods;
  final List<SubscriptionBillingPeriod> unpaidPeriods;
}

class SubscriptionRepository {
  SubscriptionRepository(this._db);

  final AppDatabase _db;

  static const Set<String> _validStatuses = {'active', 'paused', 'cancelled'};

  static const Set<String> _validRecordingModes = {'confirmation', 'automatic'};

  // ---------------------------------------------------------------------------
  // CRUD
  // ---------------------------------------------------------------------------

  Stream<List<SubscriptionWithMeta>> watchSubscriptions({String? status}) {
    late final StreamController<List<SubscriptionWithMeta>> controller;
    List<Subscription>? subscriptions;
    List<Bank>? banks;
    List<Account>? accounts;
    List<Category>? categories;
    List<SubscriptionBillingPeriod>? periods;

    final subs = <StreamSubscription<Object?>>[];

    void emitIfReady() {
      if (controller.isClosed) return;
      if (subscriptions == null ||
          banks == null ||
          accounts == null ||
          categories == null ||
          periods == null) {
        return;
      }
      controller.add(
        _enrichSubscriptions(
          subscriptions: subscriptions!,
          banks: banks!,
          accounts: accounts!,
          categories: categories!,
          periods: periods!,
        ),
      );
    }

    controller = StreamController<List<SubscriptionWithMeta>>(
      onListen: () {
        final query = _db.select(_db.subscriptions)
          ..orderBy([
            (s) => OrderingTerm.asc(s.status),
            (s) => OrderingTerm.asc(s.nextBillingDate),
            (s) => OrderingTerm.asc(s.name),
          ]);
        if (status != null) {
          query.where((s) => s.status.equals(status));
        }

        subs.add(
          query.watch().listen((d) {
            subscriptions = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.banks).watch().listen((d) {
            banks = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.accounts).watch().listen((d) {
            accounts = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.categories).watch().listen((d) {
            categories = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          (_db.select(_db.subscriptionBillingPeriods)..orderBy([
                (p) => OrderingTerm.desc(p.dueDate),
                (p) => OrderingTerm.desc(p.id),
              ]))
              .watch()
              .listen((d) {
                periods = d;
                emitIfReady();
              }, onError: controller.addError),
        );
      },
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
        subs.clear();
      },
    );

    return controller.stream;
  }

  Future<List<SubscriptionWithMeta>> getSubscriptions({String? status}) async {
    final query = _db.select(_db.subscriptions)
      ..orderBy([
        (s) => OrderingTerm.asc(s.status),
        (s) => OrderingTerm.asc(s.nextBillingDate),
        (s) => OrderingTerm.asc(s.name),
      ]);
    if (status != null) {
      query.where((s) => s.status.equals(status));
    }

    final subscriptions = await query.get();
    if (subscriptions.isEmpty) return const [];

    final banks = await _db.select(_db.banks).get();
    final accounts = await _db.select(_db.accounts).get();
    final categories = await _db.select(_db.categories).get();
    final periods =
        await (_db.select(_db.subscriptionBillingPeriods)..orderBy([
              (p) => OrderingTerm.desc(p.dueDate),
              (p) => OrderingTerm.desc(p.id),
            ]))
            .get();

    return _enrichSubscriptions(
      subscriptions: subscriptions,
      banks: banks,
      accounts: accounts,
      categories: categories,
      periods: periods,
    );
  }

  Future<SubscriptionWithMeta?> getSubscriptionWithMeta(int id) async {
    final sub = await (_db.select(
      _db.subscriptions,
    )..where((s) => s.id.equals(id))).getSingleOrNull();
    if (sub == null) return null;

    final banks = await _db.select(_db.banks).get();
    final accounts = await _db.select(_db.accounts).get();
    final categories = await _db.select(_db.categories).get();
    final periods =
        await (_db.select(_db.subscriptionBillingPeriods)
              ..where((p) => p.subscriptionId.equals(id))
              ..orderBy([
                (p) => OrderingTerm.desc(p.dueDate),
                (p) => OrderingTerm.desc(p.id),
              ]))
            .get();

    return _enrichSubscriptions(
      subscriptions: [sub],
      banks: banks,
      accounts: accounts,
      categories: categories,
      periods: periods,
    ).first;
  }

  Stream<SubscriptionWithMeta?> watchSubscriptionWithMeta(int id) {
    late final StreamController<SubscriptionWithMeta?> controller;
    Subscription? sub;
    var subLoaded = false;
    List<Bank>? banks;
    List<Account>? accounts;
    List<Category>? categories;
    List<SubscriptionBillingPeriod>? periods;

    final subs = <StreamSubscription<Object?>>[];

    void emitIfReady() {
      if (controller.isClosed) return;
      if (!subLoaded ||
          banks == null ||
          accounts == null ||
          categories == null ||
          periods == null) {
        return;
      }
      if (sub == null) {
        controller.add(null);
        return;
      }
      controller.add(
        _enrichSubscriptions(
          subscriptions: [sub!],
          banks: banks!,
          accounts: accounts!,
          categories: categories!,
          periods: periods!,
        ).first,
      );
    }

    controller = StreamController<SubscriptionWithMeta?>(
      onListen: () {
        subs.add(
          (_db.select(
            _db.subscriptions,
          )..where((s) => s.id.equals(id))).watchSingleOrNull().listen((d) {
            sub = d;
            subLoaded = true;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.banks).watch().listen((d) {
            banks = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.accounts).watch().listen((d) {
            accounts = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.categories).watch().listen((d) {
            categories = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          (_db.select(_db.subscriptionBillingPeriods)
                ..where((p) => p.subscriptionId.equals(id))
                ..orderBy([
                  (p) => OrderingTerm.desc(p.dueDate),
                  (p) => OrderingTerm.desc(p.id),
                ]))
              .watch()
              .listen((d) {
                periods = d;
                emitIfReady();
              }, onError: controller.addError),
        );
      },
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
        subs.clear();
      },
    );

    return controller.stream;
  }

  Future<int> createSubscription({
    required String name,
    required int amountMinor,
    required CurrencyCode currency,
    required String billingFrequency,
    int? customIntervalDays,
    required DateTime startDate,
    DateTime? nextBillingDate,
    int? accountId,
    int? categoryId,
    String status = 'active',
    String recordingMode = 'confirmation',
    bool reminderEnabled = true,
    int reminderDaysBefore = 2,
    String? notes,
  }) async {
    final trimmedName = name.trim();
    final normalizedStart = RecurrenceCalculator.dateOnly(startDate);
    final normalizedNext = nextBillingDate != null
        ? RecurrenceCalculator.dateOnly(nextBillingDate)
        : normalizedStart;

    await _validateSubscriptionFields(
      name: trimmedName,
      amountMinor: amountMinor,
      currency: currency,
      billingFrequency: billingFrequency,
      customIntervalDays: customIntervalDays,
      accountId: accountId,
      categoryId: categoryId,
      status: status,
      recordingMode: recordingMode,
      reminderDaysBefore: reminderDaysBefore,
    );

    final now = DateTime.now();
    return _db
        .into(_db.subscriptions)
        .insert(
          SubscriptionsCompanion.insert(
            name: trimmedName,
            amountMinor: amountMinor,
            currency: currency.code,
            billingFrequency: billingFrequency,
            customIntervalDays: Value(
              billingFrequency == 'custom' ? customIntervalDays : null,
            ),
            startDate: normalizedStart,
            nextBillingDate: normalizedNext,
            accountId: Value(accountId),
            categoryId: Value(categoryId),
            status: Value(status),
            recordingMode: Value(recordingMode),
            reminderEnabled: Value(reminderEnabled),
            reminderDaysBefore: Value(reminderDaysBefore),
            notes: Value(_normalizeNullable(notes)),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> updateSubscription({
    required int id,
    String? name,
    int? amountMinor,
    CurrencyCode? currency,
    String? billingFrequency,
    int? customIntervalDays,
    DateTime? startDate,
    DateTime? nextBillingDate,
    DateTime? cancellationDate,
    bool clearCancellationDate = false,
    int? accountId,
    bool clearAccount = false,
    int? categoryId,
    bool clearCategory = false,
    String? status,
    String? recordingMode,
    bool? reminderEnabled,
    int? reminderDaysBefore,
    String? notes,
    bool clearNotes = false,
  }) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.subscriptions,
      )..where((s) => s.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Subscription not found (id=$id).');
      }

      final effName = (name ?? existing.name).trim();
      final effAmount = amountMinor ?? existing.amountMinor;
      final effCurrency = currency ?? CurrencyCode.fromCode(existing.currency);
      final effFreq = billingFrequency ?? existing.billingFrequency;
      final effCustomDays = effFreq == 'custom'
          ? (customIntervalDays ?? existing.customIntervalDays)
          : null;
      final effStart = startDate != null
          ? RecurrenceCalculator.dateOnly(startDate)
          : existing.startDate;
      final effNext = nextBillingDate != null
          ? RecurrenceCalculator.dateOnly(nextBillingDate)
          : existing.nextBillingDate;
      final effCancel = clearCancellationDate
          ? null
          : (cancellationDate != null
                ? RecurrenceCalculator.dateOnly(cancellationDate)
                : existing.cancellationDate);
      final effAccountId = clearAccount
          ? null
          : (accountId ?? existing.accountId);
      final effCategoryId = clearCategory
          ? null
          : (categoryId ?? existing.categoryId);
      final effStatus = status ?? existing.status;
      final effMode = recordingMode ?? existing.recordingMode;
      final effReminderEnabled = reminderEnabled ?? existing.reminderEnabled;
      final effReminderDays = reminderDaysBefore ?? existing.reminderDaysBefore;

      await _validateSubscriptionFields(
        name: effName,
        amountMinor: effAmount,
        currency: effCurrency,
        billingFrequency: effFreq,
        customIntervalDays: effCustomDays,
        accountId: effAccountId,
        categoryId: effCategoryId,
        status: effStatus,
        recordingMode: effMode,
        reminderDaysBefore: effReminderDays,
      );

      await (_db.update(
        _db.subscriptions,
      )..where((s) => s.id.equals(id))).write(
        SubscriptionsCompanion(
          name: Value(effName),
          amountMinor: Value(effAmount),
          currency: Value(effCurrency.code),
          billingFrequency: Value(effFreq),
          customIntervalDays: Value(effCustomDays),
          startDate: Value(effStart),
          nextBillingDate: Value(effNext),
          cancellationDate: Value(effCancel),
          accountId: Value(effAccountId),
          categoryId: Value(effCategoryId),
          status: Value(effStatus),
          recordingMode: Value(effMode),
          reminderEnabled: Value(effReminderEnabled),
          reminderDaysBefore: Value(effReminderDays),
          notes: clearNotes
              ? const Value(null)
              : (notes != null
                    ? Value(_normalizeNullable(notes))
                    : const Value.absent()),
          updatedAt: Value(DateTime.now()),
        ),
      );
    });
  }

  Future<void> pauseSubscription(int id) =>
      updateSubscription(id: id, status: 'paused');

  Future<void> resumeSubscription(int id) =>
      updateSubscription(id: id, status: 'active', clearCancellationDate: true);

  Future<void> cancelSubscription(int id, {DateTime? cancellationDate}) =>
      updateSubscription(
        id: id,
        status: 'cancelled',
        cancellationDate: cancellationDate ?? DateTime.now(),
      );

  Future<void> deleteSubscription(int id) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.subscriptions,
      )..where((s) => s.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Subscription not found (id=$id).');
      }

      final settled =
          await (_db.select(_db.subscriptionBillingPeriods)
                ..where(
                  (p) =>
                      p.subscriptionId.equals(id) &
                      (p.status.equals('paid') |
                          p.status.equals('auto_posted')),
                )
                ..limit(1))
              .getSingleOrNull();
      if (settled != null) {
        throw ProtectedEntityException(
          'Cannot delete subscription "${existing.name}" because it has paid or auto-posted billing periods. Cancel it instead.',
          code: 'subscription_has_paid_periods',
        );
      }

      await (_db.delete(
        _db.subscriptionBillingPeriods,
      )..where((p) => p.subscriptionId.equals(id))).go();
      await (_db.delete(_db.subscriptions)..where((s) => s.id.equals(id))).go();
    });
  }

  // ---------------------------------------------------------------------------
  // Billing Period Engine (Idempotent Catch-up & Lookahead)
  // ---------------------------------------------------------------------------

  Future<({int periodsCreated, int autoPosted})> processDueBillingPeriods({
    DateTime? now,
    int upcomingLookaheadDays = 30,
  }) async {
    final effectiveNow = now ?? DateTime.now();
    final today = RecurrenceCalculator.dateOnly(effectiveNow);
    final lookaheadLimit = DateTime(
      today.year,
      today.month,
      today.day + (upcomingLookaheadDays < 0 ? 0 : upcomingLookaheadDays),
    );

    var periodsCreated = 0;
    var autoPosted = 0;

    final activeSubs = await (_db.select(
      _db.subscriptions,
    )..where((s) => s.status.equals('active'))).get();

    for (final sub in activeSubs) {
      final result = await _processSingleSubscription(
        sub: sub,
        today: today,
        lookaheadLimit: lookaheadLimit,
        effectiveNow: effectiveNow,
      );
      periodsCreated += result.periodsCreated;
      autoPosted += result.autoPosted;
    }

    return (periodsCreated: periodsCreated, autoPosted: autoPosted);
  }

  Future<({int periodsCreated, int autoPosted})> _processSingleSubscription({
    required Subscription sub,
    required DateTime today,
    required DateTime lookaheadLimit,
    required DateTime effectiveNow,
  }) async {
    var periodsCreated = 0;
    var autoPosted = 0;
    final anchorDay = sub.startDate.day;

    await _db.transaction(() async {
      final canAutoPost =
          sub.recordingMode == 'automatic' && sub.accountId != null;

      if (canAutoPost) {
        final account = await (_db.select(
          _db.accounts,
        )..where((a) => a.id.equals(sub.accountId!))).getSingleOrNull();
        if (account == null) {
          throw ValidationException('Account not found (id=${sub.accountId}).');
        }
        if (account.currency != sub.currency) {
          throw CurrencyMismatchException(
            'Subscription currency (${sub.currency}) does not match account currency (${account.currency}).',
          );
        }
      }

      // 1. Promote any previously created 'upcoming' periods that are now due.
      final upcomingDuePeriods =
          await (_db.select(_db.subscriptionBillingPeriods)..where(
                (p) =>
                    p.subscriptionId.equals(sub.id) &
                    p.status.equals('upcoming'),
              ))
              .get();

      for (final period in upcomingDuePeriods) {
        final periodDue = RecurrenceCalculator.dateOnly(period.dueDate);
        if (periodDue.isAfter(today)) continue;

        if (canAutoPost) {
          final insertedTx = await _autoPostPeriodTransaction(
            sub: sub,
            key: period.idempotencyKey,
            dueDate: periodDue,
            amountMinor: period.amountMinor,
            effectiveNow: effectiveNow,
          );
          await (_db.update(
            _db.subscriptionBillingPeriods,
          )..where((p) => p.id.equals(period.id))).write(
            SubscriptionBillingPeriodsCompanion(
              status: const Value('auto_posted'),
              transactionId: Value(insertedTx.txId),
              isAutoEntry: const Value(true),
              paidAt: Value(periodDue),
            ),
          );
          if (insertedTx.createdNew) {
            autoPosted++;
          }
        } else {
          await (_db.update(
            _db.subscriptionBillingPeriods,
          )..where((p) => p.id.equals(period.id))).write(
            const SubscriptionBillingPeriodsCompanion(
              status: Value('unpaid'),
              isAutoEntry: Value(false),
            ),
          );
        }
      }

      // 2. Process all due dates from sub.nextBillingDate up to today.
      var cursor = RecurrenceCalculator.dateOnly(sub.nextBillingDate);
      var advanced = false;
      var steps = 0;

      while (!cursor.isAfter(today) && steps < 120) {
        final key = RecurrenceCalculator.subscriptionIdempotencyKey(
          sub.id,
          cursor,
        );
        final periodEnd = RecurrenceCalculator.billingPeriodEnd(
          periodStart: cursor,
          billingFrequency: sub.billingFrequency,
          anchorDay: anchorDay,
          customIntervalDays: sub.customIntervalDays,
        );

        final existing = await (_db.select(
          _db.subscriptionBillingPeriods,
        )..where((p) => p.idempotencyKey.equals(key))).getSingleOrNull();

        if (existing == null) {
          if (canAutoPost) {
            final insertedTx = await _autoPostPeriodTransaction(
              sub: sub,
              key: key,
              dueDate: cursor,
              amountMinor: sub.amountMinor,
              effectiveNow: effectiveNow,
            );
            await _db
                .into(_db.subscriptionBillingPeriods)
                .insert(
                  SubscriptionBillingPeriodsCompanion.insert(
                    subscriptionId: sub.id,
                    periodStart: cursor,
                    periodEnd: periodEnd,
                    dueDate: cursor,
                    amountMinor: sub.amountMinor,
                    currency: sub.currency,
                    status: const Value('auto_posted'),
                    transactionId: Value(insertedTx.txId),
                    idempotencyKey: key,
                    isAutoEntry: const Value(true),
                    paidAt: Value(cursor),
                    notes: Value(_normalizeNullable(sub.notes)),
                    createdAt: Value(effectiveNow),
                  ),
                );
            periodsCreated++;
            if (insertedTx.createdNew) {
              autoPosted++;
            }
          } else {
            await _db
                .into(_db.subscriptionBillingPeriods)
                .insert(
                  SubscriptionBillingPeriodsCompanion.insert(
                    subscriptionId: sub.id,
                    periodStart: cursor,
                    periodEnd: periodEnd,
                    dueDate: cursor,
                    amountMinor: sub.amountMinor,
                    currency: sub.currency,
                    status: const Value('unpaid'),
                    transactionId: const Value(null),
                    idempotencyKey: key,
                    isAutoEntry: const Value(false),
                    notes: Value(_normalizeNullable(sub.notes)),
                    createdAt: Value(effectiveNow),
                  ),
                );
            periodsCreated++;
          }
        }

        cursor = RecurrenceCalculator.nextBillingDate(
          current: cursor,
          billingFrequency: sub.billingFrequency,
          anchorDay: anchorDay,
          customIntervalDays: sub.customIntervalDays,
        );
        advanced = true;
        steps++;
      }

      if (advanced) {
        await (_db.update(
          _db.subscriptions,
        )..where((s) => s.id.equals(sub.id))).write(
          SubscriptionsCompanion(
            nextBillingDate: Value(cursor),
            updatedAt: Value(effectiveNow),
          ),
        );
      }

      // 3. Ensure an 'upcoming' period exists if nextBillingDate is within lookahead.
      if (cursor.isAfter(today) && !cursor.isAfter(lookaheadLimit)) {
        final upcomingKey = RecurrenceCalculator.subscriptionIdempotencyKey(
          sub.id,
          cursor,
        );
        final existingUpcoming =
            await (_db.select(_db.subscriptionBillingPeriods)
                  ..where((p) => p.idempotencyKey.equals(upcomingKey)))
                .getSingleOrNull();

        if (existingUpcoming == null) {
          final periodEnd = RecurrenceCalculator.billingPeriodEnd(
            periodStart: cursor,
            billingFrequency: sub.billingFrequency,
            anchorDay: anchorDay,
            customIntervalDays: sub.customIntervalDays,
          );
          await _db
              .into(_db.subscriptionBillingPeriods)
              .insert(
                SubscriptionBillingPeriodsCompanion.insert(
                  subscriptionId: sub.id,
                  periodStart: cursor,
                  periodEnd: periodEnd,
                  dueDate: cursor,
                  amountMinor: sub.amountMinor,
                  currency: sub.currency,
                  status: const Value('upcoming'),
                  transactionId: const Value(null),
                  idempotencyKey: upcomingKey,
                  isAutoEntry: const Value(false),
                  notes: Value(_normalizeNullable(sub.notes)),
                  createdAt: Value(effectiveNow),
                ),
              );
          periodsCreated++;
        }
      }
    });

    return (periodsCreated: periodsCreated, autoPosted: autoPosted);
  }

  Future<({int txId, bool createdNew})> _autoPostPeriodTransaction({
    required Subscription sub,
    required String key,
    required DateTime dueDate,
    required int amountMinor,
    required DateTime effectiveNow,
  }) async {
    final existingTx = await (_db.select(
      _db.transactions,
    )..where((t) => t.dedupeKey.equals(key))).getSingleOrNull();
    if (existingTx != null) {
      return (txId: existingTx.id, createdNew: false);
    }

    final txId = await _db
        .into(_db.transactions)
        .insert(
          TransactionsCompanion.insert(
            type: 'expense',
            accountId: sub.accountId!,
            categoryId: Value(sub.categoryId),
            amountMinor: amountMinor,
            currency: sub.currency,
            description: Value(sub.name),
            date: dueDate,
            notes: Value(_normalizeNullable(sub.notes)),
            source: const Value('subscription_auto'),
            dedupeKey: Value(key),
            createdAt: Value(effectiveNow),
            updatedAt: Value(effectiveNow),
          ),
        );
    return (txId: txId, createdNew: true);
  }

  Future<int> markPeriodPaid(
    int periodId, {
    required int accountId,
    int? amountMinor,
    DateTime? paidAt,
    String? notes,
  }) async {
    return _db.transaction(() async {
      final period = await (_db.select(
        _db.subscriptionBillingPeriods,
      )..where((p) => p.id.equals(periodId))).getSingleOrNull();
      if (period == null) {
        throw ValidationException(
          'Subscription billing period not found (id=$periodId).',
        );
      }
      if (period.status == 'paid' || period.status == 'auto_posted') {
        throw DuplicateOperationException(
          'Billing period id=$periodId is already settled (status: ${period.status}).',
          code: 'period_already_paid',
        );
      }

      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException('Account not found (id=$accountId).');
      }
      if (account.currency != period.currency) {
        throw CurrencyMismatchException(
          'Subscription currency (${period.currency}) does not match account currency (${account.currency}).',
        );
      }

      final effAmount = amountMinor ?? period.amountMinor;
      if (effAmount <= 0) {
        throw const ValidationException('Amount must be greater than zero.');
      }

      final existingTx =
          await (_db.select(_db.transactions)
                ..where((t) => t.dedupeKey.equals(period.idempotencyKey)))
              .getSingleOrNull();
      if (existingTx != null) {
        throw const DuplicateOperationException(
          'A transaction for this billing period already exists.',
          code: 'duplicate_subscription_tx',
        );
      }

      final sub = await (_db.select(
        _db.subscriptions,
      )..where((s) => s.id.equals(period.subscriptionId))).getSingleOrNull();

      final now = DateTime.now();
      final effectivePaidAt = paidAt != null
          ? RecurrenceCalculator.dateOnly(paidAt)
          : now;
      final effectiveNotes = notes != null
          ? _normalizeNullable(notes)
          : _normalizeNullable(period.notes);

      final txId = await _db
          .into(_db.transactions)
          .insert(
            TransactionsCompanion.insert(
              type: 'expense',
              accountId: accountId,
              categoryId: Value(sub?.categoryId),
              amountMinor: effAmount,
              currency: period.currency,
              description: Value(sub?.name ?? ''),
              date: effectivePaidAt,
              notes: Value(effectiveNotes),
              source: const Value('subscription_confirmed'),
              dedupeKey: Value(period.idempotencyKey),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );

      await (_db.update(
        _db.subscriptionBillingPeriods,
      )..where((p) => p.id.equals(periodId))).write(
        SubscriptionBillingPeriodsCompanion(
          amountMinor: Value(effAmount),
          status: const Value('paid'),
          transactionId: Value(txId),
          isAutoEntry: const Value(false),
          paidAt: Value(effectivePaidAt),
          notes: Value(effectiveNotes),
        ),
      );

      return txId;
    });
  }

  Future<void> skipPeriod(int periodId, {String? notes}) async {
    await _db.transaction(() async {
      final period = await (_db.select(
        _db.subscriptionBillingPeriods,
      )..where((p) => p.id.equals(periodId))).getSingleOrNull();
      if (period == null) {
        throw ValidationException(
          'Subscription billing period not found (id=$periodId).',
        );
      }
      if (period.status != 'upcoming' && period.status != 'unpaid') {
        throw DuplicateOperationException(
          'Only upcoming or unpaid billing periods can be skipped (current status: ${period.status}).',
          code: 'period_already_resolved',
        );
      }

      await (_db.update(
        _db.subscriptionBillingPeriods,
      )..where((p) => p.id.equals(periodId))).write(
        SubscriptionBillingPeriodsCompanion(
          status: const Value('skipped'),
          notes: notes != null
              ? Value(_normalizeNullable(notes))
              : const Value.absent(),
        ),
      );
    });
  }

  // ---------------------------------------------------------------------------
  // History & Indicator Summary
  // ---------------------------------------------------------------------------

  Future<List<SubscriptionBillingPeriod>> getBillingHistory({
    int? subscriptionId,
    CurrencyCode? currency,
  }) {
    final query = _db.select(_db.subscriptionBillingPeriods)
      ..orderBy([
        (p) => OrderingTerm.desc(p.dueDate),
        (p) => OrderingTerm.desc(p.id),
      ]);
    if (subscriptionId != null) {
      query.where((p) => p.subscriptionId.equals(subscriptionId));
    }
    if (currency != null) {
      query.where((p) => p.currency.equals(currency.code));
    }
    return query.get();
  }

  Stream<List<SubscriptionBillingPeriod>> watchBillingHistory({
    int? subscriptionId,
    CurrencyCode? currency,
  }) {
    final query = _db.select(_db.subscriptionBillingPeriods)
      ..orderBy([
        (p) => OrderingTerm.desc(p.dueDate),
        (p) => OrderingTerm.desc(p.id),
      ]);
    if (subscriptionId != null) {
      query.where((p) => p.subscriptionId.equals(subscriptionId));
    }
    if (currency != null) {
      query.where((p) => p.currency.equals(currency.code));
    }
    return query.watch();
  }

  Future<SubscriptionIndicatorSummary> getSubscriptionIndicatorSummary({
    required DateTime start,
    required DateTime end,
    CurrencyCode? currency,
  }) async {
    final allSubs = await _db.select(_db.subscriptions).get();

    var activeCount = 0;
    var monthlyCommitment = const CurrencyTotals();
    var annualCommitment = const CurrencyTotals();
    DateTime? nextBillingDate;

    for (final sub in allSubs) {
      if (sub.status != 'active') continue;
      final curr = CurrencyCode.fromCode(sub.currency);
      if (currency != null && curr != currency) continue;

      activeCount++;
      monthlyCommitment = monthlyCommitment.add(
        curr,
        RecurrenceCalculator.monthlyEquivalentMinor(
          amountMinor: sub.amountMinor,
          billingFrequency: sub.billingFrequency,
          customIntervalDays: sub.customIntervalDays,
        ),
      );
      annualCommitment = annualCommitment.add(
        curr,
        RecurrenceCalculator.annualEquivalentMinor(
          amountMinor: sub.amountMinor,
          billingFrequency: sub.billingFrequency,
          customIntervalDays: sub.customIntervalDays,
        ),
      );

      final due = RecurrenceCalculator.dateOnly(sub.nextBillingDate);
      if (nextBillingDate == null || due.isBefore(nextBillingDate)) {
        nextBillingDate = due;
      }
    }

    final startDay = RecurrenceCalculator.dateOnly(start);
    final endDay = RecurrenceCalculator.dateOnly(end);

    final periodsQuery = _db.select(_db.subscriptionBillingPeriods)
      ..orderBy([
        (p) => OrderingTerm.asc(p.dueDate),
        (p) => OrderingTerm.asc(p.id),
      ]);
    if (currency != null) {
      periodsQuery.where((p) => p.currency.equals(currency.code));
    }
    final allPeriods = await periodsQuery.get();

    var paidInPeriod = const CurrencyTotals();
    var dueInPeriod = const CurrencyTotals();
    final upcomingPeriods = <SubscriptionBillingPeriod>[];
    final unpaidPeriods = <SubscriptionBillingPeriod>[];

    for (final p in allPeriods) {
      final dueDay = RecurrenceCalculator.dateOnly(p.dueDate);
      if (dueDay.isBefore(startDay) || dueDay.isAfter(endDay)) continue;

      final curr = CurrencyCode.fromCode(p.currency);
      if (p.status == 'paid' || p.status == 'auto_posted') {
        paidInPeriod = paidInPeriod.add(curr, p.amountMinor);
      } else if (p.status == 'upcoming') {
        dueInPeriod = dueInPeriod.add(curr, p.amountMinor);
        upcomingPeriods.add(p);
      } else if (p.status == 'unpaid') {
        dueInPeriod = dueInPeriod.add(curr, p.amountMinor);
        unpaidPeriods.add(p);
      }
    }

    return SubscriptionIndicatorSummary(
      activeCount: activeCount,
      monthlyCommitment: monthlyCommitment,
      annualCommitment: annualCommitment,
      paidInPeriod: paidInPeriod,
      dueInPeriod: dueInPeriod,
      nextBillingDate: nextBillingDate,
      upcomingPeriods: upcomingPeriods,
      unpaidPeriods: unpaidPeriods,
    );
  }

  // ---------------------------------------------------------------------------
  // Internal Helpers
  // ---------------------------------------------------------------------------

  List<SubscriptionWithMeta> _enrichSubscriptions({
    required List<Subscription> subscriptions,
    required List<Bank> banks,
    required List<Account> accounts,
    required List<Category> categories,
    required List<SubscriptionBillingPeriod> periods,
  }) {
    final bankMap = {for (final b in banks) b.id: b};
    final accountMap = {for (final a in accounts) a.id: a};
    final categoryMap = {for (final c in categories) c.id: c};
    final periodsBySub = <int, List<SubscriptionBillingPeriod>>{};
    for (final p in periods) {
      periodsBySub.putIfAbsent(p.subscriptionId, () => []).add(p);
    }

    return subscriptions.map((sub) {
      final account = sub.accountId != null ? accountMap[sub.accountId!] : null;
      return SubscriptionWithMeta(
        subscription: sub,
        monthlyEquivalentMinor: RecurrenceCalculator.monthlyEquivalentMinor(
          amountMinor: sub.amountMinor,
          billingFrequency: sub.billingFrequency,
          customIntervalDays: sub.customIntervalDays,
        ),
        annualEquivalentMinor: RecurrenceCalculator.annualEquivalentMinor(
          amountMinor: sub.amountMinor,
          billingFrequency: sub.billingFrequency,
          customIntervalDays: sub.customIntervalDays,
        ),
        equivalentFormula: RecurrenceCalculator.monthlyEquivalentFormula(
          billingFrequency: sub.billingFrequency,
          customIntervalDays: sub.customIntervalDays,
        ),
        bank: account != null ? bankMap[account.bankId] : null,
        account: account,
        category: sub.categoryId != null ? categoryMap[sub.categoryId!] : null,
        periods: periodsBySub[sub.id] ?? const [],
      );
    }).toList();
  }

  Future<void> _validateSubscriptionFields({
    required String name,
    required int amountMinor,
    required CurrencyCode currency,
    required String billingFrequency,
    required int? customIntervalDays,
    required int? accountId,
    required int? categoryId,
    required String status,
    required String recordingMode,
    required int reminderDaysBefore,
  }) async {
    if (name.isEmpty) {
      throw const ValidationException('Subscription name cannot be empty.');
    }
    if (amountMinor <= 0) {
      throw const ValidationException('Amount must be greater than zero.');
    }
    if (!RecurrenceCalculator.subscriptionFrequencies.contains(
      billingFrequency,
    )) {
      throw ValidationException(
        'Invalid subscription billing frequency: $billingFrequency',
      );
    }
    if (billingFrequency == 'custom' &&
        (customIntervalDays == null || customIntervalDays <= 0)) {
      throw const ValidationException(
        'Custom interval days must be greater than zero.',
      );
    }
    if (!_validStatuses.contains(status)) {
      throw ValidationException('Invalid subscription status: $status');
    }
    if (!_validRecordingModes.contains(recordingMode)) {
      throw ValidationException('Invalid recording mode: $recordingMode');
    }
    if (reminderDaysBefore < 0) {
      throw const ValidationException(
        'Reminder days before cannot be negative.',
      );
    }

    if (accountId != null) {
      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException('Account not found (id=$accountId).');
      }
      if (account.currency != currency.code) {
        throw CurrencyMismatchException(
          'Subscription currency (${currency.code}) does not match account currency (${account.currency}).',
        );
      }
    }

    if (categoryId != null) {
      final category = await (_db.select(
        _db.categories,
      )..where((c) => c.id.equals(categoryId))).getSingleOrNull();
      if (category == null) {
        throw ValidationException('Category not found (id=$categoryId).');
      }
    }
  }

  String? _normalizeNullable(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
