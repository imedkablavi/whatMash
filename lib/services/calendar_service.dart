import 'package:drift/drift.dart';

import '../core/currency.dart';
import '../core/errors/app_exception.dart';
import '../core/recurrence/recurrence_calculator.dart';
import '../data/database/app_database.dart';

/// Classification badge for unified calendar entries.
enum CalendarItemCategory { confirmed, expected, personal }

/// Origin table/module of a unified calendar entry.
enum CalendarItemSource {
  calendarEvent,
  todoTask,
  recurringIncome,
  recurringExpense,
  debtInstallment,
  subscription,
  confirmedTransaction,
}

/// Read-only unified representation of a scheduled, expected, confirmed, or
/// personal item on the calendar.
class CalendarEntry {
  const CalendarEntry({
    required this.id,
    required this.source,
    required this.sourceId,
    required this.category,
    required this.title,
    this.subtitle,
    required this.dateTime,
    this.isAllDay = false,
    this.amountMinor,
    this.currency,
    this.status = 'active',
    this.isOverdue = false,
    this.routePath,
    this.colorHex,
  });

  /// Stable unique key identifying this entry (including recurrence date).
  final String id;
  final CalendarItemSource source;
  final int sourceId;
  final CalendarItemCategory category;
  final String title;
  final String? subtitle;
  final DateTime dateTime;
  final bool isAllDay;
  final int? amountMinor;
  final CurrencyCode? currency;
  final String status;
  final bool isOverdue;
  final String? routePath;
  final String? colorHex;
}

/// Unified Financial & Personal Calendar service.
///
/// Manages full CRUD for personal `CalendarEvents` while remaining strictly
/// **read-only** across all financial tables (never inserts or mutates
/// transactions, debts, recurring rules, or subscriptions).
class CalendarService {
  CalendarService(this._db);

  final AppDatabase _db;

  static const Set<String> validEventTypes = {
    'personal',
    'appointment',
    'bill',
    'custom',
  };

  static const Set<String> validRecurrences = {
    'none',
    'daily',
    'weekly',
    'monthly',
    'yearly',
  };

  static const Set<String> validStatuses = {'active', 'completed', 'cancelled'};

  static const String _defaultColorHex = '#0F766E';
  static const int _maxProjectionIterations = 400;

  // ---------------------------------------------------------------------------
  // CalendarEvents CRUD
  // ---------------------------------------------------------------------------

  Future<int> createEvent({
    required String title,
    String? description,
    String eventType = 'personal',
    required DateTime startAt,
    DateTime? endAt,
    bool isAllDay = false,
    String recurrence = 'none',
    int? anchorDay,
    int? reminderMinutesBefore,
    String colorHex = _defaultColorHex,
    String status = 'active',
    String? notes,
  }) async {
    final trimmedTitle = _validateTitle(title);
    _validateEventType(eventType);
    _validateRecurrence(recurrence);
    _validateStatus(status);
    if (endAt != null && endAt.isBefore(startAt)) {
      throw const ValidationException(
        'Event end time cannot be before start time.',
      );
    }
    if (reminderMinutesBefore != null && reminderMinutesBefore < 0) {
      throw const ValidationException(
        'Reminder minutes before event cannot be negative.',
      );
    }

    final effectiveAnchorDay = _resolveAnchorDay(
      recurrence: recurrence,
      startAt: startAt,
      explicitAnchorDay: anchorDay,
    );
    final normalizedColor = colorHex.trim().isEmpty
        ? _defaultColorHex
        : colorHex.trim();
    final now = DateTime.now();

    return _db
        .into(_db.calendarEvents)
        .insert(
          CalendarEventsCompanion.insert(
            title: trimmedTitle,
            description: Value(_normalizeNullable(description)),
            eventType: Value(eventType),
            startAt: startAt,
            endAt: Value(endAt),
            isAllDay: Value(isAllDay),
            recurrence: Value(recurrence),
            anchorDay: Value(effectiveAnchorDay),
            reminderMinutesBefore: Value(reminderMinutesBefore),
            colorHex: Value(normalizedColor),
            status: Value(status),
            notes: Value(_normalizeNullable(notes)),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> updateEvent({
    required int id,
    String? title,
    String? description,
    bool clearDescription = false,
    String? eventType,
    DateTime? startAt,
    DateTime? endAt,
    bool clearEndAt = false,
    bool? isAllDay,
    String? recurrence,
    int? anchorDay,
    bool clearAnchorDay = false,
    int? reminderMinutesBefore,
    bool clearReminder = false,
    String? colorHex,
    String? status,
    String? notes,
    bool clearNotes = false,
  }) async {
    final existing = await getEventById(id);
    if (existing == null) {
      throw ValidationException('Calendar event not found (id=$id).');
    }

    final nextTitle = title != null ? _validateTitle(title) : null;
    if (eventType != null) _validateEventType(eventType);
    if (recurrence != null) _validateRecurrence(recurrence);
    if (status != null) _validateStatus(status);
    if (!clearReminder &&
        reminderMinutesBefore != null &&
        reminderMinutesBefore < 0) {
      throw const ValidationException(
        'Reminder minutes before event cannot be negative.',
      );
    }

    final effectiveStart = startAt ?? existing.startAt;
    final effectiveEnd = clearEndAt ? null : (endAt ?? existing.endAt);
    if (effectiveEnd != null && effectiveEnd.isBefore(effectiveStart)) {
      throw const ValidationException(
        'Event end time cannot be before start time.',
      );
    }

    final effectiveRecurrence = recurrence ?? existing.recurrence;
    int? effectiveAnchorDay;
    if (effectiveRecurrence == 'monthly' || effectiveRecurrence == 'yearly') {
      if (anchorDay != null) {
        effectiveAnchorDay = _validateAnchorDay(anchorDay);
      } else if (clearAnchorDay) {
        effectiveAnchorDay = effectiveStart.day;
      } else if (startAt != null) {
        effectiveAnchorDay = startAt.day;
      } else {
        effectiveAnchorDay = existing.anchorDay ?? effectiveStart.day;
      }
    } else {
      effectiveAnchorDay = null;
    }

    await (_db.update(_db.calendarEvents)..where((e) => e.id.equals(id))).write(
      CalendarEventsCompanion(
        title: nextTitle != null ? Value(nextTitle) : const Value.absent(),
        description: clearDescription
            ? const Value(null)
            : (description != null
                  ? Value(_normalizeNullable(description))
                  : const Value.absent()),
        eventType: eventType != null ? Value(eventType) : const Value.absent(),
        startAt: startAt != null ? Value(startAt) : const Value.absent(),
        endAt: clearEndAt
            ? const Value(null)
            : (endAt != null ? Value(endAt) : const Value.absent()),
        isAllDay: isAllDay != null ? Value(isAllDay) : const Value.absent(),
        recurrence: recurrence != null
            ? Value(recurrence)
            : const Value.absent(),
        anchorDay: Value(effectiveAnchorDay),
        reminderMinutesBefore: clearReminder
            ? const Value(null)
            : (reminderMinutesBefore != null
                  ? Value(reminderMinutesBefore)
                  : const Value.absent()),
        colorHex: colorHex != null && colorHex.trim().isNotEmpty
            ? Value(colorHex.trim())
            : const Value.absent(),
        status: status != null ? Value(status) : const Value.absent(),
        notes: clearNotes
            ? const Value(null)
            : (notes != null
                  ? Value(_normalizeNullable(notes))
                  : const Value.absent()),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> updateEventStatus(int id, String status) async {
    _validateStatus(status);
    final existing = await getEventById(id);
    if (existing == null) {
      throw ValidationException('Calendar event not found (id=$id).');
    }
    await (_db.update(_db.calendarEvents)..where((e) => e.id.equals(id))).write(
      CalendarEventsCompanion(
        status: Value(status),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> deleteEvent(int id) async {
    final deleted = await (_db.delete(
      _db.calendarEvents,
    )..where((e) => e.id.equals(id))).go();
    if (deleted == 0) {
      throw ValidationException('Calendar event not found (id=$id).');
    }
  }

  Future<List<CalendarEvent>> getCustomEvents({String? status}) {
    return _buildCustomEventsQuery(status: status).get();
  }

  Stream<List<CalendarEvent>> watchCustomEvents({String? status}) {
    return _buildCustomEventsQuery(status: status).watch();
  }

  Future<CalendarEvent?> getEventById(int id) {
    return (_db.select(
      _db.calendarEvents,
    )..where((e) => e.id.equals(id))).getSingleOrNull();
  }

  // ---------------------------------------------------------------------------
  // Recurrence Expansion Helper
  // ---------------------------------------------------------------------------

  /// Expands a recurring event starting at [startAt] into all occurrences whose
  /// calendar date falls within `[rangeStart, rangeEnd]` (inclusive).
  ///
  /// Handles:
  /// - `none`, `daily`, `weekly`, `monthly`, `yearly`
  /// - Month-end clamping via [anchorDay] (e.g. Jan 31 -> Feb 28/29 -> Mar 31)
  /// - Leap-year yearly clamping (e.g. Feb 29 -> Feb 28 on non-leap years -> Feb 29 on leap years)
  /// - Hard iteration cap via [maxOccurrences] to prevent infinite loops
  static List<DateTime> expandRecurrence({
    required DateTime startAt,
    required String recurrence,
    required DateTime rangeStart,
    required DateTime rangeEnd,
    int? anchorDay,
    int maxOccurrences = 400,
  }) {
    if (maxOccurrences <= 0) return const [];

    final rStart = _dateOnly(rangeStart);
    final rEnd = _dateOnly(rangeEnd);
    if (rEnd.isBefore(rStart)) return const [];

    final startDate = _dateOnly(startAt);
    if (startDate.isAfter(rEnd)) return const [];

    final hour = startAt.hour;
    final minute = startAt.minute;
    final second = startAt.second;
    final millisecond = startAt.millisecond;
    final microsecond = startAt.microsecond;

    DateTime withTime(int year, int month, int day) => DateTime(
      year,
      month,
      day,
      hour,
      minute,
      second,
      millisecond,
      microsecond,
    );

    final results = <DateTime>[];

    switch (recurrence) {
      case 'none':
        if (!startDate.isBefore(rStart) && !startDate.isAfter(rEnd)) {
          results.add(startAt);
        }
        return results;

      case 'daily':
        final diffDays = _calendarDaysBetween(startDate, rStart);
        var dayOffset = diffDays > 0 ? diffDays : 0;
        var iterations = 0;
        while (results.length < maxOccurrences && iterations < maxOccurrences) {
          final candidate = withTime(
            startAt.year,
            startAt.month,
            startAt.day + dayOffset,
          );
          final candidateDay = _dateOnly(candidate);
          if (candidateDay.isAfter(rEnd)) break;
          if (!candidateDay.isBefore(rStart)) {
            results.add(candidate);
          }
          dayOffset++;
          iterations++;
        }
        return results;

      case 'weekly':
        final diffDays = _calendarDaysBetween(startDate, rStart);
        final initialSteps = diffDays > 0 ? ((diffDays + 6) ~/ 7) : 0;
        var step = initialSteps;
        var iterations = 0;
        while (results.length < maxOccurrences && iterations < maxOccurrences) {
          final candidate = withTime(
            startAt.year,
            startAt.month,
            startAt.day + step * 7,
          );
          final candidateDay = _dateOnly(candidate);
          if (candidateDay.isAfter(rEnd)) break;
          if (!candidateDay.isBefore(rStart)) {
            results.add(candidate);
          }
          step++;
          iterations++;
        }
        return results;

      case 'monthly':
        final effectiveAnchor = (anchorDay ?? startAt.day).clamp(1, 31);
        final monthDiff =
            (rStart.year - startAt.year) * 12 + (rStart.month - startAt.month);
        var offset = monthDiff > 0 ? monthDiff : 0;
        var iterations = 0;
        final maxIterations = maxOccurrences + 2;
        while (results.length < maxOccurrences && iterations < maxIterations) {
          final clamped = RecurrenceCalculator.addMonthsClamped(
            startDate,
            offset,
            anchorDay: effectiveAnchor,
          );
          if (clamped.isAfter(rEnd)) break;
          if (!clamped.isBefore(rStart)) {
            results.add(withTime(clamped.year, clamped.month, clamped.day));
          }
          offset++;
          iterations++;
        }
        return results;

      case 'yearly':
        final effectiveAnchor = (anchorDay ?? startAt.day).clamp(1, 31);
        final yearDiff = rStart.year - startAt.year;
        var offset = yearDiff > 0 ? yearDiff : 0;
        var iterations = 0;
        final maxIterations = maxOccurrences + 2;
        while (results.length < maxOccurrences && iterations < maxIterations) {
          final targetYear = startAt.year + offset;
          final maxDay = RecurrenceCalculator.daysInMonth(
            targetYear,
            startAt.month,
          );
          final clampedDay = effectiveAnchor.clamp(1, maxDay);
          final candidateDay = DateTime(targetYear, startAt.month, clampedDay);
          if (candidateDay.isAfter(rEnd)) break;
          if (!candidateDay.isBefore(rStart)) {
            results.add(withTime(targetYear, startAt.month, clampedDay));
          }
          offset++;
          iterations++;
        }
        return results;

      default:
        // Defensive fallback for unexpected legacy values: never loop infinitely.
        if (!startDate.isBefore(rStart) && !startDate.isAfter(rEnd)) {
          results.add(startAt);
        }
        return results;
    }
  }

  // ---------------------------------------------------------------------------
  // Unified Read-Only Calendar Aggregation
  // ---------------------------------------------------------------------------

  /// Returns a chronologically sorted, read-only list of unified calendar entries
  /// spanning `[start, end]` (inclusive by calendar day).
  ///
  /// Filter rules:
  /// - If [categories] is provided, only entries matching those categories are returned.
  /// - If [currency] is provided, only entries with that exact currency are returned
  ///   (personal items without a currency remain visible when `currency == null`).
  Future<List<CalendarEntry>> getEntriesForRange(
    DateTime start,
    DateTime end, {
    Set<CalendarItemCategory>? categories,
    CurrencyCode? currency,
    DateTime? referenceNow,
  }) async {
    final rangeStart = _dateOnly(start);
    final rangeEnd = _dateOnly(end);
    if (rangeEnd.isBefore(rangeStart)) return const [];

    final refNow = referenceNow ?? DateTime.now();
    final today = _dateOnly(refNow);

    bool allowsCategory(CalendarItemCategory cat) =>
        categories == null || categories.contains(cat);
    bool allowsCurrency(CurrencyCode? entryCurrency) =>
        currency == null || entryCurrency == currency;

    final entries = <CalendarEntry>[];

    // 1. Custom CalendarEvents (personal, or expected if eventType == 'bill')
    if (currency == null &&
        (allowsCategory(CalendarItemCategory.personal) ||
            allowsCategory(CalendarItemCategory.expected))) {
      final events = await getCustomEvents();
      for (final event in events) {
        final category = event.eventType == 'bill'
            ? CalendarItemCategory.expected
            : CalendarItemCategory.personal;
        if (!allowsCategory(category)) continue;

        final occurrences = expandRecurrence(
          startAt: event.startAt,
          recurrence: event.recurrence,
          rangeStart: rangeStart,
          rangeEnd: rangeEnd,
          anchorDay: event.anchorDay,
          maxOccurrences: _maxProjectionIterations,
        );
        for (final occ in occurrences) {
          final occDay = _dateOnly(occ);
          final periodKey = RecurrenceCalculator.formatPeriodKey(occDay);
          entries.add(
            CalendarEntry(
              id: 'event_${event.id}_$periodKey',
              source: CalendarItemSource.calendarEvent,
              sourceId: event.id,
              category: category,
              title: event.title,
              subtitle:
                  _normalizeNullable(event.description) ??
                  _normalizeNullable(event.notes),
              dateTime: occ,
              isAllDay: event.isAllDay,
              status: event.status,
              isOverdue: event.status == 'active' && occDay.isBefore(today),
              routePath: '/calendar?eventId=${event.id}',
              colorHex: event.colorHex,
            ),
          );
        }
      }
    }

    // 2. Personal TodoTasks with dueDate in range
    if (currency == null && allowsCategory(CalendarItemCategory.personal)) {
      final tasks = await (_db.select(
        _db.todoTasks,
      )..where((t) => t.dueDate.isNotNull())).get();
      for (final task in tasks) {
        final due = task.dueDate!;
        final dueDay = _dateOnly(due);
        if (dueDay.isBefore(rangeStart) || dueDay.isAfter(rangeEnd)) continue;

        final isTerminal =
            task.status == 'completed' || task.status == 'cancelled';
        final isAllDay = due.hour == 0 && due.minute == 0 && due.second == 0;
        entries.add(
          CalendarEntry(
            id: 'todo_${task.id}',
            source: CalendarItemSource.todoTask,
            sourceId: task.id,
            category: CalendarItemCategory.personal,
            title: task.title,
            subtitle:
                _normalizeNullable(task.description) ??
                _normalizeNullable(task.customCategory) ??
                _normalizeNullable(task.notes),
            dateTime: due,
            isAllDay: isAllDay,
            status: task.status,
            isOverdue: !isTerminal && dueDay.isBefore(today),
            routePath: '/todo/${task.id}',
            colorHex: _priorityColorHex(task.priority),
          ),
        );
      }
    }

    // 3. Active Recurring Income & Expense Rules + Debt Installments + Subscriptions
    if (allowsCategory(CalendarItemCategory.expected)) {
      final postedOccurrences = await (_db.select(
        _db.recurringOccurrences,
      )..where((o) => o.status.isIn(const ['confirmed', 'auto_posted']))).get();
      final postedRecurringKeys = <String>{
        for (final occ in postedOccurrences)
          '${occ.ruleKind}_${occ.ruleId}_${RecurrenceCalculator.formatPeriodKey(occ.scheduledDate)}',
      };

      // 3a. Recurring Income Rules
      final incomeRules = await (_db.select(
        _db.recurringIncomeRules,
      )..where((r) => r.status.equals('active'))).get();
      for (final rule in incomeRules) {
        final ruleCurrency = CurrencyCode.tryParse(rule.currency);
        if (!allowsCurrency(ruleCurrency)) continue;

        final dates = RecurrenceCalculator.projectOccurrencesInRange(
          nextScheduledDate: rule.nextScheduledDate,
          rangeStart: rangeStart,
          rangeEnd: rangeEnd,
          frequency: rule.frequency,
          anchorDay: rule.dayOfMonth ?? rule.startDate.day,
          customIntervalDays: rule.customIntervalDays,
          maxOccurrences: _maxProjectionIterations,
        );
        for (final date in dates) {
          final periodKey = RecurrenceCalculator.formatPeriodKey(date);
          if (postedRecurringKeys.contains('income_${rule.id}_$periodKey')) {
            continue;
          }
          entries.add(
            CalendarEntry(
              id: 'rec_inc_${rule.id}_$periodKey',
              source: CalendarItemSource.recurringIncome,
              sourceId: rule.id,
              category: CalendarItemCategory.expected,
              title: rule.name,
              subtitle: _normalizeNullable(rule.notes),
              dateTime: date,
              isAllDay: true,
              amountMinor: rule.amountMinor,
              currency: ruleCurrency,
              status: 'expected',
              isOverdue: _dateOnly(date).isBefore(today),
              routePath: '/income/recurring/${rule.id}',
              colorHex: '#059669',
            ),
          );
        }
      }

      // 3b. Recurring Expense Rules
      final expenseRules = await (_db.select(
        _db.recurringExpenseRules,
      )..where((r) => r.status.equals('active'))).get();
      for (final rule in expenseRules) {
        final ruleCurrency = CurrencyCode.tryParse(rule.currency);
        if (!allowsCurrency(ruleCurrency)) continue;

        final dates = RecurrenceCalculator.projectOccurrencesInRange(
          nextScheduledDate: rule.nextScheduledDate,
          rangeStart: rangeStart,
          rangeEnd: rangeEnd,
          frequency: rule.frequency,
          anchorDay: rule.dayOfMonth ?? rule.startDate.day,
          customIntervalDays: rule.customIntervalDays,
          maxOccurrences: _maxProjectionIterations,
        );
        for (final date in dates) {
          final periodKey = RecurrenceCalculator.formatPeriodKey(date);
          if (postedRecurringKeys.contains('expense_${rule.id}_$periodKey')) {
            continue;
          }
          entries.add(
            CalendarEntry(
              id: 'rec_exp_${rule.id}_$periodKey',
              source: CalendarItemSource.recurringExpense,
              sourceId: rule.id,
              category: CalendarItemCategory.expected,
              title: rule.name,
              subtitle: _normalizeNullable(rule.notes),
              dateTime: date,
              isAllDay: true,
              amountMinor: rule.amountMinor,
              currency: ruleCurrency,
              status: 'expected',
              isOverdue: _dateOnly(date).isBefore(today),
              routePath: '/expenses/recurring/${rule.id}',
              colorHex: '#D97706',
            ),
          );
        }
      }

      // 4. Debt Installments (unpaid / partial / overdue)
      final installmentQuery =
          _db.select(_db.debtInstallments).join([
            innerJoin(
              _db.debts,
              _db.debts.id.equalsExp(_db.debtInstallments.debtId),
            ),
          ])..where(
            _db.debtInstallments.status.isIn(const [
              'pending',
              'partially_paid',
              'overdue',
            ]),
          );
      final installmentRows = await installmentQuery.get();
      for (final row in installmentRows) {
        final inst = row.readTable(_db.debtInstallments);
        final debt = row.readTable(_db.debts);
        final dueDay = _dateOnly(inst.dueDate);
        if (dueDay.isBefore(rangeStart) || dueDay.isAfter(rangeEnd)) continue;

        final debtCurrency = CurrencyCode.tryParse(debt.currency);
        if (!allowsCurrency(debtCurrency)) continue;

        final remainingMinor = inst.amountMinor - inst.paidMinor;
        entries.add(
          CalendarEntry(
            id: 'debt_inst_${inst.id}',
            source: CalendarItemSource.debtInstallment,
            sourceId: inst.id,
            category: CalendarItemCategory.expected,
            title: debt.counterparty,
            subtitle:
                _normalizeNullable(debt.description) ??
                '#${inst.installmentNumber}',
            dateTime: inst.dueDate,
            isAllDay: true,
            amountMinor: remainingMinor > 0 ? remainingMinor : inst.amountMinor,
            currency: debtCurrency,
            status: inst.status,
            isOverdue: dueDay.isBefore(today) || inst.status == 'overdue',
            routePath: '/debts/${debt.id}',
            colorHex: debt.direction == 'owed_to_me' ? '#059669' : '#D97706',
          ),
        );
      }

      // 5. Active Subscriptions expanded from nextBillingDate (skipping paid periods)
      final paidPeriods = await (_db.select(
        _db.subscriptionBillingPeriods,
      )..where((p) => p.status.isIn(const ['paid', 'auto_posted']))).get();
      final paidSubscriptionKeys = <String>{
        for (final period in paidPeriods)
          '${period.subscriptionId}_${RecurrenceCalculator.formatPeriodKey(period.dueDate)}',
      };

      final subscriptions = await (_db.select(
        _db.subscriptions,
      )..where((s) => s.status.equals('active'))).get();
      for (final sub in subscriptions) {
        final subCurrency = CurrencyCode.tryParse(sub.currency);
        if (!allowsCurrency(subCurrency)) continue;

        final cancellationDay = sub.cancellationDate != null
            ? _dateOnly(sub.cancellationDate!)
            : null;
        var cursor = _dateOnly(sub.nextBillingDate);
        final anchorDay = sub.startDate.day;
        var steps = 0;

        while (!cursor.isAfter(rangeEnd) && steps < _maxProjectionIterations) {
          if (cancellationDay != null && cursor.isAfter(cancellationDay)) {
            break;
          }
          if (!cursor.isBefore(rangeStart)) {
            final periodKey = RecurrenceCalculator.formatPeriodKey(cursor);
            if (!paidSubscriptionKeys.contains('${sub.id}_$periodKey')) {
              entries.add(
                CalendarEntry(
                  id: 'sub_${sub.id}_$periodKey',
                  source: CalendarItemSource.subscription,
                  sourceId: sub.id,
                  category: CalendarItemCategory.expected,
                  title: sub.name,
                  subtitle: _normalizeNullable(sub.notes),
                  dateTime: cursor,
                  isAllDay: true,
                  amountMinor: sub.amountMinor,
                  currency: subCurrency,
                  status: 'expected',
                  isOverdue: cursor.isBefore(today),
                  routePath: '/subscriptions/${sub.id}',
                  colorHex: '#7C3AED',
                ),
              );
            }
          }
          cursor = RecurrenceCalculator.nextBillingDate(
            current: cursor,
            billingFrequency: sub.billingFrequency,
            anchorDay: anchorDay,
            customIntervalDays: sub.customIntervalDays,
          );
          steps++;
        }
      }
    }

    // 6. Confirmed Transactions in range
    if (allowsCategory(CalendarItemCategory.confirmed)) {
      final transactions = await _db.select(_db.transactions).get();
      for (final tx in transactions) {
        final txDay = _dateOnly(tx.date);
        if (txDay.isBefore(rangeStart) || txDay.isAfter(rangeEnd)) continue;

        final txCurrency = CurrencyCode.tryParse(tx.currency);
        if (!allowsCurrency(txCurrency)) continue;

        final isInflow = tx.type == 'income' || tx.type == 'debt_collection';
        entries.add(
          CalendarEntry(
            id: 'tx_${tx.id}',
            source: CalendarItemSource.confirmedTransaction,
            sourceId: tx.id,
            category: CalendarItemCategory.confirmed,
            title: tx.description.trim().isNotEmpty
                ? tx.description.trim()
                : tx.type,
            subtitle:
                _normalizeNullable(tx.reference) ??
                _normalizeNullable(tx.notes),
            dateTime: tx.date,
            isAllDay: false,
            amountMinor: tx.amountMinor,
            currency: txCurrency,
            status: 'confirmed',
            isOverdue: false,
            routePath: '/transactions/new?type=${tx.type}&txId=${tx.id}',
            colorHex: isInflow ? '#059669' : '#DC2626',
          ),
        );
      }
    }

    entries.sort((a, b) {
      final timeCmp = a.dateTime.compareTo(b.dateTime);
      if (timeCmp != 0) return timeCmp;
      final catCmp = a.category.index.compareTo(b.category.index);
      if (catCmp != 0) return catCmp;
      final titleCmp = a.title.compareTo(b.title);
      if (titleCmp != 0) return titleCmp;
      return a.id.compareTo(b.id);
    });

    return entries;
  }

  // ---------------------------------------------------------------------------
  // Internal Helpers
  // ---------------------------------------------------------------------------

  SimpleSelectStatement<$CalendarEventsTable, CalendarEvent>
  _buildCustomEventsQuery({String? status}) {
    final query = _db.select(_db.calendarEvents);
    if (status != null) {
      _validateStatus(status);
      query.where((e) => e.status.equals(status));
    }
    query.orderBy([
      (e) => OrderingTerm.asc(e.startAt),
      (e) => OrderingTerm.asc(e.id),
    ]);
    return query;
  }

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Exact integer calendar day delta using UTC to remain immune to DST shifts.
  static int _calendarDaysBetween(DateTime from, DateTime to) {
    final fromUtc = DateTime.utc(from.year, from.month, from.day);
    final toUtc = DateTime.utc(to.year, to.month, to.day);
    return toUtc.difference(fromUtc).inDays;
  }

  String _validateTitle(String title) {
    final trimmed = title.trim();
    if (trimmed.isEmpty) {
      throw const ValidationException('Event title cannot be empty.');
    }
    if (trimmed.length > 200) {
      throw const ValidationException(
        'Event title must be at most 200 characters.',
      );
    }
    return trimmed;
  }

  void _validateEventType(String eventType) {
    if (!validEventTypes.contains(eventType)) {
      throw ValidationException('Invalid calendar event type: $eventType');
    }
  }

  void _validateRecurrence(String recurrence) {
    if (!validRecurrences.contains(recurrence)) {
      throw ValidationException('Invalid calendar recurrence: $recurrence');
    }
  }

  void _validateStatus(String status) {
    if (!validStatuses.contains(status)) {
      throw ValidationException('Invalid calendar event status: $status');
    }
  }

  int _validateAnchorDay(int anchorDay) {
    if (anchorDay < 1 || anchorDay > 31) {
      throw ValidationException(
        'Anchor day must be between 1 and 31 (got $anchorDay).',
      );
    }
    return anchorDay;
  }

  int? _resolveAnchorDay({
    required String recurrence,
    required DateTime startAt,
    int? explicitAnchorDay,
  }) {
    if (recurrence == 'monthly' || recurrence == 'yearly') {
      return explicitAnchorDay != null
          ? _validateAnchorDay(explicitAnchorDay)
          : startAt.day;
    }
    return null;
  }

  String _priorityColorHex(String priority) {
    return switch (priority) {
      'high' => '#DC2626',
      'low' => '#0F766E',
      _ => '#D97706',
    };
  }

  String? _normalizeNullable(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
