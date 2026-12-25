/// Pure Dart recurrence, billing period, and subscription equivalent engine.
///
/// Uses integer minor currency units with half-up rounding and preserves exact
/// month-end / leap-year anchor days (e.g., day 31 -> Feb 28/29 -> Mar 31).
class RecurrenceCalculator {
  RecurrenceCalculator._();

  static const Set<String> recurringFrequencies = {
    'weekly',
    'biweekly',
    'monthly',
    'custom',
  };

  static const Set<String> subscriptionFrequencies = {
    'weekly',
    'monthly',
    'quarterly',
    'semiannual',
    'annual',
    'custom',
  };

  /// Returns the number of days in the given Gregorian [year] and [month].
  static int daysInMonth(int year, int month) {
    final firstOfNext = month == 12
        ? DateTime(year + 1, 1, 1)
        : DateTime(year, month + 1, 1);
    return firstOfNext.subtract(const Duration(days: 1)).day;
  }

  /// Adds [months] to [year]/[month], clamping day to [anchorDay] or the
  /// target month's last day (preserving e.g. 31st or Feb 29 across months).
  static DateTime addMonthsClamped(
    DateTime base,
    int months, {
    int? anchorDay,
  }) {
    final targetDay = anchorDay ?? base.day;
    final totalMonths = (base.year * 12 + (base.month - 1)) + months;
    final newYear = totalMonths ~/ 12;
    final newMonth = (totalMonths % 12) + 1;
    final maxDay = daysInMonth(newYear, newMonth);
    final clampedDay = targetDay.clamp(1, maxDay);
    return DateTime(newYear, newMonth, clampedDay);
  }

  /// Normalizes a date to midnight local calendar day (no time drift).
  static DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Advances a scheduled date by one recurrence step for recurring income/expense.
  static DateTime nextRecurringDate({
    required DateTime current,
    required String frequency,
    int? anchorDay,
    int? customIntervalDays,
  }) {
    final base = dateOnly(current);
    return switch (frequency) {
      'weekly' => DateTime(base.year, base.month, base.day + 7),
      'biweekly' => DateTime(base.year, base.month, base.day + 14),
      'monthly' => addMonthsClamped(base, 1, anchorDay: anchorDay ?? base.day),
      'custom' => DateTime(
        base.year,
        base.month,
        base.day +
            ((customIntervalDays != null && customIntervalDays > 0)
                ? customIntervalDays
                : 30),
      ),
      _ => throw ArgumentError.value(
        frequency,
        'frequency',
        'Unsupported recurring frequency',
      ),
    };
  }

  /// Advances a billing date by one step for subscriptions.
  static DateTime nextBillingDate({
    required DateTime current,
    required String billingFrequency,
    int? anchorDay,
    int? customIntervalDays,
  }) {
    final base = dateOnly(current);
    return switch (billingFrequency) {
      'weekly' => DateTime(base.year, base.month, base.day + 7),
      'monthly' => addMonthsClamped(base, 1, anchorDay: anchorDay ?? base.day),
      'quarterly' => addMonthsClamped(
        base,
        3,
        anchorDay: anchorDay ?? base.day,
      ),
      'semiannual' => addMonthsClamped(
        base,
        6,
        anchorDay: anchorDay ?? base.day,
      ),
      'annual' => addMonthsClamped(base, 12, anchorDay: anchorDay ?? base.day),
      'custom' => DateTime(
        base.year,
        base.month,
        base.day +
            ((customIntervalDays != null && customIntervalDays > 0)
                ? customIntervalDays
                : 30),
      ),
      _ => throw ArgumentError.value(
        billingFrequency,
        'billingFrequency',
        'Unsupported subscription billing frequency',
      ),
    };
  }

  /// Computes the end date (inclusive) of a billing period starting at [periodStart].
  static DateTime billingPeriodEnd({
    required DateTime periodStart,
    required String billingFrequency,
    int? anchorDay,
    int? customIntervalDays,
  }) {
    final next = nextBillingDate(
      current: periodStart,
      billingFrequency: billingFrequency,
      anchorDay: anchorDay,
      customIntervalDays: customIntervalDays,
    );
    return DateTime(next.year, next.month, next.day - 1);
  }

  /// Generates all due calendar dates starting from [startFrom] up to and
  /// including [upToDate] (capped at [maxOccurrences] as a safety guard).
  static List<DateTime> generateDueRecurringDates({
    required DateTime startFrom,
    required DateTime upToDate,
    required String frequency,
    int? anchorDay,
    int? customIntervalDays,
    int maxOccurrences = 120,
  }) {
    final limit = dateOnly(upToDate);
    var cursor = dateOnly(startFrom);
    final effectiveAnchor = anchorDay ?? cursor.day;
    final results = <DateTime>[];

    while (!cursor.isAfter(limit) && results.length < maxOccurrences) {
      results.add(cursor);
      cursor = nextRecurringDate(
        current: cursor,
        frequency: frequency,
        anchorDay: effectiveAnchor,
        customIntervalDays: customIntervalDays,
      );
    }
    return results;
  }

  /// Generates expected occurrence dates within [rangeStart]..[rangeEnd]
  /// starting at [nextScheduledDate] (for projections, without mutating DB).
  static List<DateTime> projectOccurrencesInRange({
    required DateTime nextScheduledDate,
    required DateTime rangeStart,
    required DateTime rangeEnd,
    required String frequency,
    int? anchorDay,
    int? customIntervalDays,
    int maxOccurrences = 240,
  }) {
    final start = dateOnly(rangeStart);
    final end = dateOnly(rangeEnd);
    var cursor = dateOnly(nextScheduledDate);
    final effectiveAnchor = anchorDay ?? cursor.day;
    final results = <DateTime>[];
    var steps = 0;

    while (!cursor.isAfter(end) && steps < maxOccurrences) {
      if (!cursor.isBefore(start)) {
        results.add(cursor);
      }
      cursor = nextRecurringDate(
        current: cursor,
        frequency: frequency,
        anchorDay: effectiveAnchor,
        customIntervalDays: customIntervalDays,
      );
      steps++;
    }
    return results;
  }

  /// Converts a subscription billing amount into its monthly equivalent in
  /// integer minor units using half-up rounding.
  /// Always retain the original [amountMinor] when displaying to users.
  static int monthlyEquivalentMinor({
    required int amountMinor,
    required String billingFrequency,
    int? customIntervalDays,
  }) {
    if (amountMinor <= 0) return 0;
    return switch (billingFrequency) {
      'weekly' => _roundDiv(amountMinor * 52, 12),
      'monthly' => amountMinor,
      'quarterly' => _roundDiv(amountMinor, 3),
      'semiannual' => _roundDiv(amountMinor, 6),
      'annual' => _roundDiv(amountMinor, 12),
      'custom' => _roundDiv(
        amountMinor * 365,
        12 *
            ((customIntervalDays != null && customIntervalDays > 0)
                ? customIntervalDays
                : 30),
      ),
      _ => amountMinor,
    };
  }

  /// Converts a subscription billing amount into its annual equivalent in
  /// integer minor units using half-up rounding.
  static int annualEquivalentMinor({
    required int amountMinor,
    required String billingFrequency,
    int? customIntervalDays,
  }) {
    if (amountMinor <= 0) return 0;
    return switch (billingFrequency) {
      'weekly' => amountMinor * 52,
      'monthly' => amountMinor * 12,
      'quarterly' => amountMinor * 4,
      'semiannual' => amountMinor * 2,
      'annual' => amountMinor,
      'custom' => _roundDiv(
        amountMinor * 365,
        (customIntervalDays != null && customIntervalDays > 0)
            ? customIntervalDays
            : 30,
      ),
      _ => amountMinor * 12,
    };
  }

  /// Human-readable formula explanation for converting a billing amount to monthly.
  static String monthlyEquivalentFormula({
    required String billingFrequency,
    int? customIntervalDays,
  }) {
    return switch (billingFrequency) {
      'weekly' => '× 52 ÷ 12',
      'monthly' => '× 1',
      'quarterly' => '÷ 3',
      'semiannual' => '÷ 6',
      'annual' => '÷ 12',
      'custom' =>
        '× 365 ÷ (12 × ${(customIntervalDays != null && customIntervalDays > 0) ? customIntervalDays : 30})',
      _ => '× 1',
    };
  }

  /// Deterministic `YYYY-MM-DD` key for idempotency.
  static String formatPeriodKey(DateTime date) {
    final d = dateOnly(date);
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}-$m-$day';
  }

  static String recurringIncomeIdempotencyKey(
    int ruleId,
    DateTime scheduledDate,
  ) => 'rec_inc_${ruleId}_${formatPeriodKey(scheduledDate)}';

  static String recurringExpenseIdempotencyKey(
    int ruleId,
    DateTime scheduledDate,
  ) => 'rec_exp_${ruleId}_${formatPeriodKey(scheduledDate)}';

  static String subscriptionIdempotencyKey(
    int subscriptionId,
    DateTime dueDate,
  ) => 'sub_${subscriptionId}_${formatPeriodKey(dueDate)}';

  static int _roundDiv(int numerator, int denominator) {
    if (denominator <= 0) return 0;
    return (numerator + (denominator ~/ 2)) ~/ denominator;
  }
}
