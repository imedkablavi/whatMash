import 'dart:async';

import '../core/currency.dart';
import '../data/database/app_database.dart';
import '../data/repositories/subscription_repository.dart';
import '../data/repositories/transaction_repository.dart';
import 'balance_service.dart';
import 'native_bridge_service.dart';

/// Privacy-safe aggregate summary payload pushed to the Android Home Widget.
///
/// Keys in [toMap] match Kotlin `WidgetSnapshotStorage.kt` verbatim.
/// Never includes raw transactions, account numbers, or SMS text.
class WidgetSnapshot {
  const WidgetSnapshot({
    required this.hasData,
    required this.locale,
    required this.periodLabel,
    required this.incomeTry,
    required this.incomeUsd,
    required this.hasIncomeUsd,
    required this.outcomeTry,
    required this.outcomeUsd,
    required this.hasOutcomeUsd,
    required this.subscriptionsTry,
    required this.subscriptionsUsd,
    required this.hasSubscriptionsUsd,
    required this.updatedAtLabel,
  });

  final bool hasData;
  final String locale;
  final String periodLabel;
  final String incomeTry;
  final String incomeUsd;
  final bool hasIncomeUsd;
  final String outcomeTry;
  final String outcomeUsd;
  final bool hasOutcomeUsd;
  final String subscriptionsTry;
  final String subscriptionsUsd;
  final bool hasSubscriptionsUsd;
  final String updatedAtLabel;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'hasData': hasData,
    'locale': locale,
    'periodLabel': periodLabel,
    'incomeTry': incomeTry,
    'incomeUsd': incomeUsd,
    'hasIncomeUsd': hasIncomeUsd,
    'outcomeTry': outcomeTry,
    'outcomeUsd': outcomeUsd,
    'hasOutcomeUsd': hasOutcomeUsd,
    'subscriptionsTry': subscriptionsTry,
    'subscriptionsUsd': subscriptionsUsd,
    'hasSubscriptionsUsd': hasSubscriptionsUsd,
    'updatedAtLabel': updatedAtLabel,
  };
}

class WidgetSyncService {
  WidgetSyncService(
    AppDatabase db, {
    NativeBridgeService? nativeBridge,
    TransactionRepository? transactionRepository,
    SubscriptionRepository? subscriptionRepository,
    BalanceService? balanceService,
  }) : _nativeBridge = nativeBridge ?? NativeBridgeService(),
       _txRepo = transactionRepository ?? TransactionRepository(db),
       _subRepo = subscriptionRepository ?? SubscriptionRepository(db),
       _balanceService = balanceService ?? BalanceService(db);

  final NativeBridgeService _nativeBridge;
  final TransactionRepository _txRepo;
  final SubscriptionRepository _subRepo;
  final BalanceService _balanceService;

  Timer? _debounceTimer;

  /// Builds a privacy-safe widget snapshot with TRY and USD strictly separated.
  Future<WidgetSnapshot> buildSnapshot({
    required DateTime start,
    required DateTime end,
    required String periodLabel,
    required String localeCode,
    DateTime? updatedAt,
  }) async {
    final totals = await _txRepo.computePeriodIncomeExpense(
      start: start,
      end: end,
    );
    final subSummary = await _subRepo.getSubscriptionIndicatorSummary(
      start: start,
      end: end,
    );

    final snapshots = await _balanceService.computeAllSnapshots(
      activeOnly: true,
    );
    final hasData =
        snapshots.isNotEmpty ||
        !totals.income.isEmpty ||
        !totals.expense.isEmpty ||
        subSummary.activeCount > 0;

    final now = updatedAt ?? DateTime.now();
    final updatedAtLabel =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    return WidgetSnapshot(
      hasData: hasData,
      locale: localeCode,
      periodLabel: periodLabel,
      incomeTry: MoneyFormatter.format(
        totals.income.tryMinor,
        CurrencyCode.tryCurrency,
      ),
      incomeUsd: MoneyFormatter.format(
        totals.income.usdMinor,
        CurrencyCode.usd,
      ),
      hasIncomeUsd: totals.income.usdMinor != 0,
      outcomeTry: MoneyFormatter.format(
        totals.expense.tryMinor,
        CurrencyCode.tryCurrency,
      ),
      outcomeUsd: MoneyFormatter.format(
        totals.expense.usdMinor,
        CurrencyCode.usd,
      ),
      hasOutcomeUsd: totals.expense.usdMinor != 0,
      subscriptionsTry: MoneyFormatter.format(
        subSummary.monthlyCommitment.tryMinor,
        CurrencyCode.tryCurrency,
      ),
      subscriptionsUsd: MoneyFormatter.format(
        subSummary.monthlyCommitment.usdMinor,
        CurrencyCode.usd,
      ),
      hasSubscriptionsUsd: subSummary.monthlyCommitment.usdMinor != 0,
      updatedAtLabel: updatedAtLabel,
    );
  }

  /// Builds and pushes the latest snapshot to the native Android widget.
  Future<bool> syncSnapshot({
    required DateTime start,
    required DateTime end,
    required String periodLabel,
    required String localeCode,
  }) async {
    final snapshot = await buildSnapshot(
      start: start,
      end: end,
      periodLabel: periodLabel,
      localeCode: localeCode,
    );
    return _nativeBridge.updateWidgetSnapshot(snapshot.toMap());
  }

  /// Debounces reactive DB updates (default 300ms) to avoid spamming native IPC.
  void scheduleSync({
    required DateTime start,
    required DateTime end,
    required String periodLabel,
    required String localeCode,
    Duration delay = const Duration(milliseconds: 300),
  }) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(delay, () {
      unawaited(
        syncSnapshot(
          start: start,
          end: end,
          periodLabel: periodLabel,
          localeCode: localeCode,
        ),
      );
    });
  }

  void dispose() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
  }
}
