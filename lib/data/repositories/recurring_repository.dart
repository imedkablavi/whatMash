import 'dart:async';

import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../../core/recurrence/recurrence_calculator.dart';
import '../database/app_database.dart';
import 'transaction_repository.dart';

class RecurringRuleWithMeta {
  const RecurringRuleWithMeta({
    required this.id,
    required this.kind,
    required this.name,
    required this.amountMinor,
    required this.currency,
    required this.frequency,
    this.customIntervalDays,
    this.dayOfMonth,
    required this.accountId,
    this.categoryId,
    required this.recordingMode,
    required this.status,
    required this.startDate,
    required this.nextScheduledDate,
    this.lastGeneratedDate,
    required this.reminderDaysBefore,
    this.notes,
    this.bank,
    this.account,
    this.category,
    required this.occurrenceCount,
  });

  final int id;

  /// Either `'income'` or `'expense'`.
  final String kind;
  final String name;
  final int amountMinor;
  final CurrencyCode currency;
  final String frequency;
  final int? customIntervalDays;
  final int? dayOfMonth;
  final int accountId;
  final int? categoryId;
  final String recordingMode;
  final String status;
  final DateTime startDate;
  final DateTime nextScheduledDate;
  final DateTime? lastGeneratedDate;
  final int reminderDaysBefore;
  final String? notes;
  final Bank? bank;
  final Account? account;
  final Category? category;
  final int occurrenceCount;
}

class IncomeIndicatorSummary {
  const IncomeIndicatorSummary({
    required this.actualReceived,
    required this.recurringReceived,
    required this.oneTimeReceived,
    required this.expectedUpcoming,
    required this.pendingCount,
    required this.incomeHistory,
    required this.pendingOccurrences,
  });

  final CurrencyTotals actualReceived;
  final CurrencyTotals recurringReceived;
  final CurrencyTotals oneTimeReceived;
  final CurrencyTotals expectedUpcoming;
  final int pendingCount;
  final List<Transaction> incomeHistory;
  final List<RecurringOccurrence> pendingOccurrences;
}

class OutcomeIndicatorSummary {
  const OutcomeIndicatorSummary({
    required this.actualConfirmed,
    required this.recurringConfirmed,
    required this.oneTimeConfirmed,
    required this.subscriptionConfirmed,
    required this.expectedUpcoming,
    required this.pendingCount,
    required this.expenseHistory,
    required this.pendingOccurrences,
  });

  final CurrencyTotals actualConfirmed;
  final CurrencyTotals recurringConfirmed;
  final CurrencyTotals oneTimeConfirmed;
  final CurrencyTotals subscriptionConfirmed;
  final CurrencyTotals expectedUpcoming;
  final int pendingCount;
  final List<Transaction> expenseHistory;
  final List<RecurringOccurrence> pendingOccurrences;
}

class RecurringRepository {
  RecurringRepository(this._db) : _txRepo = TransactionRepository(_db);

  final AppDatabase _db;
  final TransactionRepository _txRepo;

  static const Set<String> _validRecordingModes = {'automatic', 'confirmation'};

  static const Set<String> _validStatuses = {'active', 'paused', 'stopped'};

  static const Set<String> _recurringSources = {
    'recurring_auto',
    'recurring_confirmed',
  };

  static const Set<String> _subscriptionSources = {
    'subscription_auto',
    'subscription_confirmed',
  };

  // ---------------------------------------------------------------------------
  // Recurring Income Rules CRUD
  // ---------------------------------------------------------------------------

  Stream<List<RecurringRuleWithMeta>> watchIncomeRules() =>
      _watchRulesByKind('income');

  Future<List<RecurringRuleWithMeta>> getIncomeRules() =>
      _getRulesByKind('income');

  Future<RecurringRuleWithMeta?> getIncomeRuleById(int id) async {
    final rule = await (_db.select(
      _db.recurringIncomeRules,
    )..where((r) => r.id.equals(id))).getSingleOrNull();
    if (rule == null) return null;
    final list = await _enrichIncomeRules([rule]);
    return list.isEmpty ? null : list.first;
  }

  Future<int> createIncomeRule({
    required String name,
    required int amountMinor,
    required CurrencyCode currency,
    required String frequency,
    int? customIntervalDays,
    int? dayOfMonth,
    required int accountId,
    int? categoryId,
    String recordingMode = 'confirmation',
    String status = 'active',
    required DateTime startDate,
    DateTime? nextScheduledDate,
    int reminderDaysBefore = 1,
    String? notes,
  }) async {
    final trimmed = name.trim();
    final normalizedStart = RecurrenceCalculator.dateOnly(startDate);
    final normalizedNext = nextScheduledDate != null
        ? RecurrenceCalculator.dateOnly(nextScheduledDate)
        : normalizedStart;
    final effectiveDay = _resolveDayOfMonth(
      frequency: frequency,
      dayOfMonth: dayOfMonth,
      fallbackDate: normalizedStart,
    );

    await _validateRuleFields(
      name: trimmed,
      amountMinor: amountMinor,
      currency: currency,
      frequency: frequency,
      customIntervalDays: customIntervalDays,
      dayOfMonth: effectiveDay,
      accountId: accountId,
      categoryId: categoryId,
      recordingMode: recordingMode,
      status: status,
      reminderDaysBefore: reminderDaysBefore,
    );

    final now = DateTime.now();
    return _db
        .into(_db.recurringIncomeRules)
        .insert(
          RecurringIncomeRulesCompanion.insert(
            name: trimmed,
            amountMinor: amountMinor,
            currency: currency.code,
            frequency: frequency,
            customIntervalDays: Value(
              frequency == 'custom' ? customIntervalDays : null,
            ),
            dayOfMonth: Value(effectiveDay),
            accountId: accountId,
            categoryId: Value(categoryId),
            recordingMode: Value(recordingMode),
            status: Value(status),
            startDate: normalizedStart,
            nextScheduledDate: normalizedNext,
            reminderDaysBefore: Value(reminderDaysBefore),
            notes: Value(_normalizeNullable(notes)),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> updateIncomeRule({
    required int id,
    String? name,
    int? amountMinor,
    CurrencyCode? currency,
    String? frequency,
    int? customIntervalDays,
    int? dayOfMonth,
    int? accountId,
    int? categoryId,
    bool clearCategory = false,
    String? recordingMode,
    String? status,
    DateTime? startDate,
    DateTime? nextScheduledDate,
    int? reminderDaysBefore,
    String? notes,
    bool clearNotes = false,
  }) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.recurringIncomeRules,
      )..where((r) => r.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Recurring income rule not found (id=$id).');
      }

      final effName = (name ?? existing.name).trim();
      final effAmount = amountMinor ?? existing.amountMinor;
      final effCurrency = currency ?? CurrencyCode.fromCode(existing.currency);
      final effFreq = frequency ?? existing.frequency;
      final effCustomDays = effFreq == 'custom'
          ? (customIntervalDays ?? existing.customIntervalDays)
          : null;
      final effAccountId = accountId ?? existing.accountId;
      final effCategoryId = clearCategory
          ? null
          : (categoryId ?? existing.categoryId);
      final effMode = recordingMode ?? existing.recordingMode;
      final effStatus = status ?? existing.status;
      final effStart = startDate != null
          ? RecurrenceCalculator.dateOnly(startDate)
          : existing.startDate;
      final effNext = nextScheduledDate != null
          ? RecurrenceCalculator.dateOnly(nextScheduledDate)
          : existing.nextScheduledDate;
      final effDay = effFreq == 'monthly'
          ? (dayOfMonth ?? existing.dayOfMonth ?? effStart.day)
          : null;
      final effReminder = reminderDaysBefore ?? existing.reminderDaysBefore;

      await _validateRuleFields(
        name: effName,
        amountMinor: effAmount,
        currency: effCurrency,
        frequency: effFreq,
        customIntervalDays: effCustomDays,
        dayOfMonth: effDay,
        accountId: effAccountId,
        categoryId: effCategoryId,
        recordingMode: effMode,
        status: effStatus,
        reminderDaysBefore: effReminder,
      );

      await (_db.update(
        _db.recurringIncomeRules,
      )..where((r) => r.id.equals(id))).write(
        RecurringIncomeRulesCompanion(
          name: Value(effName),
          amountMinor: Value(effAmount),
          currency: Value(effCurrency.code),
          frequency: Value(effFreq),
          customIntervalDays: Value(effCustomDays),
          dayOfMonth: Value(effDay),
          accountId: Value(effAccountId),
          categoryId: Value(effCategoryId),
          recordingMode: Value(effMode),
          status: Value(effStatus),
          startDate: Value(effStart),
          nextScheduledDate: Value(effNext),
          reminderDaysBefore: Value(effReminder),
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

  Future<void> setIncomeRuleStatus(int id, String status) {
    if (!_validStatuses.contains(status)) {
      throw ValidationException('Invalid recurring rule status: $status');
    }
    return updateIncomeRule(id: id, status: status);
  }

  Future<void> deleteIncomeRule(int id) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.recurringIncomeRules,
      )..where((r) => r.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Recurring income rule not found (id=$id).');
      }

      await _deleteRuleOccurrencesIfUnposted(
        ruleKind: 'income',
        ruleId: id,
        ruleName: existing.name,
      );

      await (_db.delete(
        _db.recurringIncomeRules,
      )..where((r) => r.id.equals(id))).go();
    });
  }

  // ---------------------------------------------------------------------------
  // Recurring Expense Rules CRUD
  // ---------------------------------------------------------------------------

  Stream<List<RecurringRuleWithMeta>> watchExpenseRules() =>
      _watchRulesByKind('expense');

  Future<List<RecurringRuleWithMeta>> getExpenseRules() =>
      _getRulesByKind('expense');

  Future<RecurringRuleWithMeta?> getExpenseRuleById(int id) async {
    final rule = await (_db.select(
      _db.recurringExpenseRules,
    )..where((r) => r.id.equals(id))).getSingleOrNull();
    if (rule == null) return null;
    final list = await _enrichExpenseRules([rule]);
    return list.isEmpty ? null : list.first;
  }

  Future<int> createExpenseRule({
    required String name,
    required int amountMinor,
    required CurrencyCode currency,
    required String frequency,
    int? customIntervalDays,
    int? dayOfMonth,
    required int accountId,
    int? categoryId,
    String recordingMode = 'confirmation',
    String status = 'active',
    required DateTime startDate,
    DateTime? nextScheduledDate,
    int reminderDaysBefore = 1,
    String? notes,
  }) async {
    final trimmed = name.trim();
    final normalizedStart = RecurrenceCalculator.dateOnly(startDate);
    final normalizedNext = nextScheduledDate != null
        ? RecurrenceCalculator.dateOnly(nextScheduledDate)
        : normalizedStart;
    final effectiveDay = _resolveDayOfMonth(
      frequency: frequency,
      dayOfMonth: dayOfMonth,
      fallbackDate: normalizedStart,
    );

    await _validateRuleFields(
      name: trimmed,
      amountMinor: amountMinor,
      currency: currency,
      frequency: frequency,
      customIntervalDays: customIntervalDays,
      dayOfMonth: effectiveDay,
      accountId: accountId,
      categoryId: categoryId,
      recordingMode: recordingMode,
      status: status,
      reminderDaysBefore: reminderDaysBefore,
    );

    final now = DateTime.now();
    return _db
        .into(_db.recurringExpenseRules)
        .insert(
          RecurringExpenseRulesCompanion.insert(
            name: trimmed,
            amountMinor: amountMinor,
            currency: currency.code,
            frequency: frequency,
            customIntervalDays: Value(
              frequency == 'custom' ? customIntervalDays : null,
            ),
            dayOfMonth: Value(effectiveDay),
            accountId: accountId,
            categoryId: Value(categoryId),
            recordingMode: Value(recordingMode),
            status: Value(status),
            startDate: normalizedStart,
            nextScheduledDate: normalizedNext,
            reminderDaysBefore: Value(reminderDaysBefore),
            notes: Value(_normalizeNullable(notes)),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> updateExpenseRule({
    required int id,
    String? name,
    int? amountMinor,
    CurrencyCode? currency,
    String? frequency,
    int? customIntervalDays,
    int? dayOfMonth,
    int? accountId,
    int? categoryId,
    bool clearCategory = false,
    String? recordingMode,
    String? status,
    DateTime? startDate,
    DateTime? nextScheduledDate,
    int? reminderDaysBefore,
    String? notes,
    bool clearNotes = false,
  }) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.recurringExpenseRules,
      )..where((r) => r.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Recurring expense rule not found (id=$id).');
      }

      final effName = (name ?? existing.name).trim();
      final effAmount = amountMinor ?? existing.amountMinor;
      final effCurrency = currency ?? CurrencyCode.fromCode(existing.currency);
      final effFreq = frequency ?? existing.frequency;
      final effCustomDays = effFreq == 'custom'
          ? (customIntervalDays ?? existing.customIntervalDays)
          : null;
      final effAccountId = accountId ?? existing.accountId;
      final effCategoryId = clearCategory
          ? null
          : (categoryId ?? existing.categoryId);
      final effMode = recordingMode ?? existing.recordingMode;
      final effStatus = status ?? existing.status;
      final effStart = startDate != null
          ? RecurrenceCalculator.dateOnly(startDate)
          : existing.startDate;
      final effNext = nextScheduledDate != null
          ? RecurrenceCalculator.dateOnly(nextScheduledDate)
          : existing.nextScheduledDate;
      final effDay = effFreq == 'monthly'
          ? (dayOfMonth ?? existing.dayOfMonth ?? effStart.day)
          : null;
      final effReminder = reminderDaysBefore ?? existing.reminderDaysBefore;

      await _validateRuleFields(
        name: effName,
        amountMinor: effAmount,
        currency: effCurrency,
        frequency: effFreq,
        customIntervalDays: effCustomDays,
        dayOfMonth: effDay,
        accountId: effAccountId,
        categoryId: effCategoryId,
        recordingMode: effMode,
        status: effStatus,
        reminderDaysBefore: effReminder,
      );

      await (_db.update(
        _db.recurringExpenseRules,
      )..where((r) => r.id.equals(id))).write(
        RecurringExpenseRulesCompanion(
          name: Value(effName),
          amountMinor: Value(effAmount),
          currency: Value(effCurrency.code),
          frequency: Value(effFreq),
          customIntervalDays: Value(effCustomDays),
          dayOfMonth: Value(effDay),
          accountId: Value(effAccountId),
          categoryId: Value(effCategoryId),
          recordingMode: Value(effMode),
          status: Value(effStatus),
          startDate: Value(effStart),
          nextScheduledDate: Value(effNext),
          reminderDaysBefore: Value(effReminder),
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

  Future<void> setExpenseRuleStatus(int id, String status) {
    if (!_validStatuses.contains(status)) {
      throw ValidationException('Invalid recurring rule status: $status');
    }
    return updateExpenseRule(id: id, status: status);
  }

  Future<void> deleteExpenseRule(int id) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.recurringExpenseRules,
      )..where((r) => r.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Recurring expense rule not found (id=$id).');
      }

      await _deleteRuleOccurrencesIfUnposted(
        ruleKind: 'expense',
        ruleId: id,
        ruleName: existing.name,
      );

      await (_db.delete(
        _db.recurringExpenseRules,
      )..where((r) => r.id.equals(id))).go();
    });
  }

  // ---------------------------------------------------------------------------
  // Occurrences Engine (Idempotent Catch-up & Processing)
  // ---------------------------------------------------------------------------

  Future<({int autoPosted, int pendingCreated})> processDueOccurrences({
    DateTime? now,
  }) async {
    final effectiveNow = now ?? DateTime.now();
    final today = RecurrenceCalculator.dateOnly(effectiveNow);
    var autoPosted = 0;
    var pendingCreated = 0;

    final activeIncomeRules = await (_db.select(
      _db.recurringIncomeRules,
    )..where((r) => r.status.equals('active'))).get();

    for (final rule in activeIncomeRules) {
      if (RecurrenceCalculator.dateOnly(
        rule.nextScheduledDate,
      ).isAfter(today)) {
        continue;
      }
      final result = await _processSingleRule(
        ruleKind: 'income',
        ruleId: rule.id,
        name: rule.name,
        amountMinor: rule.amountMinor,
        currency: rule.currency,
        frequency: rule.frequency,
        customIntervalDays: rule.customIntervalDays,
        dayOfMonth: rule.dayOfMonth ?? rule.startDate.day,
        accountId: rule.accountId,
        categoryId: rule.categoryId,
        recordingMode: rule.recordingMode,
        nextScheduledDate: rule.nextScheduledDate,
        notes: rule.notes,
        today: today,
        effectiveNow: effectiveNow,
      );
      autoPosted += result.autoPosted;
      pendingCreated += result.pendingCreated;
    }

    final activeExpenseRules = await (_db.select(
      _db.recurringExpenseRules,
    )..where((r) => r.status.equals('active'))).get();

    for (final rule in activeExpenseRules) {
      if (RecurrenceCalculator.dateOnly(
        rule.nextScheduledDate,
      ).isAfter(today)) {
        continue;
      }
      final result = await _processSingleRule(
        ruleKind: 'expense',
        ruleId: rule.id,
        name: rule.name,
        amountMinor: rule.amountMinor,
        currency: rule.currency,
        frequency: rule.frequency,
        customIntervalDays: rule.customIntervalDays,
        dayOfMonth: rule.dayOfMonth ?? rule.startDate.day,
        accountId: rule.accountId,
        categoryId: rule.categoryId,
        recordingMode: rule.recordingMode,
        nextScheduledDate: rule.nextScheduledDate,
        notes: rule.notes,
        today: today,
        effectiveNow: effectiveNow,
      );
      autoPosted += result.autoPosted;
      pendingCreated += result.pendingCreated;
    }

    return (autoPosted: autoPosted, pendingCreated: pendingCreated);
  }

  Future<({int autoPosted, int pendingCreated})> _processSingleRule({
    required String ruleKind,
    required int ruleId,
    required String name,
    required int amountMinor,
    required String currency,
    required String frequency,
    required int? customIntervalDays,
    required int dayOfMonth,
    required int accountId,
    required int? categoryId,
    required String recordingMode,
    required DateTime nextScheduledDate,
    required String? notes,
    required DateTime today,
    required DateTime effectiveNow,
  }) async {
    final dueDates = RecurrenceCalculator.generateDueRecurringDates(
      startFrom: nextScheduledDate,
      upToDate: today,
      frequency: frequency,
      anchorDay: dayOfMonth,
      customIntervalDays: customIntervalDays,
    );
    if (dueDates.isEmpty) {
      return (autoPosted: 0, pendingCreated: 0);
    }

    var autoPosted = 0;
    var pendingCreated = 0;

    await _db.transaction(() async {
      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException('Account not found (id=$accountId).');
      }
      if (account.currency != currency) {
        throw CurrencyMismatchException(
          'Recurring rule currency ($currency) does not match account currency (${account.currency}).',
        );
      }

      for (final dueDate in dueDates) {
        final key = ruleKind == 'income'
            ? RecurrenceCalculator.recurringIncomeIdempotencyKey(
                ruleId,
                dueDate,
              )
            : RecurrenceCalculator.recurringExpenseIdempotencyKey(
                ruleId,
                dueDate,
              );

        final existingOcc = await (_db.select(
          _db.recurringOccurrences,
        )..where((o) => o.idempotencyKey.equals(key))).getSingleOrNull();
        if (existingOcc != null) {
          continue;
        }

        if (recordingMode == 'automatic') {
          final existingTx = await (_db.select(
            _db.transactions,
          )..where((t) => t.dedupeKey.equals(key))).getSingleOrNull();

          final txId =
              existingTx?.id ??
              await _db
                  .into(_db.transactions)
                  .insert(
                    TransactionsCompanion.insert(
                      type: ruleKind,
                      accountId: accountId,
                      categoryId: Value(categoryId),
                      amountMinor: amountMinor,
                      currency: currency,
                      description: Value(name),
                      date: dueDate,
                      notes: Value(_normalizeNullable(notes)),
                      source: const Value('recurring_auto'),
                      dedupeKey: Value(key),
                      createdAt: Value(effectiveNow),
                      updatedAt: Value(effectiveNow),
                    ),
                  );

          await _db
              .into(_db.recurringOccurrences)
              .insert(
                RecurringOccurrencesCompanion.insert(
                  ruleKind: ruleKind,
                  ruleId: ruleId,
                  scheduledDate: dueDate,
                  amountMinor: amountMinor,
                  currency: currency,
                  accountId: accountId,
                  status: const Value('auto_posted'),
                  transactionId: Value(txId),
                  idempotencyKey: key,
                  isAutoEntry: const Value(true),
                  resolvedAt: Value(effectiveNow),
                  notes: Value(_normalizeNullable(notes)),
                  createdAt: Value(effectiveNow),
                ),
              );
          if (existingTx == null) {
            autoPosted++;
          }
        } else {
          await _db
              .into(_db.recurringOccurrences)
              .insert(
                RecurringOccurrencesCompanion.insert(
                  ruleKind: ruleKind,
                  ruleId: ruleId,
                  scheduledDate: dueDate,
                  amountMinor: amountMinor,
                  currency: currency,
                  accountId: accountId,
                  status: const Value('pending'),
                  transactionId: const Value(null),
                  idempotencyKey: key,
                  isAutoEntry: const Value(false),
                  notes: Value(_normalizeNullable(notes)),
                  createdAt: Value(effectiveNow),
                ),
              );
          pendingCreated++;
        }
      }

      final lastDue = dueDates.last;
      final advancedNext = RecurrenceCalculator.nextRecurringDate(
        current: lastDue,
        frequency: frequency,
        anchorDay: dayOfMonth,
        customIntervalDays: customIntervalDays,
      );

      if (ruleKind == 'income') {
        await (_db.update(
          _db.recurringIncomeRules,
        )..where((r) => r.id.equals(ruleId))).write(
          RecurringIncomeRulesCompanion(
            lastGeneratedDate: Value(lastDue),
            nextScheduledDate: Value(advancedNext),
            updatedAt: Value(effectiveNow),
          ),
        );
      } else {
        await (_db.update(
          _db.recurringExpenseRules,
        )..where((r) => r.id.equals(ruleId))).write(
          RecurringExpenseRulesCompanion(
            lastGeneratedDate: Value(lastDue),
            nextScheduledDate: Value(advancedNext),
            updatedAt: Value(effectiveNow),
          ),
        );
      }
    });

    return (autoPosted: autoPosted, pendingCreated: pendingCreated);
  }

  Future<int> confirmOccurrence(
    int occurrenceId, {
    int? accountId,
    int? amountMinor,
    DateTime? actualDate,
    String? notes,
  }) async {
    return _db.transaction(() async {
      final occ = await (_db.select(
        _db.recurringOccurrences,
      )..where((o) => o.id.equals(occurrenceId))).getSingleOrNull();
      if (occ == null) {
        throw ValidationException(
          'Recurring occurrence not found (id=$occurrenceId).',
        );
      }
      if (occ.status != 'pending') {
        throw DuplicateOperationException(
          'Occurrence id=$occurrenceId cannot be confirmed (current status: ${occ.status}).',
          code: 'occurrence_already_resolved',
        );
      }

      final effAccountId = accountId ?? occ.accountId;
      final effAmount = amountMinor ?? occ.amountMinor;
      if (effAmount <= 0) {
        throw const ValidationException('Amount must be greater than zero.');
      }

      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(effAccountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException('Account not found (id=$effAccountId).');
      }
      if (account.currency != occ.currency) {
        throw CurrencyMismatchException(
          'Occurrence currency (${occ.currency}) does not match account currency (${account.currency}).',
        );
      }

      final existingTx =
          await (_db.select(_db.transactions)
                ..where((t) => t.dedupeKey.equals(occ.idempotencyKey)))
              .getSingleOrNull();
      if (existingTx != null) {
        throw const DuplicateOperationException(
          'A transaction for this occurrence already exists.',
          code: 'duplicate_occurrence_tx',
        );
      }

      String description = '';
      int? categoryId;
      if (occ.ruleKind == 'income') {
        final rule = await (_db.select(
          _db.recurringIncomeRules,
        )..where((r) => r.id.equals(occ.ruleId))).getSingleOrNull();
        description = rule?.name ?? '';
        categoryId = rule?.categoryId;
      } else {
        final rule = await (_db.select(
          _db.recurringExpenseRules,
        )..where((r) => r.id.equals(occ.ruleId))).getSingleOrNull();
        description = rule?.name ?? '';
        categoryId = rule?.categoryId;
      }

      final now = DateTime.now();
      final effectiveNotes = notes != null
          ? _normalizeNullable(notes)
          : _normalizeNullable(occ.notes);

      final txId = await _db
          .into(_db.transactions)
          .insert(
            TransactionsCompanion.insert(
              type: occ.ruleKind,
              accountId: effAccountId,
              categoryId: Value(categoryId),
              amountMinor: effAmount,
              currency: occ.currency,
              description: Value(description),
              date: actualDate != null
                  ? RecurrenceCalculator.dateOnly(actualDate)
                  : occ.scheduledDate,
              notes: Value(effectiveNotes),
              source: const Value('recurring_confirmed'),
              dedupeKey: Value(occ.idempotencyKey),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );

      await (_db.update(
        _db.recurringOccurrences,
      )..where((o) => o.id.equals(occurrenceId))).write(
        RecurringOccurrencesCompanion(
          accountId: Value(effAccountId),
          amountMinor: Value(effAmount),
          status: const Value('confirmed'),
          transactionId: Value(txId),
          isAutoEntry: const Value(false),
          resolvedAt: Value(now),
          notes: Value(effectiveNotes),
        ),
      );

      return txId;
    });
  }

  Future<void> skipOccurrence(int occurrenceId, {String? notes}) async {
    await _db.transaction(() async {
      final occ = await (_db.select(
        _db.recurringOccurrences,
      )..where((o) => o.id.equals(occurrenceId))).getSingleOrNull();
      if (occ == null) {
        throw ValidationException(
          'Recurring occurrence not found (id=$occurrenceId).',
        );
      }
      if (occ.status != 'pending') {
        throw DuplicateOperationException(
          'Only pending occurrences can be skipped (current status: ${occ.status}).',
          code: 'occurrence_already_resolved',
        );
      }

      await (_db.update(
        _db.recurringOccurrences,
      )..where((o) => o.id.equals(occurrenceId))).write(
        RecurringOccurrencesCompanion(
          status: const Value('skipped'),
          resolvedAt: Value(DateTime.now()),
          notes: notes != null
              ? Value(_normalizeNullable(notes))
              : const Value.absent(),
        ),
      );
    });
  }

  Stream<List<RecurringOccurrence>> watchOccurrences({
    String? ruleKind,
    int? ruleId,
    String? status,
  }) {
    final query = _db.select(_db.recurringOccurrences)
      ..orderBy([
        (o) => OrderingTerm.desc(o.scheduledDate),
        (o) => OrderingTerm.desc(o.id),
      ]);
    if (ruleKind != null) {
      query.where((o) => o.ruleKind.equals(ruleKind));
    }
    if (ruleId != null) {
      query.where((o) => o.ruleId.equals(ruleId));
    }
    if (status != null) {
      query.where((o) => o.status.equals(status));
    }
    return query.watch();
  }

  Future<List<RecurringOccurrence>> getOccurrences({
    String? ruleKind,
    int? ruleId,
    String? status,
  }) {
    final query = _db.select(_db.recurringOccurrences)
      ..orderBy([
        (o) => OrderingTerm.desc(o.scheduledDate),
        (o) => OrderingTerm.desc(o.id),
      ]);
    if (ruleKind != null) {
      query.where((o) => o.ruleKind.equals(ruleKind));
    }
    if (ruleId != null) {
      query.where((o) => o.ruleId.equals(ruleId));
    }
    if (status != null) {
      query.where((o) => o.status.equals(status));
    }
    return query.get();
  }

  // ---------------------------------------------------------------------------
  // Income & Outcome Indicator Summaries
  // ---------------------------------------------------------------------------

  Future<IncomeIndicatorSummary> getIncomeIndicatorSummary({
    required DateTime start,
    required DateTime end,
    TransactionFilter? filter,
  }) async {
    final effectiveFilter = TransactionFilter(
      startDate: start,
      endDate: end,
      bankId: filter?.bankId,
      accountId: filter?.accountId,
      currency: filter?.currency,
      categoryId: filter?.categoryId,
      type: 'income',
      searchQuery: filter?.searchQuery,
    );

    final incomeHistory = await _txRepo.getTransactions(
      filter: effectiveFilter,
    );

    var actualReceived = const CurrencyTotals();
    var recurringReceived = const CurrencyTotals();
    var oneTimeReceived = const CurrencyTotals();

    for (final tx in incomeHistory) {
      final curr = CurrencyCode.fromCode(tx.currency);
      actualReceived = actualReceived.add(curr, tx.amountMinor);
      if (_recurringSources.contains(tx.source)) {
        recurringReceived = recurringReceived.add(curr, tx.amountMinor);
      } else {
        oneTimeReceived = oneTimeReceived.add(curr, tx.amountMinor);
      }
    }

    final startDay = RecurrenceCalculator.dateOnly(start);
    final endDay = RecurrenceCalculator.dateOnly(end);
    final accounts = await _db.select(_db.accounts).get();
    final accountMap = {for (final a in accounts) a.id: a};
    final rules = await _db.select(_db.recurringIncomeRules).get();
    final ruleMap = {for (final r in rules) r.id: r};

    final allIncomeOccurrences =
        await (_db.select(_db.recurringOccurrences)
              ..where((o) => o.ruleKind.equals('income'))
              ..orderBy([(o) => OrderingTerm.asc(o.scheduledDate)]))
            .get();
    final existingKeys = allIncomeOccurrences
        .map((o) => o.idempotencyKey)
        .toSet();

    final pendingOccurrences = <RecurringOccurrence>[];
    var expectedUpcoming = const CurrencyTotals();

    for (final occ in allIncomeOccurrences) {
      if (occ.status != 'pending') continue;
      final occDay = RecurrenceCalculator.dateOnly(occ.scheduledDate);
      if (occDay.isBefore(startDay) || occDay.isAfter(endDay)) continue;

      final curr = CurrencyCode.fromCode(occ.currency);
      if (filter?.currency != null && curr != filter!.currency) continue;
      if (filter?.accountId != null && occ.accountId != filter!.accountId) {
        continue;
      }
      if (filter?.bankId != null) {
        final acct = accountMap[occ.accountId];
        if (acct == null || acct.bankId != filter!.bankId) continue;
      }
      if (filter?.categoryId != null) {
        final rule = ruleMap[occ.ruleId];
        if (rule == null || rule.categoryId != filter!.categoryId) continue;
      }

      pendingOccurrences.add(occ);
      expectedUpcoming = expectedUpcoming.add(curr, occ.amountMinor);
    }

    for (final rule in rules) {
      if (rule.status != 'active') continue;
      final curr = CurrencyCode.fromCode(rule.currency);
      if (filter?.currency != null && curr != filter!.currency) continue;
      if (filter?.accountId != null && rule.accountId != filter!.accountId) {
        continue;
      }
      if (filter?.bankId != null) {
        final acct = accountMap[rule.accountId];
        if (acct == null || acct.bankId != filter!.bankId) continue;
      }
      if (filter?.categoryId != null && rule.categoryId != filter!.categoryId) {
        continue;
      }

      final projectedStart =
          RecurrenceCalculator.dateOnly(
            rule.nextScheduledDate,
          ).isAfter(startDay)
          ? RecurrenceCalculator.dateOnly(rule.nextScheduledDate)
          : startDay;

      if (projectedStart.isAfter(endDay)) continue;

      final projectedDates = RecurrenceCalculator.projectOccurrencesInRange(
        nextScheduledDate: rule.nextScheduledDate,
        rangeStart: projectedStart,
        rangeEnd: endDay,
        frequency: rule.frequency,
        anchorDay: rule.dayOfMonth ?? rule.startDate.day,
        customIntervalDays: rule.customIntervalDays,
      );

      for (final d in projectedDates) {
        final key = RecurrenceCalculator.recurringIncomeIdempotencyKey(
          rule.id,
          d,
        );
        if (existingKeys.contains(key)) continue;
        expectedUpcoming = expectedUpcoming.add(curr, rule.amountMinor);
      }
    }

    return IncomeIndicatorSummary(
      actualReceived: actualReceived,
      recurringReceived: recurringReceived,
      oneTimeReceived: oneTimeReceived,
      expectedUpcoming: expectedUpcoming,
      pendingCount: pendingOccurrences.length,
      incomeHistory: incomeHistory,
      pendingOccurrences: pendingOccurrences,
    );
  }

  Future<OutcomeIndicatorSummary> getOutcomeIndicatorSummary({
    required DateTime start,
    required DateTime end,
    TransactionFilter? filter,
  }) async {
    final effectiveFilter = TransactionFilter(
      startDate: start,
      endDate: end,
      bankId: filter?.bankId,
      accountId: filter?.accountId,
      currency: filter?.currency,
      categoryId: filter?.categoryId,
      type: 'expense',
      searchQuery: filter?.searchQuery,
    );

    // Strictly ordinary expenses; transfers, debt_repayment, debt_collection excluded.
    final expenseHistory = await _txRepo.getTransactions(
      filter: effectiveFilter,
    );

    var actualConfirmed = const CurrencyTotals();
    var recurringConfirmed = const CurrencyTotals();
    var subscriptionConfirmed = const CurrencyTotals();
    var oneTimeConfirmed = const CurrencyTotals();

    for (final tx in expenseHistory) {
      final curr = CurrencyCode.fromCode(tx.currency);
      actualConfirmed = actualConfirmed.add(curr, tx.amountMinor);
      if (_recurringSources.contains(tx.source)) {
        recurringConfirmed = recurringConfirmed.add(curr, tx.amountMinor);
      } else if (_subscriptionSources.contains(tx.source)) {
        subscriptionConfirmed = subscriptionConfirmed.add(curr, tx.amountMinor);
      } else {
        oneTimeConfirmed = oneTimeConfirmed.add(curr, tx.amountMinor);
      }
    }

    final startDay = RecurrenceCalculator.dateOnly(start);
    final endDay = RecurrenceCalculator.dateOnly(end);
    final accounts = await _db.select(_db.accounts).get();
    final accountMap = {for (final a in accounts) a.id: a};
    final rules = await _db.select(_db.recurringExpenseRules).get();
    final ruleMap = {for (final r in rules) r.id: r};

    final allExpenseOccurrences =
        await (_db.select(_db.recurringOccurrences)
              ..where((o) => o.ruleKind.equals('expense'))
              ..orderBy([(o) => OrderingTerm.asc(o.scheduledDate)]))
            .get();
    final existingKeys = allExpenseOccurrences
        .map((o) => o.idempotencyKey)
        .toSet();

    final pendingOccurrences = <RecurringOccurrence>[];
    var expectedUpcoming = const CurrencyTotals();

    for (final occ in allExpenseOccurrences) {
      if (occ.status != 'pending') continue;
      final occDay = RecurrenceCalculator.dateOnly(occ.scheduledDate);
      if (occDay.isBefore(startDay) || occDay.isAfter(endDay)) continue;

      final curr = CurrencyCode.fromCode(occ.currency);
      if (filter?.currency != null && curr != filter!.currency) continue;
      if (filter?.accountId != null && occ.accountId != filter!.accountId) {
        continue;
      }
      if (filter?.bankId != null) {
        final acct = accountMap[occ.accountId];
        if (acct == null || acct.bankId != filter!.bankId) continue;
      }
      if (filter?.categoryId != null) {
        final rule = ruleMap[occ.ruleId];
        if (rule == null || rule.categoryId != filter!.categoryId) continue;
      }

      pendingOccurrences.add(occ);
      expectedUpcoming = expectedUpcoming.add(curr, occ.amountMinor);
    }

    for (final rule in rules) {
      if (rule.status != 'active') continue;
      final curr = CurrencyCode.fromCode(rule.currency);
      if (filter?.currency != null && curr != filter!.currency) continue;
      if (filter?.accountId != null && rule.accountId != filter!.accountId) {
        continue;
      }
      if (filter?.bankId != null) {
        final acct = accountMap[rule.accountId];
        if (acct == null || acct.bankId != filter!.bankId) continue;
      }
      if (filter?.categoryId != null && rule.categoryId != filter!.categoryId) {
        continue;
      }

      final projectedStart =
          RecurrenceCalculator.dateOnly(
            rule.nextScheduledDate,
          ).isAfter(startDay)
          ? RecurrenceCalculator.dateOnly(rule.nextScheduledDate)
          : startDay;

      if (projectedStart.isAfter(endDay)) continue;

      final projectedDates = RecurrenceCalculator.projectOccurrencesInRange(
        nextScheduledDate: rule.nextScheduledDate,
        rangeStart: projectedStart,
        rangeEnd: endDay,
        frequency: rule.frequency,
        anchorDay: rule.dayOfMonth ?? rule.startDate.day,
        customIntervalDays: rule.customIntervalDays,
      );

      for (final d in projectedDates) {
        final key = RecurrenceCalculator.recurringExpenseIdempotencyKey(
          rule.id,
          d,
        );
        if (existingKeys.contains(key)) continue;
        expectedUpcoming = expectedUpcoming.add(curr, rule.amountMinor);
      }
    }

    return OutcomeIndicatorSummary(
      actualConfirmed: actualConfirmed,
      recurringConfirmed: recurringConfirmed,
      oneTimeConfirmed: oneTimeConfirmed,
      subscriptionConfirmed: subscriptionConfirmed,
      expectedUpcoming: expectedUpcoming,
      pendingCount: pendingOccurrences.length,
      expenseHistory: expenseHistory,
      pendingOccurrences: pendingOccurrences,
    );
  }

  // ---------------------------------------------------------------------------
  // Internal Helpers
  // ---------------------------------------------------------------------------

  Stream<List<RecurringRuleWithMeta>> _watchRulesByKind(String kind) {
    late final StreamController<List<RecurringRuleWithMeta>> controller;
    List<RecurringIncomeRule>? incomeRules;
    List<RecurringExpenseRule>? expenseRules;
    List<Bank>? banks;
    List<Account>? accounts;
    List<Category>? categories;
    List<RecurringOccurrence>? occurrences;

    final subs = <StreamSubscription<Object?>>[];

    void emitIfReady() {
      if (controller.isClosed) return;
      if (banks == null ||
          accounts == null ||
          categories == null ||
          occurrences == null) {
        return;
      }
      if (kind == 'income' && incomeRules == null) return;
      if (kind == 'expense' && expenseRules == null) return;

      final bankMap = {for (final b in banks!) b.id: b};
      final accountMap = {for (final a in accounts!) a.id: a};
      final categoryMap = {for (final c in categories!) c.id: c};
      final countMap = <int, int>{};
      for (final occ in occurrences!) {
        if (occ.ruleKind == kind) {
          countMap.update(occ.ruleId, (v) => v + 1, ifAbsent: () => 1);
        }
      }

      if (kind == 'income') {
        controller.add(
          incomeRules!
              .map(
                (r) => _mapIncomeRule(
                  r,
                  bankMap,
                  accountMap,
                  categoryMap,
                  countMap[r.id] ?? 0,
                ),
              )
              .toList(),
        );
      } else {
        controller.add(
          expenseRules!
              .map(
                (r) => _mapExpenseRule(
                  r,
                  bankMap,
                  accountMap,
                  categoryMap,
                  countMap[r.id] ?? 0,
                ),
              )
              .toList(),
        );
      }
    }

    controller = StreamController<List<RecurringRuleWithMeta>>(
      onListen: () {
        if (kind == 'income') {
          subs.add(
            (_db.select(_db.recurringIncomeRules)..orderBy([
                  (r) => OrderingTerm.asc(r.status),
                  (r) => OrderingTerm.asc(r.nextScheduledDate),
                  (r) => OrderingTerm.asc(r.name),
                ]))
                .watch()
                .listen((d) {
                  incomeRules = d;
                  emitIfReady();
                }, onError: controller.addError),
          );
        } else {
          subs.add(
            (_db.select(_db.recurringExpenseRules)..orderBy([
                  (r) => OrderingTerm.asc(r.status),
                  (r) => OrderingTerm.asc(r.nextScheduledDate),
                  (r) => OrderingTerm.asc(r.name),
                ]))
                .watch()
                .listen((d) {
                  expenseRules = d;
                  emitIfReady();
                }, onError: controller.addError),
          );
        }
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
          _db.select(_db.recurringOccurrences).watch().listen((d) {
            occurrences = d;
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

  Future<List<RecurringRuleWithMeta>> _getRulesByKind(String kind) async {
    if (kind == 'income') {
      final rules =
          await (_db.select(_db.recurringIncomeRules)..orderBy([
                (r) => OrderingTerm.asc(r.status),
                (r) => OrderingTerm.asc(r.nextScheduledDate),
                (r) => OrderingTerm.asc(r.name),
              ]))
              .get();
      return _enrichIncomeRules(rules);
    } else {
      final rules =
          await (_db.select(_db.recurringExpenseRules)..orderBy([
                (r) => OrderingTerm.asc(r.status),
                (r) => OrderingTerm.asc(r.nextScheduledDate),
                (r) => OrderingTerm.asc(r.name),
              ]))
              .get();
      return _enrichExpenseRules(rules);
    }
  }

  Future<List<RecurringRuleWithMeta>> _enrichIncomeRules(
    List<RecurringIncomeRule> rules,
  ) async {
    if (rules.isEmpty) return const [];
    final banks = await _db.select(_db.banks).get();
    final accounts = await _db.select(_db.accounts).get();
    final categories = await _db.select(_db.categories).get();
    final occs = await (_db.select(
      _db.recurringOccurrences,
    )..where((o) => o.ruleKind.equals('income'))).get();

    final bankMap = {for (final b in banks) b.id: b};
    final accountMap = {for (final a in accounts) a.id: a};
    final categoryMap = {for (final c in categories) c.id: c};
    final countMap = <int, int>{};
    for (final o in occs) {
      countMap.update(o.ruleId, (v) => v + 1, ifAbsent: () => 1);
    }

    return rules
        .map(
          (r) => _mapIncomeRule(
            r,
            bankMap,
            accountMap,
            categoryMap,
            countMap[r.id] ?? 0,
          ),
        )
        .toList();
  }

  Future<List<RecurringRuleWithMeta>> _enrichExpenseRules(
    List<RecurringExpenseRule> rules,
  ) async {
    if (rules.isEmpty) return const [];
    final banks = await _db.select(_db.banks).get();
    final accounts = await _db.select(_db.accounts).get();
    final categories = await _db.select(_db.categories).get();
    final occs = await (_db.select(
      _db.recurringOccurrences,
    )..where((o) => o.ruleKind.equals('expense'))).get();

    final bankMap = {for (final b in banks) b.id: b};
    final accountMap = {for (final a in accounts) a.id: a};
    final categoryMap = {for (final c in categories) c.id: c};
    final countMap = <int, int>{};
    for (final o in occs) {
      countMap.update(o.ruleId, (v) => v + 1, ifAbsent: () => 1);
    }

    return rules
        .map(
          (r) => _mapExpenseRule(
            r,
            bankMap,
            accountMap,
            categoryMap,
            countMap[r.id] ?? 0,
          ),
        )
        .toList();
  }

  RecurringRuleWithMeta _mapIncomeRule(
    RecurringIncomeRule r,
    Map<int, Bank> bankMap,
    Map<int, Account> accountMap,
    Map<int, Category> categoryMap,
    int occurrenceCount,
  ) {
    final account = accountMap[r.accountId];
    return RecurringRuleWithMeta(
      id: r.id,
      kind: 'income',
      name: r.name,
      amountMinor: r.amountMinor,
      currency: CurrencyCode.fromCode(r.currency),
      frequency: r.frequency,
      customIntervalDays: r.customIntervalDays,
      dayOfMonth: r.dayOfMonth,
      accountId: r.accountId,
      categoryId: r.categoryId,
      recordingMode: r.recordingMode,
      status: r.status,
      startDate: r.startDate,
      nextScheduledDate: r.nextScheduledDate,
      lastGeneratedDate: r.lastGeneratedDate,
      reminderDaysBefore: r.reminderDaysBefore,
      notes: r.notes,
      bank: account != null ? bankMap[account.bankId] : null,
      account: account,
      category: r.categoryId != null ? categoryMap[r.categoryId!] : null,
      occurrenceCount: occurrenceCount,
    );
  }

  RecurringRuleWithMeta _mapExpenseRule(
    RecurringExpenseRule r,
    Map<int, Bank> bankMap,
    Map<int, Account> accountMap,
    Map<int, Category> categoryMap,
    int occurrenceCount,
  ) {
    final account = accountMap[r.accountId];
    return RecurringRuleWithMeta(
      id: r.id,
      kind: 'expense',
      name: r.name,
      amountMinor: r.amountMinor,
      currency: CurrencyCode.fromCode(r.currency),
      frequency: r.frequency,
      customIntervalDays: r.customIntervalDays,
      dayOfMonth: r.dayOfMonth,
      accountId: r.accountId,
      categoryId: r.categoryId,
      recordingMode: r.recordingMode,
      status: r.status,
      startDate: r.startDate,
      nextScheduledDate: r.nextScheduledDate,
      lastGeneratedDate: r.lastGeneratedDate,
      reminderDaysBefore: r.reminderDaysBefore,
      notes: r.notes,
      bank: account != null ? bankMap[account.bankId] : null,
      account: account,
      category: r.categoryId != null ? categoryMap[r.categoryId!] : null,
      occurrenceCount: occurrenceCount,
    );
  }

  Future<void> _deleteRuleOccurrencesIfUnposted({
    required String ruleKind,
    required int ruleId,
    required String ruleName,
  }) async {
    final posted =
        await (_db.select(_db.recurringOccurrences)
              ..where(
                (o) =>
                    o.ruleKind.equals(ruleKind) &
                    o.ruleId.equals(ruleId) &
                    (o.status.equals('confirmed') |
                        o.status.equals('auto_posted')),
              )
              ..limit(1))
            .getSingleOrNull();
    if (posted != null) {
      throw ProtectedEntityException(
        'Cannot delete recurring rule "$ruleName" because it has posted or confirmed occurrences. Pause or stop it instead.',
        code: 'rule_has_posted_occurrences',
      );
    }

    await (_db.delete(_db.recurringOccurrences)
          ..where((o) => o.ruleKind.equals(ruleKind) & o.ruleId.equals(ruleId)))
        .go();
  }

  Future<void> _validateRuleFields({
    required String name,
    required int amountMinor,
    required CurrencyCode currency,
    required String frequency,
    required int? customIntervalDays,
    required int? dayOfMonth,
    required int accountId,
    required int? categoryId,
    required String recordingMode,
    required String status,
    required int reminderDaysBefore,
  }) async {
    if (name.isEmpty) {
      throw const ValidationException('Rule name cannot be empty.');
    }
    if (amountMinor <= 0) {
      throw const ValidationException('Amount must be greater than zero.');
    }
    if (!RecurrenceCalculator.recurringFrequencies.contains(frequency)) {
      throw ValidationException('Invalid recurring frequency: $frequency');
    }
    if (frequency == 'custom' &&
        (customIntervalDays == null || customIntervalDays <= 0)) {
      throw const ValidationException(
        'Custom interval days must be greater than zero.',
      );
    }
    if (dayOfMonth != null && (dayOfMonth < 1 || dayOfMonth > 31)) {
      throw ValidationException(
        'Day of month must be between 1 and 31 (got $dayOfMonth).',
      );
    }
    if (!_validRecordingModes.contains(recordingMode)) {
      throw ValidationException('Invalid recording mode: $recordingMode');
    }
    if (!_validStatuses.contains(status)) {
      throw ValidationException('Invalid recurring rule status: $status');
    }
    if (reminderDaysBefore < 0) {
      throw const ValidationException(
        'Reminder days before cannot be negative.',
      );
    }

    final account = await (_db.select(
      _db.accounts,
    )..where((a) => a.id.equals(accountId))).getSingleOrNull();
    if (account == null) {
      throw ValidationException('Account not found (id=$accountId).');
    }
    if (account.currency != currency.code) {
      throw CurrencyMismatchException(
        'Rule currency (${currency.code}) does not match account currency (${account.currency}).',
      );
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

  int? _resolveDayOfMonth({
    required String frequency,
    required int? dayOfMonth,
    required DateTime fallbackDate,
  }) {
    if (frequency != 'monthly') return null;
    return dayOfMonth ?? fallbackDate.day;
  }

  String? _normalizeNullable(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
