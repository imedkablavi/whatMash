import 'package:drift/drift.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/currency.dart';
import '../core/updates/update_models.dart';
import '../data/database/app_database.dart';
import '../data/repositories/bank_account_repository.dart';
import '../data/repositories/budget_repository.dart';
import '../data/repositories/category_repository.dart';
import '../data/repositories/debt_repository.dart';
import '../data/repositories/recurring_repository.dart';
import '../data/repositories/savings_repository.dart';
import '../data/repositories/split_transaction_repository.dart';
import '../data/repositories/subscription_repository.dart';
import '../data/repositories/todo_repository.dart';
import '../data/repositories/transaction_repository.dart';
import '../services/app_lock_service.dart';
import '../services/backup_service.dart';
import '../services/balance_service.dart';
import '../services/bank_monitoring_service.dart';
import '../services/calendar_service.dart';
import '../services/exchange_rate_service.dart';
import '../services/insights_service.dart';
import '../services/lan_diagnostic_service.dart';
import '../services/lan_update_service.dart';
import '../services/monthly_review_service.dart';
import '../services/native_bridge_service.dart';
import '../services/notification_service.dart';
import '../services/receipt_service.dart';
import '../services/report_service.dart';
import '../services/statements/statement_import_service.dart';
import '../services/widget_sync_service.dart';

// -----------------------------------------------------------------------------
// Core infrastructure providers (overridable in tests)
// -----------------------------------------------------------------------------

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final nativeBridgeProvider = Provider<NativeBridgeService>((ref) {
  return NativeBridgeService();
});

final balanceServiceProvider = Provider<BalanceService>((ref) {
  return BalanceService(ref.watch(appDatabaseProvider));
});

final bankAccountRepoProvider = Provider<BankAccountRepository>((ref) {
  return BankAccountRepository(
    ref.watch(appDatabaseProvider),
    balanceService: ref.watch(balanceServiceProvider),
  );
});

final categoryRepoProvider = Provider<CategoryRepository>((ref) {
  return CategoryRepository(ref.watch(appDatabaseProvider));
});

final transactionRepoProvider = Provider<TransactionRepository>((ref) {
  return TransactionRepository(ref.watch(appDatabaseProvider));
});

final debtRepoProvider = Provider<DebtRepository>((ref) {
  return DebtRepository(ref.watch(appDatabaseProvider));
});

final recurringRepoProvider = Provider<RecurringRepository>((ref) {
  return RecurringRepository(ref.watch(appDatabaseProvider));
});

final subscriptionRepoProvider = Provider<SubscriptionRepository>((ref) {
  return SubscriptionRepository(ref.watch(appDatabaseProvider));
});

final todoRepoProvider = Provider<TodoRepository>((ref) {
  return TodoRepository(ref.watch(appDatabaseProvider));
});

final splitTransactionRepoProvider = Provider<SplitTransactionRepository>((
  ref,
) {
  return SplitTransactionRepository(ref.watch(appDatabaseProvider));
});

final budgetRepoProvider = Provider<BudgetRepository>((ref) {
  return BudgetRepository(ref.watch(appDatabaseProvider));
});

final savingsRepoProvider = Provider<SavingsRepository>((ref) {
  return SavingsRepository(ref.watch(appDatabaseProvider));
});

final calendarServiceProvider = Provider<CalendarService>((ref) {
  return CalendarService(ref.watch(appDatabaseProvider));
});

final insightsServiceProvider = Provider<InsightsService>((ref) {
  return InsightsService(ref.watch(appDatabaseProvider));
});

final receiptServiceProvider = Provider<ReceiptService>((ref) {
  final bridge = ref.watch(nativeBridgeProvider);
  return ReceiptService(
    ref.watch(appDatabaseProvider),
    nativeBridge: bridge,
    thumbnailGenerator: (sourcePath, outputPath, maxDim) =>
        bridge.generateImageThumbnail(
          sourcePath: sourcePath,
          outputPath: outputPath,
          maxDim: maxDim,
        ),
  );
});

final monthlyReviewServiceProvider = Provider<MonthlyReviewService>((ref) {
  return MonthlyReviewService(ref.watch(appDatabaseProvider));
});

final exchangeRateServiceProvider = Provider<ExchangeRateService>((ref) {
  return ExchangeRateService(ref.watch(appDatabaseProvider));
});

final lanDiagnosticServiceProvider = Provider<LanDiagnosticService>((ref) {
  final service = LanDiagnosticService(ref.watch(appDatabaseProvider));
  ref.onDispose(service.dispose);
  return service;
});

final widgetSyncServiceProvider = Provider<WidgetSyncService>((ref) {
  final service = WidgetSyncService(
    ref.watch(appDatabaseProvider),
    nativeBridge: ref.watch(nativeBridgeProvider),
    transactionRepository: ref.watch(transactionRepoProvider),
    subscriptionRepository: ref.watch(subscriptionRepoProvider),
    balanceService: ref.watch(balanceServiceProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

final reportServiceProvider = Provider<ReportService>((ref) {
  return ReportService(
    ref.watch(appDatabaseProvider),
    balanceService: ref.watch(balanceServiceProvider),
  );
});

final statementImportServiceProvider = Provider<StatementImportService>((ref) {
  return StatementImportService(ref.watch(appDatabaseProvider));
});

final notificationServiceProvider = Provider<NotificationService>((ref) {
  return NotificationService(
    ref.watch(appDatabaseProvider),
    nativeBridge: ref.watch(nativeBridgeProvider),
  );
});

final backupServiceProvider = Provider<BackupService>((ref) {
  return BackupService(ref.watch(appDatabaseProvider));
});

final appLockServiceProvider = Provider<AppLockService>((ref) {
  return AppLockService();
});

final bankMonitoringServiceProvider = Provider<BankMonitoringService>((ref) {
  return BankMonitoringService(
    ref.watch(appDatabaseProvider),
    nativeBridge: ref.watch(nativeBridgeProvider),
  );
});

final lanUpdateServiceProvider = Provider<LanUpdateService>((ref) {
  final service = LanUpdateService(
    db: ref.watch(appDatabaseProvider),
    nativeBridge: ref.watch(nativeBridgeProvider),
    backupService: ref.watch(backupServiceProvider),
    notificationService: ref.watch(notificationServiceProvider),
    isArabicProvider: () => ref.read(localeProvider).languageCode == 'ar',
  );
  ref.onDispose(service.dispose);
  return service;
});

class LanUpdateStateNotifier extends StateNotifier<LanUpdateState> {
  LanUpdateStateNotifier(this._service) : super(_service.state) {
    _service.stateNotifier.addListener(_onStateChanged);
  }

  final LanUpdateService _service;

  void _onStateChanged() {
    state = _service.stateNotifier.value;
  }

  @override
  void dispose() {
    _service.stateNotifier.removeListener(_onStateChanged);
    super.dispose();
  }
}

final lanUpdateStateProvider =
    StateNotifierProvider<LanUpdateStateNotifier, LanUpdateState>((ref) {
      return LanUpdateStateNotifier(ref.watch(lanUpdateServiceProvider));
    });

// -----------------------------------------------------------------------------
// Settings: Locale (Arabic default RTL / Turkish LTR) & ThemeMode
// -----------------------------------------------------------------------------

class LocaleNotifier extends StateNotifier<Locale> {
  LocaleNotifier(this._db) : super(const Locale('ar')) {
    _load();
  }

  final AppDatabase _db;

  Future<void> _load() async {
    final row = await (_db.select(
      _db.appSettings,
    )..where((s) => s.key.equals('locale'))).getSingleOrNull();
    if (row != null && (row.value == 'ar' || row.value == 'tr')) {
      state = Locale(row.value);
    }
  }

  Future<void> setLocale(String languageCode) async {
    if (languageCode != 'ar' && languageCode != 'tr') return;
    state = Locale(languageCode);
    await _db
        .into(_db.appSettings)
        .insertOnConflictUpdate(
          AppSettingsCompanion.insert(
            key: 'locale',
            value: languageCode,
            updatedAt: Value(DateTime.now()),
          ),
        );
  }
}

final localeProvider = StateNotifierProvider<LocaleNotifier, Locale>((ref) {
  return LocaleNotifier(ref.watch(appDatabaseProvider));
});

class ThemeModeNotifier extends StateNotifier<ThemeMode> {
  ThemeModeNotifier(this._db) : super(ThemeMode.system) {
    _load();
  }

  final AppDatabase _db;

  Future<void> _load() async {
    final row = await (_db.select(
      _db.appSettings,
    )..where((s) => s.key.equals('theme_mode'))).getSingleOrNull();
    state = switch (row?.value) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    state = mode;
    final serialized = switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    await _db
        .into(_db.appSettings)
        .insertOnConflictUpdate(
          AppSettingsCompanion.insert(
            key: 'theme_mode',
            value: serialized,
            updatedAt: Value(DateTime.now()),
          ),
        );
  }
}

final themeModeProvider = StateNotifierProvider<ThemeModeNotifier, ThemeMode>((
  ref,
) {
  return ThemeModeNotifier(ref.watch(appDatabaseProvider));
});

// -----------------------------------------------------------------------------
// App Lock State
// -----------------------------------------------------------------------------

final appUnlockedProvider = StateProvider<bool>((ref) => true);

// -----------------------------------------------------------------------------
// Reactive Data Streams
// -----------------------------------------------------------------------------

final banksProvider = StreamProvider<List<Bank>>((ref) {
  return ref.watch(bankAccountRepoProvider).watchBanks();
});

final accountsWithBalancesProvider = StreamProvider<List<AccountWithBalance>>((
  ref,
) {
  return ref.watch(bankAccountRepoProvider).watchAccountsWithBalances();
});

final activeAccountsWithBalancesProvider =
    StreamProvider<List<AccountWithBalance>>((ref) {
      return ref
          .watch(bankAccountRepoProvider)
          .watchAccountsWithBalances(activeOnly: true);
    });

final banksWithAccountsProvider = StreamProvider<List<BankWithAccounts>>((ref) {
  return ref.watch(bankAccountRepoProvider).watchBanksWithAccounts();
});

final allCategoriesProvider = StreamProvider<List<Category>>((ref) {
  return ref.watch(categoryRepoProvider).watchCategories(includeArchived: true);
});

final expenseCategoriesProvider = StreamProvider<List<Category>>((ref) {
  return ref
      .watch(categoryRepoProvider)
      .watchCategories(kind: 'expense', includeArchived: false);
});

final incomeCategoriesProvider = StreamProvider<List<Category>>((ref) {
  return ref
      .watch(categoryRepoProvider)
      .watchCategories(kind: 'income', includeArchived: false);
});

final debtSummariesProvider = StreamProvider<List<DebtSummary>>((ref) {
  return ref.watch(debtRepoProvider).watchDebtSummaries();
});

final pendingSuggestionsProvider = StreamProvider<List<PendingBankSuggestion>>((
  ref,
) {
  return ref.watch(bankMonitoringServiceProvider).watchPendingSuggestions();
});

final monitoredSendersProvider = StreamProvider<List<MonitoredBankSender>>((
  ref,
) {
  return ref.watch(bankMonitoringServiceProvider).watchSenders();
});

final notificationRulesProvider = StreamProvider<List<NotificationRule>>((ref) {
  return ref.watch(notificationServiceProvider).watchRules();
});

final recurringIncomeRulesProvider =
    StreamProvider<List<RecurringRuleWithMeta>>((ref) {
      return ref.watch(recurringRepoProvider).watchIncomeRules();
    });

final recurringExpenseRulesProvider =
    StreamProvider<List<RecurringRuleWithMeta>>((ref) {
      return ref.watch(recurringRepoProvider).watchExpenseRules();
    });

final pendingIncomeOccurrencesProvider =
    StreamProvider<List<RecurringOccurrence>>((ref) {
      return ref
          .watch(recurringRepoProvider)
          .watchOccurrences(ruleKind: 'income', status: 'pending');
    });

final pendingExpenseOccurrencesProvider =
    StreamProvider<List<RecurringOccurrence>>((ref) {
      return ref
          .watch(recurringRepoProvider)
          .watchOccurrences(ruleKind: 'expense', status: 'pending');
    });

final subscriptionsWithMetaProvider =
    StreamProvider<List<SubscriptionWithMeta>>((ref) {
      return ref.watch(subscriptionRepoProvider).watchSubscriptions();
    });

final subscriptionBillingHistoryProvider =
    StreamProvider<List<SubscriptionBillingPeriod>>((ref) {
      return ref.watch(subscriptionRepoProvider).watchBillingHistory();
    });

final statementBatchesProvider = StreamProvider<List<StatementImportBatche>>((
  ref,
) {
  return ref.watch(statementImportServiceProvider).watchBatches();
});

final todoDashboardSummaryProvider = StreamProvider<TodoDashboardSummary>((
  ref,
) {
  return ref.watch(todoRepoProvider).watchDashboardSummary();
});

final todoCategoriesProvider = StreamProvider<List<TodoCategory>>((ref) {
  return ref.watch(todoRepoProvider).watchCategories(includeArchived: true);
});

final todoNotificationSettingsProvider =
    StreamProvider<TodoNotificationSetting>((ref) {
      return ref.watch(todoRepoProvider).watchNotificationSettings();
    });

final budgetsProvider = StreamProvider<List<Budget>>((ref) {
  return ref.watch(budgetRepoProvider).watchBudgets(includeInactive: true);
});

final savingsGoalSummariesProvider = StreamProvider<List<SavingsGoalSummary>>((
  ref,
) {
  return ref.watch(savingsRepoProvider).watchGoalSummaries();
});

final calendarEventsProvider = StreamProvider<List<CalendarEvent>>((ref) {
  return ref.watch(calendarServiceProvider).watchCustomEvents();
});

final receiptsProvider = StreamProvider<List<ReceiptAttachment>>((ref) {
  return ref.watch(receiptServiceProvider).watchReceipts();
});

final accountBalanceSnapshotsProvider =
    StreamProvider<List<AccountBalanceSnapshot>>((ref) {
      return ref.watch(balanceServiceProvider).watchAllSnapshots();
    });

final activeExchangeRateProvider = StreamProvider<ExchangeRateView?>((ref) {
  return ref.watch(exchangeRateServiceProvider).watchActiveRate();
});

// -----------------------------------------------------------------------------
// Dashboard Filter & Data
// -----------------------------------------------------------------------------

enum DashboardPeriod { daily, weekly, monthly, previousMonth, yearly, custom }

class DashboardFilterState {
  const DashboardFilterState({
    this.period = DashboardPeriod.monthly,
    this.customStart,
    this.customEnd,
    this.bankId,
    this.accountId,
    this.currency,
    this.categoryId,
  });

  final DashboardPeriod period;
  final DateTime? customStart;
  final DateTime? customEnd;
  final int? bankId;
  final int? accountId;
  final CurrencyCode? currency;
  final int? categoryId;

  ({DateTime start, DateTime end}) resolveRange([DateTime? nowOverride]) {
    final now = nowOverride ?? DateTime.now();
    switch (period) {
      case DashboardPeriod.daily:
        return (
          start: DateTime(now.year, now.month, now.day),
          end: DateTime(now.year, now.month, now.day, 23, 59, 59, 999),
        );
      case DashboardPeriod.weekly:
        final weekday = now.weekday;
        final startDay = DateTime(
          now.year,
          now.month,
          now.day,
        ).subtract(Duration(days: weekday - 1));
        final endDay = startDay.add(const Duration(days: 6));
        return (
          start: startDay,
          end: DateTime(endDay.year, endDay.month, endDay.day, 23, 59, 59, 999),
        );
      case DashboardPeriod.monthly:
        final start = DateTime(now.year, now.month, 1);
        final end = DateTime(now.year, now.month + 1, 0, 23, 59, 59, 999);
        return (start: start, end: end);
      case DashboardPeriod.previousMonth:
        final start = DateTime(now.year, now.month - 1, 1);
        final end = DateTime(now.year, now.month, 0, 23, 59, 59, 999);
        return (start: start, end: end);
      case DashboardPeriod.yearly:
        return (
          start: DateTime(now.year, 1, 1),
          end: DateTime(now.year, 12, 31, 23, 59, 59, 999),
        );
      case DashboardPeriod.custom:
        final s = customStart ?? DateTime(now.year, now.month, 1);
        final e = customEnd ?? now;
        return (
          start: DateTime(s.year, s.month, s.day),
          end: DateTime(e.year, e.month, e.day, 23, 59, 59, 999),
        );
    }
  }

  DashboardFilterState copyWith({
    DashboardPeriod? period,
    DateTime? customStart,
    DateTime? customEnd,
    int? bankId,
    bool clearBankId = false,
    int? accountId,
    bool clearAccountId = false,
    CurrencyCode? currency,
    bool clearCurrency = false,
    int? categoryId,
    bool clearCategoryId = false,
  }) {
    return DashboardFilterState(
      period: period ?? this.period,
      customStart: customStart ?? this.customStart,
      customEnd: customEnd ?? this.customEnd,
      bankId: clearBankId ? null : (bankId ?? this.bankId),
      accountId: clearAccountId ? null : (accountId ?? this.accountId),
      currency: clearCurrency ? null : (currency ?? this.currency),
      categoryId: clearCategoryId ? null : (categoryId ?? this.categoryId),
    );
  }
}

final dashboardFilterProvider = StateProvider<DashboardFilterState>((ref) {
  return const DashboardFilterState();
});

final activityFeedProvider = StreamProvider<List<ActivityEntry>>((ref) {
  return ref.watch(transactionRepoProvider).watchActivityFeed();
});

/// Helper to build a short localized period label for the Android home widget.
String formatWidgetPeriodLabel(
  DashboardFilterState filter,
  String localeCode, [
  DateTime? nowOverride,
]) {
  final range = filter.resolveRange(nowOverride);
  final s = range.start;
  final e = range.end;
  final isTr = localeCode == 'tr';
  return switch (filter.period) {
    DashboardPeriod.daily =>
      '${s.year}-${s.month.toString().padLeft(2, '0')}-${s.day.toString().padLeft(2, '0')}',
    DashboardPeriod.weekly => isTr ? 'Bu Hafta' : 'هذا الأسبوع',
    DashboardPeriod.monthly || DashboardPeriod.previousMonth =>
      '${s.year}-${s.month.toString().padLeft(2, '0')}',
    DashboardPeriod.yearly => '${s.year}',
    DashboardPeriod.custom => '${s.month}/${s.day}–${e.month}/${e.day}',
  };
}
