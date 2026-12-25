import 'package:drift/drift.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../core/currency.dart';
import '../core/errors/app_exception.dart';
import '../data/database/app_database.dart';
import '../data/repositories/debt_repository.dart';
import 'native_bridge_service.dart';

class NotificationActionIds {
  NotificationActionIds._();

  static const String addIncome = 'add_income';
  static const String addExpense = 'add_expense';
  static const String payInstallment = 'pay_installment';
  static const String reviewSuggestion = 'review_suggestion';

  static String? payloadForAction(String? actionId) {
    return switch (actionId) {
      addIncome => '/transactions/new?type=income',
      addExpense => '/transactions/new?type=expense',
      payInstallment => '/debts',
      reviewSuggestion => '/settings/monitoring/pending',
      _ => null,
    };
  }
}

abstract class NotificationClientAdapter {
  Future<void> initialize({required void Function(String payload) onTap});

  Future<void> cancelAll();

  Future<void> cancelNotification(int id);

  Future<void> scheduleNotification({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required String channelId,
    required String channelName,
    required String payload,
    required bool useExactAlarm,
    List<AndroidNotificationAction> actions = const [],
    DateTimeComponents? matchDateTimeComponents,
  });

  Future<void> showImmediate({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required String payload,
    List<AndroidNotificationAction> actions = const [],
  });
}

class _FlutterLocalNotificationsAdapter implements NotificationClientAdapter {
  _FlutterLocalNotificationsAdapter(this._plugin);

  final FlutterLocalNotificationsPlugin _plugin;

  @override
  Future<void> initialize({
    required void Function(String payload) onTap,
  }) async {
    const androidSettings = AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );
    const settings = InitializationSettings(android: androidSettings);
    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        final actionPayload = NotificationActionIds.payloadForAction(
          response.actionId,
        );
        final payload = actionPayload ?? response.payload;
        if (payload != null && payload.isNotEmpty) {
          onTap(payload);
        }
      },
    );
  }

  @override
  Future<void> cancelAll() => _plugin.cancelAll();

  @override
  Future<void> cancelNotification(int id) => _plugin.cancel(id);

  @override
  Future<void> scheduleNotification({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required String channelId,
    required String channelName,
    required String payload,
    required bool useExactAlarm,
    List<AndroidNotificationAction> actions = const [],
    DateTimeComponents? matchDateTimeComponents,
  }) {
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        channelId,
        channelName,
        importance: Importance.high,
        priority: Priority.high,
        actions: actions,
      ),
    );
    return _plugin.zonedSchedule(
      id,
      title,
      body,
      scheduledDate,
      details,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      androidScheduleMode: useExactAlarm
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
      payload: payload,
      matchDateTimeComponents: matchDateTimeComponents,
    );
  }

  @override
  Future<void> showImmediate({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required String payload,
    List<AndroidNotificationAction> actions = const [],
  }) {
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        channelId,
        channelName,
        importance: Importance.high,
        priority: Priority.high,
        actions: actions,
      ),
    );
    return _plugin.show(id, title, body, details, payload: payload);
  }
}

class NotificationService {
  NotificationService(
    this._db, {
    NativeBridgeService? nativeBridge,
    FlutterLocalNotificationsPlugin? plugin,
    NotificationClientAdapter? adapter,
  }) : _nativeBridge = nativeBridge ?? NativeBridgeService(),
       _adapter =
           adapter ??
           _FlutterLocalNotificationsAdapter(
             plugin ?? FlutterLocalNotificationsPlugin(),
           ),
       _debtRepo = DebtRepository(_db);

  final AppDatabase _db;
  final NativeBridgeService _nativeBridge;
  final NotificationClientAdapter _adapter;
  final DebtRepository _debtRepo;

  static const String _channelReminders = 'whatmash_reminders';
  static const String _channelDebts = 'whatmash_debts';
  static const String _channelRecurring = 'whatmash_recurring';
  static const String _channelSubscriptions = 'whatmash_subscriptions';
  static const String _channelSuggestions = 'whatmash_suggestions';
  static const String _channelUpdates = 'whatmash_updates';
  static const String _channelTodo = 'whatmash_todo';
  static const String _channelBudgets = 'whatmash_budgets';
  static const String _channelCalendar = 'whatmash_calendar';

  static const int _dailyBaseId = 1000;
  static const int _monthlyBaseId = 2000;
  static const int _debtBaseId = 5000;
  static const int _recurringIncomeBaseId = 6000;
  static const int _recurringExpenseBaseId = 7000;
  static const int _subscriptionBaseId = 8000;
  static const int _suggestionBaseId = 9000;
  static const int _updateReadyNotificationId = 9950;
  static const int _updateFailedNotificationId = 9951;
  static const int _testNotificationId = 9999;
  static const int _todoReminderBaseId = 10000;
  static const int _todoUpcomingBaseId = 11000;
  static const int _todoOverdueBaseId = 12000;
  static const int _budgetAlertBaseId = 13000;
  static const int _calendarEventBaseId = 14000;

  static int budgetAlertNotificationId(int budgetId, int thresholdPercent) {
    final slot = (budgetId % 450) * 2;
    return _budgetAlertBaseId + slot + (thresholdPercent >= 100 ? 1 : 0);
  }

  static int calendarEventNotificationId(int eventId) {
    return _calendarEventBaseId + (eventId % 1000);
  }

  bool _timezoneInitialized = false;
  bool _pluginInitialized = false;

  Future<void> initialize({
    void Function(String payload)? onNotificationTap,
  }) async {
    await _ensureTimezone();
    if (_pluginInitialized) return;
    try {
      await _adapter.initialize(
        onTap: (payload) => onNotificationTap?.call(payload),
      );
      _pluginInitialized = true;
    } on MissingPluginException {
      // Safe fallback in tests / unsupported platforms.
    } on PlatformException {
      // Safe fallback if OS denies setup.
    }
  }

  // ---------------------------------------------------------------------------
  // Rule CRUD
  // ---------------------------------------------------------------------------

  Stream<List<NotificationRule>> watchRules() {
    return (_db.select(_db.notificationRules)..orderBy([
          (r) => OrderingTerm.asc(r.ruleType),
          (r) => OrderingTerm.asc(r.dayOfMonth),
          (r) => OrderingTerm.asc(r.id),
        ]))
        .watch();
  }

  Future<List<NotificationRule>> getRules() {
    return (_db.select(_db.notificationRules)..orderBy([
          (r) => OrderingTerm.asc(r.ruleType),
          (r) => OrderingTerm.asc(r.dayOfMonth),
          (r) => OrderingTerm.asc(r.id),
        ]))
        .get();
  }

  Future<void> updateRule({
    required int id,
    String? title,
    int? hour,
    int? minute,
    int? dayOfMonth,
    int? daysBeforeDue,
    bool? isEnabled,
  }) async {
    if (hour != null && (hour < 0 || hour > 23)) {
      throw ValidationException('Hour must be between 0 and 23 (got $hour).');
    }
    if (minute != null && (minute < 0 || minute > 59)) {
      throw ValidationException(
        'Minute must be between 0 and 59 (got $minute).',
      );
    }
    if (dayOfMonth != null && (dayOfMonth < 1 || dayOfMonth > 31)) {
      throw ValidationException(
        'Day of month must be between 1 and 31 (got $dayOfMonth).',
      );
    }
    if (daysBeforeDue != null && daysBeforeDue < 0) {
      throw const ValidationException('Days before due cannot be negative.');
    }

    final existing = await (_db.select(
      _db.notificationRules,
    )..where((r) => r.id.equals(id))).getSingleOrNull();
    if (existing == null) {
      throw ValidationException('Notification rule not found (id=$id).');
    }

    await (_db.update(
      _db.notificationRules,
    )..where((r) => r.id.equals(id))).write(
      NotificationRulesCompanion(
        title: title != null ? Value(title.trim()) : const Value.absent(),
        hour: hour != null ? Value(hour) : const Value.absent(),
        minute: minute != null ? Value(minute) : const Value.absent(),
        dayOfMonth: dayOfMonth != null
            ? Value(dayOfMonth)
            : const Value.absent(),
        daysBeforeDue: daysBeforeDue != null
            ? Value(daysBeforeDue)
            : const Value.absent(),
        isEnabled: isEnabled != null ? Value(isEnabled) : const Value.absent(),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<int> addCustomMonthlyRule(
    int dayOfMonth,
    int hour,
    int minute, {
    String? title,
  }) async {
    if (dayOfMonth < 1 || dayOfMonth > 31) {
      throw ValidationException(
        'Day of month must be between 1 and 31 (got $dayOfMonth).',
      );
    }
    if (hour < 0 || hour > 23) {
      throw ValidationException('Hour must be between 0 and 23 (got $hour).');
    }
    if (minute < 0 || minute > 59) {
      throw ValidationException(
        'Minute must be between 0 and 59 (got $minute).',
      );
    }

    final now = DateTime.now();
    return _db
        .into(_db.notificationRules)
        .insert(
          NotificationRulesCompanion.insert(
            ruleType: 'monthly',
            title: (title != null && title.trim().isNotEmpty)
                ? title.trim()
                : 'Monthly Review - Day $dayOfMonth',
            hour: Value(hour),
            minute: Value(minute),
            dayOfMonth: Value(dayOfMonth),
            isEnabled: const Value(true),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> deleteRule(int id) async {
    final deleted = await (_db.delete(
      _db.notificationRules,
    )..where((r) => r.id.equals(id))).go();
    if (deleted == 0) {
      throw ValidationException('Notification rule not found (id=$id).');
    }
  }

  // ---------------------------------------------------------------------------
  // Scheduling
  // ---------------------------------------------------------------------------

  /// Cancels and reschedules all enabled reminders and up to 40 upcoming/overdue
  /// debt installments. Never throws if permissions are denied.
  Future<void> rescheduleAllRules({required bool isArabic}) async {
    await _ensureTimezone();

    final permissionGranted = await _nativeBridge
        .isNotificationPermissionGranted();
    final canExact = await _nativeBridge.canScheduleExactAlarms();

    try {
      await _adapter.cancelAll();
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }

    // Even if OS reports false on unsupported platform/tests, still attempt
    // gracefully when adapter is injected; on real Android deny stops safely.
    final sdkInt = await _nativeBridge.getAndroidSdkInt();
    if (sdkInt >= 33 && !permissionGranted) {
      return;
    }

    final rules = await getRules();
    final now = tz.TZDateTime.now(tz.local);

    final quickActions = [
      AndroidNotificationAction(
        NotificationActionIds.addIncome,
        isArabic ? 'إضافة دخل' : 'Gelir Ekle',
        showsUserInterface: true,
      ),
      AndroidNotificationAction(
        NotificationActionIds.addExpense,
        isArabic ? 'إضافة مصروف' : 'Gider Ekle',
        showsUserInterface: true,
      ),
    ];

    final debtActions = [
      AndroidNotificationAction(
        NotificationActionIds.payInstallment,
        isArabic ? 'دفع القسط' : 'Taksit Öde',
        showsUserInterface: true,
      ),
    ];

    var monthlyIdx = 0;
    NotificationRule? debtRule;

    for (final rule in rules) {
      if (!rule.isEnabled) continue;

      if (rule.ruleType == 'daily') {
        final nextDaily = _nextDailyOccurrence(now, rule.hour, rule.minute);
        await _safeSchedule(
          id: _dailyBaseId + rule.id,
          title: 'WhatMash',
          body: isArabic
              ? 'هل سجلت دخل ومصاريف اليوم؟'
              : 'Bugünkü gelir ve giderlerinizi kaydettiniz mi?',
          scheduledDate: nextDaily,
          channelId: _channelReminders,
          channelName: isArabic ? 'التذكيرات اليومية' : 'Günlük Hatırlatıcılar',
          payload: '/transactions/new?type=expense',
          useExactAlarm: canExact,
          actions: quickActions,
          matchDateTimeComponents: DateTimeComponents.time,
        );
      } else if (rule.ruleType == 'monthly') {
        final day = (rule.dayOfMonth ?? 1).clamp(1, 31);
        final nextMonthly = _nextMonthlyOccurrence(
          now,
          day,
          rule.hour,
          rule.minute,
        );
        await _safeSchedule(
          id: _monthlyBaseId + monthlyIdx,
          title: isArabic ? 'مراجعة مالية شهرية' : 'Aylık Finansal Kontrol',
          body: isArabic
              ? 'راجع أرصدتك ومصاريفك ليوم $day من الشهر.'
              : 'Ayın $day. günü için bakiyelerinizi ve harcamalarınızı kontrol edin.',
          scheduledDate: nextMonthly,
          channelId: _channelReminders,
          channelName: isArabic ? 'التذكيرات الشهرية' : 'Aylık Hatırlatıcılar',
          payload: '/reports',
          useExactAlarm: canExact,
          actions: quickActions,
          matchDateTimeComponents: day <= 28
              ? DateTimeComponents.dayOfMonthAndTime
              : null,
        );
        monthlyIdx++;
      } else if (rule.ruleType == 'debt_reminder') {
        debtRule = rule;
      }
    }

    if (debtRule != null) {
      final daysBefore = debtRule.daysBeforeDue ?? 2;
      final upcoming = await _debtRepo.getUpcomingInstallments(
        daysAhead: 90,
        now: now,
      );
      final limited = upcoming.take(40).toList();

      for (var i = 0; i < limited.length; i++) {
        final item = limited[i];
        final due = item.installment.dueDate;
        var reminderTime = tz.TZDateTime(
          tz.local,
          due.year,
          due.month,
          due.day,
          debtRule.hour,
          debtRule.minute,
        ).subtract(Duration(days: daysBefore));

        if (!reminderTime.isAfter(now)) {
          // Schedule overdue/imminent reminder for the next minute(s)
          reminderTime = now.add(Duration(minutes: 2 + i));
        }

        final amountText = MoneyFormatter.format(
          item.remainingMinor,
          item.currency,
        );
        final title = item.isOverdue
            ? (isArabic ? 'قسط متأخر' : 'Gecikmiş Taksit')
            : (isArabic ? 'تذكير بقسط قادم' : 'Yaklaşan Taksit Hatırlatması');
        final body = isArabic
            ? '${item.debt.counterparty} — $amountText (قسط #${item.installment.installmentNumber})'
            : '${item.debt.counterparty} — $amountText (Taksit #${item.installment.installmentNumber})';

        await _safeSchedule(
          id: _debtBaseId + i,
          title: title,
          body: body,
          scheduledDate: reminderTime,
          channelId: _channelDebts,
          channelName: isArabic ? 'تذكيرات الديون' : 'Borç Hatırlatıcıları',
          payload: '/debts',
          useExactAlarm: canExact,
          actions: debtActions,
        );
      }
    }

    // -------------------------------------------------------------------------
    // Recurring Income Reminders (ID base 6000, payload /income)
    // -------------------------------------------------------------------------
    final activeIncomeRules =
        await (_db.select(_db.recurringIncomeRules)
              ..where((r) => r.status.equals('active'))
              ..orderBy([(r) => OrderingTerm.asc(r.nextScheduledDate)]))
            .get();
    final lookaheadLimit = now.add(const Duration(days: 90));

    var recIncOffset = 0;
    for (final rule in activeIncomeRules) {
      if (recIncOffset >= 40) break;
      final scheduled = tz.TZDateTime(
        tz.local,
        rule.nextScheduledDate.year,
        rule.nextScheduledDate.month,
        rule.nextScheduledDate.day,
        9,
        0,
      );
      if (scheduled.isAfter(lookaheadLimit)) continue;

      final daysBefore = rule.reminderDaysBefore < 0
          ? 0
          : rule.reminderDaysBefore;
      var reminderTime = scheduled.subtract(Duration(days: daysBefore));
      if (!reminderTime.isAfter(now)) {
        reminderTime = now.add(Duration(minutes: 2 + recIncOffset));
      }

      final amountText = MoneyFormatter.format(
        rule.amountMinor,
        CurrencyCode.fromCode(rule.currency),
      );
      await _safeSchedule(
        id: _recurringIncomeBaseId + (rule.id % 1000),
        title: isArabic ? 'دخل متكرر قادم' : 'Yaklaşan Düzenli Gelir',
        body: isArabic
            ? '${rule.name} — $amountText'
            : '${rule.name} — $amountText',
        scheduledDate: reminderTime,
        channelId: _channelRecurring,
        channelName: isArabic ? 'العمليات المتكررة' : 'Düzenli İşlemler',
        payload: '/income',
        useExactAlarm: canExact,
      );
      recIncOffset++;
    }

    // -------------------------------------------------------------------------
    // Recurring Expense Reminders (ID base 7000, payload /expenses)
    // -------------------------------------------------------------------------
    final activeExpenseRules =
        await (_db.select(_db.recurringExpenseRules)
              ..where((r) => r.status.equals('active'))
              ..orderBy([(r) => OrderingTerm.asc(r.nextScheduledDate)]))
            .get();

    var recExpOffset = 0;
    for (final rule in activeExpenseRules) {
      if (recExpOffset >= 40) break;
      final scheduled = tz.TZDateTime(
        tz.local,
        rule.nextScheduledDate.year,
        rule.nextScheduledDate.month,
        rule.nextScheduledDate.day,
        9,
        0,
      );
      if (scheduled.isAfter(lookaheadLimit)) continue;

      final daysBefore = rule.reminderDaysBefore < 0
          ? 0
          : rule.reminderDaysBefore;
      var reminderTime = scheduled.subtract(Duration(days: daysBefore));
      if (!reminderTime.isAfter(now)) {
        reminderTime = now.add(Duration(minutes: 2 + recExpOffset));
      }

      final amountText = MoneyFormatter.format(
        rule.amountMinor,
        CurrencyCode.fromCode(rule.currency),
      );
      await _safeSchedule(
        id: _recurringExpenseBaseId + (rule.id % 1000),
        title: isArabic ? 'مصروف متكرر قادم' : 'Yaklaşan Düzenli Gider',
        body: isArabic
            ? '${rule.name} — $amountText'
            : '${rule.name} — $amountText',
        scheduledDate: reminderTime,
        channelId: _channelRecurring,
        channelName: isArabic ? 'العمليات المتكررة' : 'Düzenli İşlemler',
        payload: '/expenses',
        useExactAlarm: canExact,
      );
      recExpOffset++;
    }

    // -------------------------------------------------------------------------
    // Subscription Renewal Reminders (ID base 8000, payload /subscriptions)
    // -------------------------------------------------------------------------
    final activeSubs =
        await (_db.select(_db.subscriptions)
              ..where(
                (s) =>
                    s.status.equals('active') & s.reminderEnabled.equals(true),
              )
              ..orderBy([(s) => OrderingTerm.asc(s.nextBillingDate)]))
            .get();
    final unpaidPeriods =
        await (_db.select(_db.subscriptionBillingPeriods)
              ..where((p) => p.status.equals('unpaid'))
              ..orderBy([(p) => OrderingTerm.asc(p.dueDate)]))
            .get();
    final earliestUnpaidBySub = <int, SubscriptionBillingPeriod>{};
    for (final period in unpaidPeriods) {
      earliestUnpaidBySub.putIfAbsent(period.subscriptionId, () => period);
    }

    final scheduledSubIds = <int>{};
    var subOffset = 0;
    for (final sub in activeSubs) {
      if (subOffset >= 40) break;
      if (!scheduledSubIds.add(sub.id)) continue;

      final unpaid = earliestUnpaidBySub[sub.id];
      final targetDate = unpaid != null ? unpaid.dueDate : sub.nextBillingDate;
      final targetAmountMinor = unpaid?.amountMinor ?? sub.amountMinor;
      final scheduled = tz.TZDateTime(
        tz.local,
        targetDate.year,
        targetDate.month,
        targetDate.day,
        9,
        30,
      );
      if (unpaid == null && scheduled.isAfter(lookaheadLimit)) continue;

      final daysBefore = sub.reminderDaysBefore < 0
          ? 0
          : sub.reminderDaysBefore;
      var reminderTime = scheduled.subtract(Duration(days: daysBefore));
      if (!reminderTime.isAfter(now)) {
        reminderTime = now.add(Duration(minutes: 2 + subOffset));
      }

      final amountText = MoneyFormatter.format(
        targetAmountMinor,
        CurrencyCode.fromCode(sub.currency),
      );
      final title = unpaid != null
          ? (isArabic ? 'اشتراك غير مدفوع' : 'Ödenmemiş Abonelik')
          : (isArabic
                ? 'تذكير بتجديد اشتراك'
                : 'Abonelik Yenileme Hatırlatması');
      await _safeSchedule(
        id: _subscriptionBaseId + (sub.id % 1000),
        title: title,
        body: isArabic
            ? '${sub.name} — $amountText'
            : '${sub.name} — $amountText',
        scheduledDate: reminderTime,
        channelId: _channelSubscriptions,
        channelName: isArabic
            ? 'تذكيرات الاشتراكات'
            : 'Abonelik Hatırlatıcıları',
        payload: '/subscriptions',
        useExactAlarm: canExact,
      );
      subOffset++;
    }

    // -------------------------------------------------------------------------
    // Todo Task Reminders (ID bases 10000 / 11000 / 12000, payload /todo/:id)
    // -------------------------------------------------------------------------
    final todoSettings = await _getTodoNotificationSettings();
    final todoRemindersEnabled = todoSettings?.remindersEnabled ?? true;
    if (todoRemindersEnabled) {
      final upcomingEnabled = todoSettings?.upcomingEnabled ?? true;
      final upcomingMinutesBefore = todoSettings?.upcomingMinutesBefore ?? 60;
      final overdueEnabled = todoSettings?.overdueEnabled ?? true;
      final overdueNotifyHour = todoSettings?.overdueNotifyHour ?? 9;
      final overdueNotifyMinute = todoSettings?.overdueNotifyMinute ?? 0;

      final activeTasks =
          await (_db.select(_db.todoTasks)..where(
                (t) =>
                    t.status.isNotIn(const ['completed', 'cancelled']) &
                    (t.reminderAt.isNotNull() | t.dueDate.isNotNull()),
              ))
              .get();

      DateTime? soonestDate(TodoTask t) {
        final r = t.reminderAt;
        final d = t.dueDate;
        if (r != null && d != null) return r.isBefore(d) ? r : d;
        return r ?? d;
      }

      activeTasks.sort((a, b) {
        final sa = soonestDate(a);
        final sb = soonestDate(b);
        if (sa == null && sb == null) return a.id.compareTo(b.id);
        if (sa == null) return 1;
        if (sb == null) return -1;
        final cmp = sa.compareTo(sb);
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });

      for (final task in activeTasks.take(40)) {
        await _scheduleTaskRemindersInternal(
          task,
          isArabic: isArabic,
          now: now,
          canExact: canExact,
          upcomingEnabled: upcomingEnabled,
          upcomingMinutesBefore: upcomingMinutesBefore,
          overdueEnabled: overdueEnabled,
          overdueNotifyHour: overdueNotifyHour,
          overdueNotifyMinute: overdueNotifyMinute,
        );
      }
    }

    // -------------------------------------------------------------------------
    // Calendar Event Reminders (ID base 14000, payload /calendar)
    // -------------------------------------------------------------------------
    await rescheduleCalendarEventReminders(isArabic: isArabic);
  }

  /// Cancels all 3 deterministic notification IDs associated with [taskId].
  Future<void> cancelTaskReminders(int taskId) async {
    final slot = taskId % 900;
    for (final id in [
      _todoReminderBaseId + slot,
      _todoUpcomingBaseId + slot,
      _todoOverdueBaseId + slot,
    ]) {
      try {
        await _adapter.cancelNotification(id);
      } on MissingPluginException {
        // Safe fallback in tests / unsupported platforms.
      } on PlatformException {
        // Safe fallback if OS denies cancellation.
      }
    }
  }

  /// Cancels existing reminders for [task] and reschedules applicable exact,
  /// upcoming, and overdue reminders. Never schedules for completed or
  /// cancelled tasks.
  Future<void> scheduleTaskReminders(
    TodoTask task, {
    required bool isArabic,
    DateTime? nowOverride,
  }) async {
    await _ensureTimezone();
    await cancelTaskReminders(task.id);

    if (task.status == 'completed' || task.status == 'cancelled') {
      return;
    }

    final settings = await _getTodoNotificationSettings();
    final remindersEnabled = settings?.remindersEnabled ?? true;
    if (!remindersEnabled) return;

    if (!await _canPostNotifications()) return;
    final canExact = await _nativeBridge.canScheduleExactAlarms();
    final now = nowOverride != null
        ? _toLocalTz(nowOverride)
        : tz.TZDateTime.now(tz.local);

    await _scheduleTaskRemindersInternal(
      task,
      isArabic: isArabic,
      now: now,
      canExact: canExact,
      upcomingEnabled: settings?.upcomingEnabled ?? true,
      upcomingMinutesBefore: settings?.upcomingMinutesBefore ?? 60,
      overdueEnabled: settings?.overdueEnabled ?? true,
      overdueNotifyHour: settings?.overdueNotifyHour ?? 9,
      overdueNotifyMinute: settings?.overdueNotifyMinute ?? 0,
    );
  }

  Future<void> _scheduleTaskRemindersInternal(
    TodoTask task, {
    required bool isArabic,
    required tz.TZDateTime now,
    required bool canExact,
    required bool upcomingEnabled,
    required int upcomingMinutesBefore,
    required bool overdueEnabled,
    required int overdueNotifyHour,
    required int overdueNotifyMinute,
  }) async {
    if (task.status == 'completed' || task.status == 'cancelled') {
      return;
    }

    final slot = task.id % 900;
    final channelName = isArabic ? 'تذكيرات المهام' : 'Görev Hatırlatıcıları';
    final payload = '/todo/${task.id}';

    // 1. Exact reminderAt notification (base 10000)
    if (task.reminderAt != null) {
      final reminderTime = _toLocalTz(task.reminderAt!);
      if (reminderTime.isAfter(now)) {
        await _safeSchedule(
          id: _todoReminderBaseId + slot,
          title: isArabic ? 'تذكير بمهمة' : 'Görev Hatırlatması',
          body: task.title,
          scheduledDate: reminderTime,
          channelId: _channelTodo,
          channelName: channelName,
          payload: payload,
          useExactAlarm: canExact,
        );
      }
    }

    // 2. Upcoming due date notification (base 11000)
    if (upcomingEnabled && task.dueDate != null) {
      final dueTime = _toLocalTz(task.dueDate!);
      final minutesBefore = upcomingMinutesBefore < 0
          ? 0
          : upcomingMinutesBefore;
      final upcomingTime = dueTime.subtract(Duration(minutes: minutesBefore));
      if (upcomingTime.isAfter(now)) {
        await _safeSchedule(
          id: _todoUpcomingBaseId + slot,
          title: isArabic ? 'مهمة قادمة قريباً' : 'Yaklaşan Görev',
          body: task.title,
          scheduledDate: upcomingTime,
          channelId: _channelTodo,
          channelName: channelName,
          payload: payload,
          useExactAlarm: canExact,
        );
      }
    }

    // 3. Overdue daily reminder notification (base 12000)
    if (overdueEnabled && task.dueDate != null) {
      final due = task.dueDate!;
      final dueDay = DateTime(due.year, due.month, due.day);
      final today = DateTime(now.year, now.month, now.day);
      if (dueDay.isBefore(today)) {
        final nextOverdue = _nextDailyOccurrence(
          now,
          overdueNotifyHour.clamp(0, 23),
          overdueNotifyMinute.clamp(0, 59),
        );
        await _safeSchedule(
          id: _todoOverdueBaseId + slot,
          title: isArabic ? 'مهمة متأخرة' : 'Gecikmiş Görev',
          body: task.title,
          scheduledDate: nextOverdue,
          channelId: _channelTodo,
          channelName: channelName,
          payload: payload,
          useExactAlarm: canExact,
          matchDateTimeComponents: DateTimeComponents.time,
        );
      }
    }
  }

  Future<void> showTestNotification({required bool isArabic}) async {
    try {
      await _adapter.showImmediate(
        id: _testNotificationId,
        title: 'WhatMash',
        body: isArabic
            ? 'هل سجلت دخل ومصاريف اليوم؟'
            : 'Bugünkü gelir ve giderlerinizi kaydettiniz mi?',
        channelId: _channelSuggestions,
        channelName: isArabic ? 'إشعار تجريبي' : 'Test Bildirimi',
        payload: '/transactions/new?type=expense',
        actions: [
          AndroidNotificationAction(
            NotificationActionIds.addIncome,
            isArabic ? 'إضافة دخل' : 'Gelir Ekle',
            showsUserInterface: true,
          ),
          AndroidNotificationAction(
            NotificationActionIds.addExpense,
            isArabic ? 'إضافة مصروف' : 'Gider Ekle',
            showsUserInterface: true,
          ),
        ],
      );
    } on MissingPluginException {
      // Safe fallback.
    } on PlatformException {
      // Safe fallback.
    }
  }

  Future<void> showSuggestionNotification({
    required int id,
    required String bankOrSender,
    required String snippet,
    required bool isArabic,
  }) async {
    try {
      await _adapter.showImmediate(
        id: _suggestionBaseId + (id % 900),
        title: isArabic
            ? 'اقتراح عملية بنكية: $bankOrSender'
            : 'Banka İşlem Önerisi: $bankOrSender',
        body: snippet,
        channelId: _channelSuggestions,
        channelName: isArabic ? 'اقتراحات البنوك' : 'Banka Önerileri',
        payload: '/settings/monitoring/pending',
        actions: [
          AndroidNotificationAction(
            NotificationActionIds.reviewSuggestion,
            isArabic ? 'مراجعة' : 'İncele',
            showsUserInterface: true,
          ),
        ],
      );
    } on MissingPluginException {
      // Safe fallback.
    } on PlatformException {
      // Safe fallback.
    }
  }

  Future<void> showUpdateReadyNotification({
    required bool isArabic,
    required String versionName,
  }) async {
    try {
      await _adapter.showImmediate(
        id: _updateReadyNotificationId,
        title: isArabic
            ? 'تحديث WhatMash جاهز للتثبيت'
            : 'WhatMash Güncellemesi Hazır',
        body: isArabic
            ? 'الإصدار $versionName تم التحقق منه محلياً. اضغط للموافقة على التثبيت.'
            : '$versionName sürümü yerel olarak doğrulandı. Kurulumu onaylamak için dokunun.',
        channelId: _channelUpdates,
        channelName: isArabic
            ? 'تحديثات المطور (LAN)'
            : 'Geliştirici Güncellemeleri (LAN)',
        payload: '/settings/developer-updates',
      );
    } on MissingPluginException {
      // Safe fallback.
    } on PlatformException {
      // Safe fallback.
    }
  }

  Future<void> showUpdateFailedNotification({
    required bool isArabic,
    required String reason,
  }) async {
    try {
      await _adapter.showImmediate(
        id: _updateFailedNotificationId,
        title: isArabic
            ? 'فشل تحديث WhatMash'
            : 'WhatMash Güncellemesi Başarısız',
        body: reason,
        channelId: _channelUpdates,
        channelName: isArabic
            ? 'تحديثات المطور (LAN)'
            : 'Geliştirici Güncellemeleri (LAN)',
        payload: '/settings/developer-updates',
      );
    } on MissingPluginException {
      // Safe fallback.
    } on PlatformException {
      // Safe fallback.
    }
  }

  // ---------------------------------------------------------------------------
  // Budget Threshold Alerts (ID range 13000..13899, payload /budgets)
  // ---------------------------------------------------------------------------

  Future<void> notifyBudgetThreshold({
    required int budgetId,
    required String budgetName,
    required int thresholdPercent,
    required String spentFormatted,
    required String limitFormatted,
    bool isArabic = true,
  }) async {
    final id = budgetAlertNotificationId(budgetId, thresholdPercent);
    final isExceeded = thresholdPercent >= 100;
    final title = isExceeded
        ? (isArabic
              ? 'تم تجاوز الميزانية: $budgetName'
              : 'Bütçe Aşıldı: $budgetName')
        : (isArabic
              ? 'تنبيه ميزانية ($thresholdPercent%): $budgetName'
              : 'Bütçe Uyarısı (%$thresholdPercent): $budgetName');
    final body = isArabic
        ? 'تم إنفاق $spentFormatted من أصل $limitFormatted.'
        : '$limitFormatted limitinden $spentFormatted harcandı.';
    try {
      await _adapter.showImmediate(
        id: id,
        title: title,
        body: body,
        channelId: _channelBudgets,
        channelName: isArabic ? 'تنبيهات الميزانية' : 'Bütçe Uyarıları',
        payload: '/budgets',
      );
    } on MissingPluginException {
      // Safe fallback in tests / unsupported platforms.
    } on PlatformException {
      // Safe fallback if OS denies notification display.
    }
  }

  // ---------------------------------------------------------------------------
  // Calendar Event Reminders (ID range 14000..14999, payload /calendar)
  // ---------------------------------------------------------------------------

  /// Cancels the deterministic notification ID associated with [eventId].
  Future<void> cancelCalendarEventReminder(int eventId) async {
    final id = calendarEventNotificationId(eventId);
    try {
      await _adapter.cancelNotification(id);
    } on MissingPluginException {
      // Safe fallback in tests / unsupported platforms.
    } on PlatformException {
      // Safe fallback if OS denies cancellation.
    }
  }

  /// Cancels any existing reminder for [event] and schedules a new reminder
  /// when the event is active, has a non-null [CalendarEvent.reminderMinutesBefore],
  /// and its reminder time is strictly in the future.
  Future<void> scheduleCalendarEventReminder(
    CalendarEvent event, {
    bool isArabic = true,
    DateTime? nowOverride,
  }) async {
    await _ensureTimezone();
    await cancelCalendarEventReminder(event.id);

    if (event.status != 'active' || event.reminderMinutesBefore == null) {
      return;
    }
    if (!await _canPostNotifications()) return;

    final now = nowOverride != null
        ? _toLocalTz(nowOverride)
        : tz.TZDateTime.now(tz.local);
    final canExact = await _nativeBridge.canScheduleExactAlarms();

    await _scheduleCalendarEventReminderInternal(
      event,
      isArabic: isArabic,
      now: now,
      canExact: canExact,
    );
  }

  /// Synchronizes reminders for all calendar events: cancels reminders for
  /// completed, cancelled, reminder-less, or past events and schedules up to
  /// 40 upcoming active reminders.
  Future<void> rescheduleCalendarEventReminders({
    bool isArabic = true,
    DateTime? nowOverride,
  }) async {
    await _ensureTimezone();
    final canPost = await _canPostNotifications();
    final canExact = canPost
        ? await _nativeBridge.canScheduleExactAlarms()
        : false;
    final now = nowOverride != null
        ? _toLocalTz(nowOverride)
        : tz.TZDateTime.now(tz.local);

    final events = await (_db.select(
      _db.calendarEvents,
    )..orderBy([(e) => OrderingTerm.asc(e.startAt)])).get();

    final eligible = <({CalendarEvent event, tz.TZDateTime reminderTime})>[];
    for (final event in events) {
      final reminderMinutes = event.reminderMinutesBefore;
      if (event.status != 'active' || reminderMinutes == null) {
        await cancelCalendarEventReminder(event.id);
        continue;
      }

      final clampedMinutes = reminderMinutes < 0 ? 0 : reminderMinutes;
      final reminderTime = _toLocalTz(
        event.startAt,
      ).subtract(Duration(minutes: clampedMinutes));
      if (!reminderTime.isAfter(now)) {
        await cancelCalendarEventReminder(event.id);
        continue;
      }

      eligible.add((event: event, reminderTime: reminderTime));
    }

    if (!canPost) return;

    eligible.sort((a, b) {
      final cmp = a.reminderTime.compareTo(b.reminderTime);
      return cmp != 0 ? cmp : a.event.id.compareTo(b.event.id);
    });

    for (final entry in eligible.take(40)) {
      await _scheduleCalendarEventReminderInternal(
        entry.event,
        isArabic: isArabic,
        now: now,
        canExact: canExact,
      );
    }
  }

  Future<void> _scheduleCalendarEventReminderInternal(
    CalendarEvent event, {
    required bool isArabic,
    required tz.TZDateTime now,
    required bool canExact,
  }) async {
    final reminderMinutes = event.reminderMinutesBefore;
    if (event.status != 'active' || reminderMinutes == null) {
      return;
    }

    final clampedMinutes = reminderMinutes < 0 ? 0 : reminderMinutes;
    final reminderTime = _toLocalTz(
      event.startAt,
    ).subtract(Duration(minutes: clampedMinutes));
    if (!reminderTime.isAfter(now)) {
      return;
    }

    final matchComponents = switch (event.recurrence) {
      'daily' => DateTimeComponents.time,
      'weekly' => DateTimeComponents.dayOfWeekAndTime,
      'monthly' when reminderTime.day <= 28 =>
        DateTimeComponents.dayOfMonthAndTime,
      _ => null,
    };

    await _safeSchedule(
      id: calendarEventNotificationId(event.id),
      title: isArabic ? 'تذكير بحدث' : 'Etkinlik Hatırlatması',
      body: event.title,
      scheduledDate: reminderTime,
      channelId: _channelCalendar,
      channelName: isArabic ? 'تذكيرات التقويم' : 'Takvim Hatırlatıcıları',
      payload: '/calendar',
      useExactAlarm: canExact,
      matchDateTimeComponents: matchComponents,
    );
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  Future<bool> _canPostNotifications() async {
    final sdkInt = await _nativeBridge.getAndroidSdkInt();
    if (sdkInt >= 33) {
      return _nativeBridge.isNotificationPermissionGranted();
    }
    return true;
  }

  Future<TodoNotificationSetting?> _getTodoNotificationSettings() {
    return (_db.select(
      _db.todoNotificationSettings,
    )..where((s) => s.id.equals(1))).getSingleOrNull();
  }

  tz.TZDateTime _toLocalTz(DateTime dateTime) {
    return tz.TZDateTime(
      tz.local,
      dateTime.year,
      dateTime.month,
      dateTime.day,
      dateTime.hour,
      dateTime.minute,
      dateTime.second,
    );
  }

  Future<void> _ensureTimezone() async {
    if (_timezoneInitialized) return;
    tz_data.initializeTimeZones();
    try {
      final tzName = await _nativeBridge.getDeviceTimezone();
      tz.setLocalLocation(tz.getLocation(tzName));
    } catch (_) {
      tz.setLocalLocation(tz.UTC);
    }
    _timezoneInitialized = true;
  }

  Future<void> _safeSchedule({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required String channelId,
    required String channelName,
    required String payload,
    required bool useExactAlarm,
    List<AndroidNotificationAction> actions = const [],
    DateTimeComponents? matchDateTimeComponents,
  }) async {
    try {
      await _adapter.scheduleNotification(
        id: id,
        title: title,
        body: body,
        scheduledDate: scheduledDate,
        channelId: channelId,
        channelName: channelName,
        payload: payload,
        useExactAlarm: useExactAlarm,
        actions: actions,
        matchDateTimeComponents: matchDateTimeComponents,
      );
    } on PlatformException {
      // Fallback to inexact alarm if exact alarm permission is denied at runtime.
      if (useExactAlarm) {
        try {
          await _adapter.scheduleNotification(
            id: id,
            title: title,
            body: body,
            scheduledDate: scheduledDate,
            channelId: channelId,
            channelName: channelName,
            payload: payload,
            useExactAlarm: false,
            actions: actions,
            matchDateTimeComponents: matchDateTimeComponents,
          );
        } catch (_) {
          // Swallow safely.
        }
      }
    } on MissingPluginException {
      // Safe fallback on desktop / tests.
    }
  }

  tz.TZDateTime _nextDailyOccurrence(tz.TZDateTime now, int hour, int minute) {
    var scheduled = tz.TZDateTime(
      tz.local,
      now.year,
      now.month,
      now.day,
      hour,
      minute,
    );
    if (!scheduled.isAfter(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }
    return scheduled;
  }

  tz.TZDateTime _nextMonthlyOccurrence(
    tz.TZDateTime now,
    int desiredDay,
    int hour,
    int minute,
  ) {
    var year = now.year;
    var month = now.month;
    var lastDay = DateTime(year, month + 1, 0).day;
    var day = desiredDay > lastDay ? lastDay : desiredDay;
    var candidate = tz.TZDateTime(tz.local, year, month, day, hour, minute);

    if (!candidate.isAfter(now)) {
      month += 1;
      if (month > 12) {
        month = 1;
        year += 1;
      }
      lastDay = DateTime(year, month + 1, 0).day;
      day = desiredDay > lastDay ? lastDay : desiredDay;
      candidate = tz.TZDateTime(tz.local, year, month, day, hour, minute);
    }
    return candidate;
  }
}
