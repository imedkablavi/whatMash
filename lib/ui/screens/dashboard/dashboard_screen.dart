import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../data/repositories/debt_repository.dart';
import '../../../data/repositories/recurring_repository.dart';
import '../../../data/repositories/subscription_repository.dart';
import '../../../data/repositories/todo_repository.dart';
import '../../../data/repositories/transaction_repository.dart';
import '../../../providers/app_providers.dart';
import '../../../services/balance_service.dart';
import '../../../services/exchange_rate_service.dart';
import '../../widgets/common_widgets.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  CurrencyCode _chartCurrency = CurrencyCode.tryCurrency;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final filter = ref.watch(dashboardFilterProvider);
    final range = filter.resolveRange();

    final accountsAsync = ref.watch(accountsWithBalancesProvider);
    final feedAsync = ref.watch(activityFeedProvider);
    final debtsAsync = ref.watch(debtSummariesProvider);
    final pendingAsync = ref.watch(pendingSuggestionsProvider);
    final banksAsync = ref.watch(banksProvider);
    final categoriesAsync = ref.watch(allCategoriesProvider);
    final indicatorsAsync = ref.watch(_dashboardIndicatorsProvider(filter));
    final todoSummaryAsync = ref.watch(todoDashboardSummaryProvider);
    final activeRateAsync = ref.watch(activeExchangeRateProvider);
    final activeRate = activeRateAsync.valueOrNull;

    final accounts = accountsAsync.valueOrNull ?? const <AccountWithBalance>[];
    final feed = feedAsync.valueOrNull ?? const <ActivityEntry>[];
    final debts = debtsAsync.valueOrNull ?? const <DebtSummary>[];
    final pending = pendingAsync.valueOrNull ?? const <PendingBankSuggestion>[];
    final banks = banksAsync.valueOrNull ?? const <Bank>[];
    final categories = categoriesAsync.valueOrNull ?? const <Category>[];

    final accountMap = {for (final a in accounts) a.account.id: a};

    // Current available balance (strictly active, non-archived accounts in
    // active banks unless a specific account is selected). Period date filters
    // apply to flows/reports only — never to the current available balance.
    var availableTotals = const CurrencyTotals();
    for (final item in accounts) {
      if (filter.accountId != null) {
        if (item.account.id != filter.accountId) continue;
      } else {
        if (!BalanceService.isEligibleForAvailableBalance(
          item.account,
          item.bank,
        )) {
          continue;
        }
      }
      if (filter.bankId != null && item.bank.id != filter.bankId) continue;
      if (filter.currency != null && item.currency != filter.currency) continue;
      availableTotals = availableTotals.add(
        item.currency,
        item.currentBalanceMinor,
      );
    }

    final nowLocal = DateTime.now();
    final todayStart = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
    final isHistoricalPeriod = range.end.isBefore(todayStart);
    final historicalTotalsAsync = isHistoricalPeriod
        ? ref.watch(_historicalPeriodEndBalanceProvider(filter))
        : null;

    // Filter activity feed by dashboard filter
    final filteredFeed = feed.where((entry) {
      if (entry.date.isBefore(range.start) || entry.date.isAfter(range.end)) {
        return false;
      }
      if (entry.isTransfer) {
        if (filter.categoryId != null) return false;
        final tr = entry.transfer!;
        if (filter.accountId != null &&
            tr.sourceAccountId != filter.accountId &&
            tr.destinationAccountId != filter.accountId) {
          return false;
        }
        if (filter.bankId != null) {
          final srcBank = accountMap[tr.sourceAccountId]?.bank.id;
          final dstBank = accountMap[tr.destinationAccountId]?.bank.id;
          if (srcBank != filter.bankId && dstBank != filter.bankId) {
            return false;
          }
        }
        if (filter.currency != null &&
            tr.sourceCurrency != filter.currency!.code &&
            tr.destinationCurrency != filter.currency!.code) {
          return false;
        }
        return true;
      }

      final tx = entry.transaction!;
      if (filter.accountId != null && tx.accountId != filter.accountId) {
        return false;
      }
      if (filter.bankId != null &&
          accountMap[tx.accountId]?.bank.id != filter.bankId) {
        return false;
      }
      if (filter.currency != null && tx.currency != filter.currency!.code) {
        return false;
      }
      if (filter.categoryId != null && tx.categoryId != filter.categoryId) {
        return false;
      }
      return true;
    }).toList();

    // Period income & expense (ordinary income/expense ONLY; excludes transfers & debt cash flows)
    var periodIncome = const CurrencyTotals();
    var periodExpense = const CurrencyTotals();
    for (final entry in filteredFeed) {
      if (entry.isTransfer) continue;
      final tx = entry.transaction!;
      if (tx.isVoided) continue;
      final curr = CurrencyCode.fromCode(tx.currency);
      if (tx.type == 'income') {
        periodIncome = periodIncome.add(curr, tx.amountMinor);
      } else if (tx.type == 'expense') {
        periodExpense = periodExpense.add(curr, tx.amountMinor);
      }
    }
    final periodNet = CurrencyTotals(
      tryMinor: periodIncome.tryMinor - periodExpense.tryMinor,
      usdMinor: periodIncome.usdMinor - periodExpense.usdMinor,
    );

    // Debts overview (separate TRY & USD)
    var owedByMe = const CurrencyTotals();
    var owedToMe = const CurrencyTotals();
    final upcomingInstallments = <_UpcomingItem>[];

    for (final summary in debts) {
      if (filter.currency != null && summary.currency != filter.currency) {
        continue;
      }
      if (filter.accountId != null &&
          summary.debt.linkedAccountId != filter.accountId) {
        continue;
      }
      if (filter.bankId != null && summary.linkedBank?.id != filter.bankId) {
        continue;
      }

      if (summary.remainingMinor > 0) {
        if (summary.debt.direction == 'owed_by_me') {
          owedByMe = owedByMe.add(summary.currency, summary.remainingMinor);
        } else {
          owedToMe = owedToMe.add(summary.currency, summary.remainingMinor);
        }
      }

      for (final inst in summary.installments) {
        final rem = inst.amountMinor - inst.paidMinor;
        if (inst.status == 'paid' || rem <= 0) continue;
        final isOverdue = inst.dueDate.isBefore(todayStart);
        upcomingInstallments.add(
          _UpcomingItem(
            debt: summary.debt,
            installment: inst,
            remainingMinor: rem,
            currency: summary.currency,
            isOverdue: isOverdue,
          ),
        );
      }
    }
    upcomingInstallments.sort(
      (a, b) => a.installment.dueDate.compareTo(b.installment.dueDate),
    );

    final hasActiveFilters =
        filter.bankId != null ||
        filter.accountId != null ||
        filter.currency != null ||
        filter.categoryId != null;

    final chartCurrency = filter.currency ?? _chartCurrency;
    final trendPoints = _buildMonthlyTrend(
      feed: feed,
      currency: chartCurrency,
      accountMap: accountMap,
      filter: filter,
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('appName')),
        actions: [
          IconButton(
            tooltip: l10n.tr('todoTitle'),
            icon: const Icon(Icons.checklist_rounded),
            onPressed: () => context.push('/todo'),
          ),
          IconButton(
            tooltip: l10n.tr('reports'),
            icon: const Icon(Icons.bar_chart_rounded),
            onPressed: () => context.push('/settings/reports'),
          ),
          IconButton(
            tooltip: l10n.tr('filters'),
            icon: hasActiveFilters
                ? Badge(smallSize: 8, child: const Icon(Icons.tune_rounded))
                : const Icon(Icons.tune_rounded),
            onPressed: () => _openFilterSheet(
              context,
              banks: banks,
              accounts: accounts,
              categories: categories,
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(accountsWithBalancesProvider);
          ref.invalidate(activityFeedProvider);
          ref.invalidate(debtSummariesProvider);
          ref.invalidate(pendingSuggestionsProvider);
          ref.invalidate(recurringIncomeRulesProvider);
          ref.invalidate(recurringExpenseRulesProvider);
          ref.invalidate(pendingIncomeOccurrencesProvider);
          ref.invalidate(pendingExpenseOccurrencesProvider);
          ref.invalidate(subscriptionsWithMetaProvider);
          ref.invalidate(subscriptionBillingHistoryProvider);
          ref.invalidate(todoDashboardSummaryProvider);
        },
        child: ListView(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 28),
          children: [
            if (pending.isNotEmpty) ...[
              _PendingSuggestionsBanner(
                count: pending.length,
                onTap: () => context.push('/settings/monitoring/pending'),
              ),
              const SizedBox(height: 12),
            ],
            _HeroBalanceCard(
              totals: availableTotals,
              hasActiveFilters: hasActiveFilters,
              historicalPeriodEndTotals: historicalTotalsAsync?.valueOrNull,
              historicalAsOfDate: isHistoricalPeriod ? range.end : null,
              activeRate: activeRate,
              informationalSummary:
                  activeRate != null && !availableTotals.isEmpty
                  ? ref
                        .read(exchangeRateServiceProvider)
                        .computeInformationalAssetsInUsd(
                          totals: availableTotals,
                          rateView: activeRate,
                        )
                  : null,
              onClearFilters: () =>
                  ref.read(dashboardFilterProvider.notifier).state =
                      const DashboardFilterState(),
            ),
            const SizedBox(height: 18),
            SectionHeader(title: l10n.tr('sectionCommitments')),
            const SizedBox(height: 8),
            _ThreeFinancialIndicatorsSection(
              data: indicatorsAsync.valueOrNull,
              periodLabel: _periodLabel(filter, l10n),
              onTapIncome: () => context.push('/income'),
              onTapOutcome: () => context.push('/expenses'),
              onTapSubscriptions: () => context.push('/subscriptions'),
            ),
            const SizedBox(height: 14),
            _PeriodSummaryCard(
              income: periodIncome,
              expense: periodExpense,
              net: periodNet,
              periodLabel: _periodLabel(filter, l10n),
            ),
            const SizedBox(height: 16),
            _TodoSummaryCard(
              summary: todoSummaryAsync.valueOrNull,
              onOpenTodo: () => context.push('/todo'),
              onAddTask: () => context.push('/todo/new'),
            ),
            const SizedBox(height: 18),
            SectionHeader(title: l10n.tr('quickActions')),
            const SizedBox(height: 8),
            _QuickActionsGrid(selectedAccountId: filter.accountId),
            const SizedBox(height: 16),
            SectionHeader(title: l10n.tr('toolsAndPlanning')),
            const SizedBox(height: 8),
            const _ToolsAndPlanningGrid(),
            const SizedBox(height: 20),
            _DebtsOverviewCard(
              owedByMe: owedByMe,
              owedToMe: owedToMe,
              onViewAll: () => context.go('/debts'),
            ),
            const SizedBox(height: 18),
            _MonthlySpendingChartCard(
              points: trendPoints,
              currency: chartCurrency,
              currencyLocked: filter.currency != null,
              onCurrencyChanged: (c) => setState(() => _chartCurrency = c),
            ),
            const SizedBox(height: 20),
            SectionHeader(
              title: l10n.tr('upcomingInstallments'),
              actionLabel: l10n.tr('viewAll'),
              onAction: () => context.go('/debts'),
            ),
            const SizedBox(height: 8),
            if (upcomingInstallments.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Row(
                    children: [
                      Icon(
                        Icons.event_available_rounded,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          l10n.tr('noUpcomingInstallments'),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              SizedBox(
                height: 122,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: upcomingInstallments.take(8).length,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (context, index) {
                    final item = upcomingInstallments[index];
                    return _UpcomingInstallmentCard(
                      item: item,
                      onTap: () => context.push('/debts/${item.debt.id}'),
                    );
                  },
                ),
              ),
            const SizedBox(height: 20),
            SectionHeader(
              title: l10n.tr('recentTransactions'),
              actionLabel: l10n.tr('viewAll'),
              onAction: () => context.go('/transactions'),
            ),
            const SizedBox(height: 8),
            if (filteredFeed.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Center(
                    child: Text(
                      l10n.tr('noRecentTransactions'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              )
            else
              Card(
                child: Column(
                  children: [
                    for (var i = 0; i < filteredFeed.take(6).length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: 1,
                          indent: 64,
                          color: theme.colorScheme.outlineVariant.withValues(
                            alpha: 0.45,
                          ),
                        ),
                      _RecentActivityTile(
                        entry: filteredFeed[i],
                        onTap: () {
                          final e = filteredFeed[i];
                          if (e.isTransfer) {
                            context.push(
                              '/transactions/transfer?transferId=${e.transfer!.id}',
                            );
                          } else if (e.transaction!.type == 'income' ||
                              e.transaction!.type == 'expense') {
                            context.push(
                              '/transactions/new?type=${e.transaction!.type}&txId=${e.transaction!.id}',
                            );
                          } else {
                            context.go('/debts');
                          }
                        },
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _periodLabel(DashboardFilterState filter, AppLocalizations l10n) {
    return switch (filter.period) {
      DashboardPeriod.daily => l10n.tr('periodDaily'),
      DashboardPeriod.weekly => l10n.tr('periodWeekly'),
      DashboardPeriod.monthly => l10n.tr('periodMonthly'),
      DashboardPeriod.previousMonth => l10n.tr('periodPreviousMonth'),
      DashboardPeriod.yearly => l10n.tr('periodYearly'),
      DashboardPeriod.custom => () {
        final r = filter.resolveRange();
        final df = intl.DateFormat('dd/MM/yy');
        return '${df.format(r.start)} - ${df.format(r.end)}';
      }(),
    };
  }

  List<_MonthTrend> _buildMonthlyTrend({
    required List<ActivityEntry> feed,
    required CurrencyCode currency,
    required Map<int, AccountWithBalance> accountMap,
    required DashboardFilterState filter,
  }) {
    final now = DateTime.now();
    final buckets = <(int, int), ({int inc, int exp})>{};
    for (var i = 5; i >= 0; i--) {
      final dt = DateTime(now.year, now.month - i, 1);
      buckets[(dt.year, dt.month)] = (inc: 0, exp: 0);
    }

    for (final entry in feed) {
      if (entry.isTransfer) continue;
      final tx = entry.transaction!;
      if (tx.isVoided) continue;
      if (tx.currency != currency.code) continue;
      if (filter.accountId != null && tx.accountId != filter.accountId) {
        continue;
      }
      if (filter.bankId != null &&
          accountMap[tx.accountId]?.bank.id != filter.bankId) {
        continue;
      }
      if (filter.categoryId != null && tx.categoryId != filter.categoryId) {
        continue;
      }
      final key = (tx.date.year, tx.date.month);
      final existing = buckets[key];
      if (existing == null) continue;
      if (tx.type == 'income') {
        buckets[key] = (inc: existing.inc + tx.amountMinor, exp: existing.exp);
      } else if (tx.type == 'expense') {
        buckets[key] = (inc: existing.inc, exp: existing.exp + tx.amountMinor);
      }
    }

    return buckets.entries
        .map(
          (e) => _MonthTrend(
            year: e.key.$1,
            month: e.key.$2,
            incomeMinor: e.value.inc,
            expenseMinor: e.value.exp,
          ),
        )
        .toList();
  }

  Future<void> _openFilterSheet(
    BuildContext context, {
    required List<Bank> banks,
    required List<AccountWithBalance> accounts,
    required List<Category> categories,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _DashboardFilterSheet(
        initial: ref.read(dashboardFilterProvider),
        banks: banks,
        accounts: accounts,
        categories: categories,
        onApply: (next) {
          ref.read(dashboardFilterProvider.notifier).state = next;
          Navigator.of(ctx).pop();
        },
      ),
    );
  }
}

class _HeroBalanceCard extends StatelessWidget {
  const _HeroBalanceCard({
    required this.totals,
    required this.hasActiveFilters,
    required this.onClearFilters,
    this.historicalPeriodEndTotals,
    this.historicalAsOfDate,
    this.activeRate,
    this.informationalSummary,
  });

  final CurrencyTotals totals;
  final bool hasActiveFilters;
  final VoidCallback onClearFilters;
  final CurrencyTotals? historicalPeriodEndTotals;
  final DateTime? historicalAsOfDate;
  final ExchangeRateView? activeRate;
  final InformationalAssetsSummary? informationalSummary;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: isDark
              ? const [Color(0xFF115E59), Color(0xFF0B3B37)]
              : const [WhatMashColors.primaryLight, Color(0xFF0D9488)],
        ),
        boxShadow: [
          BoxShadow(
            color: WhatMashColors.primaryLight.withValues(alpha: 0.24),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.tr('availableBalance'),
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  l10n.tr('currentAsOfNow'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _HeroCurrencyColumn(
                  code: 'TRY',
                  amountMinor: totals.tryMinor,
                  currency: CurrencyCode.tryCurrency,
                ),
              ),
              Container(
                width: 1,
                height: 44,
                margin: const EdgeInsets.symmetric(horizontal: 12),
                color: Colors.white.withValues(alpha: 0.25),
              ),
              Expanded(
                child: _HeroCurrencyColumn(
                  code: 'USD',
                  amountMinor: totals.usdMinor,
                  currency: CurrencyCode.usd,
                ),
              ),
            ],
          ),
          if (historicalPeriodEndTotals != null &&
              historicalAsOfDate != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${l10n.tr('periodEndBalance')} '
                      '(${intl.DateFormat('yyyy-MM-dd').format(historicalAsOfDate!)})',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.88),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      MoneyText(
                        amountMinor: historicalPeriodEndTotals!.tryMinor,
                        currency: CurrencyCode.tryCurrency,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (historicalPeriodEndTotals!.usdMinor != 0)
                        MoneyText(
                          amountMinor: historicalPeriodEndTotals!.usdMinor,
                          currency: CurrencyCode.usd,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (activeRate != null &&
              informationalSummary != null &&
              !totals.isEmpty) ...[
            const SizedBox(height: 14),
            Material(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => context.push('/exchange-rates'),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.22),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                if (activeRate!.isStale) ...[
                                  const Icon(
                                    Icons.warning_amber_rounded,
                                    size: 14,
                                    color: Color(0xFFFDE68A),
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                Expanded(
                                  child: Text(
                                    l10n.tr('informationalTotalUsd'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Colors.white.withValues(
                                        alpha: 0.88,
                                      ),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                Text(
                                  '≈ ',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.92),
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Flexible(
                                  child: MoneyText(
                                    amountMinor: informationalSummary!
                                        .combinedTotalUsdMinor,
                                    currency: CurrencyCode.usd,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Directionality(
                              textDirection: TextDirection.ltr,
                              child: Text(
                                '1 USD = ${activeRate!.formattedRate} TRY • '
                                '${activeRate!.source == ExchangeRateService.sourceTcmb ? 'TCMB' : l10n.tr('manualOverrideBadge')} • '
                                '${intl.DateFormat('yyyy-MM-dd').format(activeRate!.publishedDate.toLocal())}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.78),
                                  fontSize: 10.5,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: Colors.white.withValues(alpha: 0.82),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 14,
                color: Colors.white.withValues(alpha: 0.8),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.tr('noMixedCurrenciesHint'),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.82),
                    fontSize: 11.5,
                  ),
                ),
              ),
              if (hasActiveFilters)
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: onClearFilters,
                  child: Text(
                    l10n.tr('reset'),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      decoration: TextDecoration.underline,
                      decorationColor: Colors.white,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HeroCurrencyColumn extends StatelessWidget {
  const _HeroCurrencyColumn({
    required this.code,
    required this.amountMinor,
    required this.currency,
  });

  final String code;
  final int amountMinor;
  final CurrencyCode currency;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          code,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.78),
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: MoneyText(
            amountMinor: amountMinor,
            currency: currency,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }
}

class _PeriodSummaryCard extends StatelessWidget {
  const _PeriodSummaryCard({
    required this.income,
    required this.expense,
    required this.net,
    required this.periodLabel,
  });

  final CurrencyTotals income;
  final CurrencyTotals expense;
  final CurrencyTotals net;
  final String periodLabel;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final b = Theme.of(context).brightness;
    final incomeColor = WhatMashColors.incomeFor(b);
    final expenseColor = WhatMashColors.expenseFor(b);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  periodLabel,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                Icon(Icons.trending_up_rounded, size: 16, color: incomeColor),
                const SizedBox(width: 4),
                Icon(
                  Icons.trending_down_rounded,
                  size: 16,
                  color: expenseColor,
                ),
              ],
            ),
            const SizedBox(height: 12),
            CurrencyTotalsPair(
              label: l10n.tr('income'),
              totals: income,
              tryColor: incomeColor,
              usdColor: incomeColor,
              showSign: true,
              compact: true,
            ),
            const SizedBox(height: 10),
            CurrencyTotalsPair(
              label: l10n.tr('expense'),
              totals: expense,
              tryColor: expenseColor,
              usdColor: expenseColor,
              compact: true,
            ),
            const SizedBox(height: 10),
            CurrencyTotalsPair(
              label: l10n.tr('netCashFlow'),
              totals: net,
              tryColor: net.tryMinor >= 0 ? incomeColor : expenseColor,
              usdColor: net.usdMinor >= 0 ? incomeColor : expenseColor,
              showSign: true,
              compact: true,
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickActionsGrid extends StatelessWidget {
  const _QuickActionsGrid({this.selectedAccountId});

  final int? selectedAccountId;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final b = Theme.of(context).brightness;
    final primary = Theme.of(context).colorScheme.primary;
    final incomeRoute = selectedAccountId != null
        ? '/transactions/new?type=income&accountId=$selectedAccountId'
        : '/transactions/new?type=income';
    final expenseRoute = selectedAccountId != null
        ? '/transactions/new?type=expense&accountId=$selectedAccountId'
        : '/transactions/new?type=expense';
    final transferRoute = selectedAccountId != null
        ? '/transactions/transfer?sourceAccountId=$selectedAccountId'
        : '/transactions/transfer';

    final actions = [
      (
        icon: Icons.south_west_rounded,
        label: l10n.tr('addIncome'),
        color: WhatMashColors.incomeFor(b),
        onTap: () => context.push(incomeRoute),
      ),
      (
        icon: Icons.north_east_rounded,
        label: l10n.tr('addExpense'),
        color: WhatMashColors.expenseFor(b),
        onTap: () => context.push(expenseRoute),
      ),
      (
        icon: Icons.swap_horiz_rounded,
        label: l10n.tr('transferMoney'),
        color: WhatMashColors.transferFor(b),
        onTap: () => context.push(transferRoute),
      ),
      (
        icon: Icons.handshake_outlined,
        label: l10n.tr('addDebt'),
        color: WhatMashColors.debtFor(b),
        onTap: () => context.push('/debts/new?direction=owed_by_me'),
      ),
      (
        icon: Icons.payments_outlined,
        label: l10n.tr('addCollection'),
        color: WhatMashColors.incomeFor(b),
        onTap: () => context.push('/debts/new?direction=owed_to_me'),
      ),
      (
        icon: Icons.account_balance_rounded,
        label: l10n.tr('viewAccounts'),
        color: primary,
        onTap: () => context.go('/accounts'),
      ),
    ];

    return Column(
      children: [
        Row(
          children: [
            for (var i = 0; i < 3; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: QuickActionTile(
                  icon: actions[i].icon,
                  label: actions[i].label,
                  color: actions[i].color,
                  onTap: actions[i].onTap,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (var i = 3; i < 6; i++) ...[
              if (i > 3) const SizedBox(width: 8),
              Expanded(
                child: QuickActionTile(
                  icon: actions[i].icon,
                  label: actions[i].label,
                  color: actions[i].color,
                  onTap: actions[i].onTap,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _ToolsAndPlanningGrid extends StatelessWidget {
  const _ToolsAndPlanningGrid();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final b = Theme.of(context).brightness;
    final primary = Theme.of(context).colorScheme.primary;

    final tools = [
      (
        icon: Icons.account_balance_wallet_outlined,
        label: l10n.tr('budgetsTitle'),
        color: WhatMashColors.debtFor(b),
        onTap: () => context.push('/budgets'),
      ),
      (
        icon: Icons.calendar_month_rounded,
        label: l10n.tr('calendarTitle'),
        color: WhatMashColors.transferFor(b),
        onTap: () => context.push('/calendar'),
      ),
      (
        icon: Icons.savings_outlined,
        label: l10n.tr('savingsTitle'),
        color: WhatMashColors.incomeFor(b),
        onTap: () => context.push('/savings'),
      ),
      (
        icon: Icons.lightbulb_outline_rounded,
        label: l10n.tr('insightsTitle'),
        color: WhatMashColors.debtFor(b),
        onTap: () => context.push('/insights'),
      ),
      (
        icon: Icons.receipt_long_outlined,
        label: l10n.tr('receiptsTitle'),
        color: primary,
        onTap: () => context.push('/receipts'),
      ),
      (
        icon: Icons.summarize_outlined,
        label: l10n.tr('monthlyReviewTitle'),
        color: WhatMashColors.transferFor(b),
        onTap: () => context.push('/monthly-review'),
      ),
    ];

    return Column(
      children: [
        Row(
          children: [
            for (var i = 0; i < 3; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: QuickActionTile(
                  icon: tools[i].icon,
                  label: tools[i].label,
                  color: tools[i].color,
                  onTap: tools[i].onTap,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (var i = 3; i < 6; i++) ...[
              if (i > 3) const SizedBox(width: 8),
              Expanded(
                child: QuickActionTile(
                  icon: tools[i].icon,
                  label: tools[i].label,
                  color: tools[i].color,
                  onTap: tools[i].onTap,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _DebtsOverviewCard extends StatelessWidget {
  const _DebtsOverviewCard({
    required this.owedByMe,
    required this.owedToMe,
    required this.onViewAll,
  });

  final CurrencyTotals owedByMe;
  final CurrencyTotals owedToMe;
  final VoidCallback onViewAll;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final b = Theme.of(context).brightness;
    final debtColor = WhatMashColors.debtFor(b);
    final incomeColor = WhatMashColors.incomeFor(b);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              title: l10n.tr('debts'),
              actionLabel: l10n.tr('viewAll'),
              onAction: onViewAll,
            ),
            const SizedBox(height: 6),
            CurrencyTotalsPair(
              label: l10n.tr('debtsOwedByMe'),
              totals: owedByMe,
              tryColor: debtColor,
              usdColor: debtColor,
              compact: true,
            ),
            const SizedBox(height: 10),
            CurrencyTotalsPair(
              label: l10n.tr('moneyOwedToMe'),
              totals: owedToMe,
              tryColor: incomeColor,
              usdColor: incomeColor,
              compact: true,
            ),
          ],
        ),
      ),
    );
  }
}

class _MonthlySpendingChartCard extends StatelessWidget {
  const _MonthlySpendingChartCard({
    required this.points,
    required this.currency,
    required this.currencyLocked,
    required this.onCurrencyChanged,
  });

  final List<_MonthTrend> points;
  final CurrencyCode currency;
  final bool currencyLocked;
  final ValueChanged<CurrencyCode> onCurrencyChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final incomeColor = WhatMashColors.incomeFor(b);
    final expenseColor = WhatMashColors.expenseFor(b);

    double maxVal = 0;
    for (final p in points) {
      if (p.incomeMinor > maxVal) maxVal = p.incomeMinor.toDouble();
      if (p.expenseMinor > maxVal) maxVal = p.expenseMinor.toDouble();
    }
    final hasData = maxVal > 0;
    final chartMaxY = hasData ? (maxVal / 100.0) * 1.25 : 100.0;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.tr('monthlySpending'),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (!currencyLocked)
                  SegmentedButton<CurrencyCode>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: const [
                      ButtonSegment(
                        value: CurrencyCode.tryCurrency,
                        label: Text('TRY'),
                      ),
                      ButtonSegment(
                        value: CurrencyCode.usd,
                        label: Text('USD'),
                      ),
                    ],
                    selected: {currency},
                    onSelectionChanged: (s) => onCurrencyChanged(s.first),
                  )
                else
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(currency.code),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                _LegendDot(color: incomeColor, label: l10n.tr('income')),
                const SizedBox(width: 14),
                _LegendDot(color: expenseColor, label: l10n.tr('expense')),
              ],
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 190,
              child: !hasData
                  ? Center(
                      child: Text(
                        l10n.tr('noChartData'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : Directionality(
                      textDirection: TextDirection.ltr,
                      child: BarChart(
                        BarChartData(
                          maxY: chartMaxY,
                          gridData: FlGridData(
                            show: true,
                            drawVerticalLine: false,
                            horizontalInterval: chartMaxY / 4,
                            getDrawingHorizontalLine: (value) => FlLine(
                              color: theme.colorScheme.outlineVariant
                                  .withValues(alpha: 0.4),
                              strokeWidth: 1,
                            ),
                          ),
                          borderData: FlBorderData(show: false),
                          barTouchData: BarTouchData(
                            touchTooltipData: BarTouchTooltipData(
                              getTooltipItem: (group, groupIdx, rod, rodIdx) {
                                final minor = (rod.toY * 100).round();
                                return BarTooltipItem(
                                  MoneyFormatter.format(minor, currency),
                                  const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                  ),
                                );
                              },
                            ),
                          ),
                          titlesData: FlTitlesData(
                            topTitles: const AxisTitles(
                              sideTitles: SideTitles(showTitles: false),
                            ),
                            rightTitles: const AxisTitles(
                              sideTitles: SideTitles(showTitles: false),
                            ),
                            leftTitles: AxisTitles(
                              sideTitles: SideTitles(
                                showTitles: true,
                                reservedSize: 44,
                                getTitlesWidget: (val, meta) {
                                  if (val == 0) return const SizedBox.shrink();
                                  final label = val >= 1000
                                      ? '${(val / 1000).toStringAsFixed(0)}k'
                                      : val.toStringAsFixed(0);
                                  return SideTitleWidget(
                                    meta: meta,
                                    child: Text(
                                      label,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
                                  );
                                },
                              ),
                            ),
                            bottomTitles: AxisTitles(
                              sideTitles: SideTitles(
                                showTitles: true,
                                reservedSize: 28,
                                getTitlesWidget: (val, meta) {
                                  final idx = val.toInt();
                                  if (idx < 0 || idx >= points.length) {
                                    return const SizedBox.shrink();
                                  }
                                  final p = points[idx];
                                  final dt = DateTime(p.year, p.month);
                                  final mLabel = intl.DateFormat.MMM(
                                    l10n.locale.languageCode,
                                  ).format(dt);
                                  return SideTitleWidget(
                                    meta: meta,
                                    child: Text(
                                      mLabel,
                                      style: theme.textTheme.labelSmall,
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                          barGroups: [
                            for (var i = 0; i < points.length; i++)
                              BarChartGroupData(
                                x: i,
                                barsSpace: 4,
                                barRods: [
                                  BarChartRodData(
                                    toY: points[i].incomeMinor / 100.0,
                                    color: incomeColor,
                                    width: 10,
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(4),
                                    ),
                                  ),
                                  BarChartRodData(
                                    toY: points[i].expenseMinor / 100.0,
                                    color: expenseColor,
                                    width: 10,
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(4),
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: Theme.of(
            context,
          ).textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

class _PendingSuggestionsBanner extends StatelessWidget {
  const _PendingSuggestionsBanner({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final debtColor = WhatMashColors.debtFor(Theme.of(context).brightness);

    return Material(
      color: debtColor.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(Icons.mark_email_unread_rounded, color: debtColor),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.trParams('pendingSuggestionsBanner', {
                    'count': '$count',
                  }),
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                l10n.tr('reviewNow'),
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: debtColor,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UpcomingInstallmentCard extends StatelessWidget {
  const _UpcomingInstallmentCard({required this.item, required this.onTap});

  final _UpcomingItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final statusColor = item.isOverdue
        ? WhatMashColors.expenseFor(theme.brightness)
        : WhatMashColors.debtFor(theme.brightness);
    final df = intl.DateFormat('dd/MM/yyyy');

    return SizedBox(
      width: 205,
      child: Card(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.debt.counterparty,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        item.isOverdue
                            ? l10n.tr('statusOverdue')
                            : '#${item.installment.installmentNumber}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                MoneyText(
                  amountMinor: item.remainingMinor,
                  currency: item.currency,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: statusColor,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  df.format(item.installment.dueDate),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RecentActivityTile extends StatelessWidget {
  const _RecentActivityTile({required this.entry, required this.onTap});

  final ActivityEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final df = intl.DateFormat('dd/MM/yyyy');

    if (entry.isTransfer) {
      final tr = entry.transfer!;
      final color = WhatMashColors.transferFor(b);
      final srcCurr = CurrencyCode.fromCode(tr.sourceCurrency);
      return ListTile(
        onTap: onTap,
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.14),
          child: Icon(Icons.swap_horiz_rounded, color: color, size: 20),
        ),
        title: Text(
          tr.description.isNotEmpty
              ? tr.description
              : '${entry.sourceAccountName} → ${entry.destinationAccountName}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          '${l10n.tr('transfer')} • ${df.format(tr.date)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: MoneyText(
          amountMinor: tr.sourceAmountMinor,
          currency: srcCurr,
          style: TextStyle(fontWeight: FontWeight.w800, color: color),
        ),
      );
    }

    final tx = entry.transaction!;
    final curr = CurrencyCode.fromCode(tx.currency);
    final (color, icon, signedMinor) = switch (tx.type) {
      'income' => (
        WhatMashColors.incomeFor(b),
        Icons.south_west_rounded,
        tx.amountMinor,
      ),
      'expense' => (
        WhatMashColors.expenseFor(b),
        Icons.north_east_rounded,
        -tx.amountMinor,
      ),
      'debt_collection' => (
        WhatMashColors.incomeFor(b),
        Icons.payments_rounded,
        tx.amountMinor,
      ),
      _ => (
        WhatMashColors.debtFor(b),
        Icons.handshake_rounded,
        -tx.amountMinor,
      ),
    };

    final title = tx.description.isNotEmpty
        ? tx.description
        : (entry.category != null
              ? localizedCategoryName(entry.category!, l10n)
              : switch (tx.type) {
                  'income' => l10n.tr('income'),
                  'expense' => l10n.tr('expense'),
                  'debt_collection' => l10n.tr('debtCollection'),
                  _ => l10n.tr('debtRepayment'),
                });

    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: color.withValues(alpha: 0.14),
        child: Icon(
          entry.category != null
              ? iconFromName(entry.category!.iconName)
              : icon,
          color: color,
          size: 20,
        ),
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      subtitle: Text(
        '${entry.accountName ?? ''} • ${df.format(tx.date)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: MoneyText(
        amountMinor: signedMinor,
        currency: curr,
        showSign: true,
        style: TextStyle(fontWeight: FontWeight.w800, color: color),
      ),
    );
  }
}

class _DashboardFilterSheet extends StatefulWidget {
  const _DashboardFilterSheet({
    required this.initial,
    required this.banks,
    required this.accounts,
    required this.categories,
    required this.onApply,
  });

  final DashboardFilterState initial;
  final List<Bank> banks;
  final List<AccountWithBalance> accounts;
  final List<Category> categories;
  final ValueChanged<DashboardFilterState> onApply;

  @override
  State<_DashboardFilterSheet> createState() => _DashboardFilterSheetState();
}

class _DashboardFilterSheetState extends State<_DashboardFilterSheet> {
  late DashboardFilterState _draft;

  @override
  void initState() {
    super.initState();
    _draft = widget.initial;
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final initialRange = DateTimeRange(
      start: _draft.customStart ?? DateTime(now.year, now.month, 1),
      end: _draft.customEnd ?? now,
    );
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2015),
      lastDate: DateTime(now.year + 5),
      initialDateRange: initialRange,
    );
    if (picked != null && mounted) {
      setState(() {
        _draft = _draft.copyWith(
          period: DashboardPeriod.custom,
          customStart: picked.start,
          customEnd: picked.end,
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    final filteredAccounts = _draft.bankId == null
        ? widget.accounts
        : widget.accounts.where((a) => a.bank.id == _draft.bankId).toList();

    return SafeArea(
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          20,
          0,
          20,
          20 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.tr('filters'),
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      setState(() => _draft = const DashboardFilterState());
                    },
                    child: Text(l10n.tr('reset')),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                l10n.tr('dateRange'),
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in DashboardPeriod.values)
                    ChoiceChip(
                      label: Text(switch (p) {
                        DashboardPeriod.daily => l10n.tr('periodDaily'),
                        DashboardPeriod.weekly => l10n.tr('periodWeekly'),
                        DashboardPeriod.monthly => l10n.tr('periodMonthly'),
                        DashboardPeriod.previousMonth => l10n.tr(
                          'periodPreviousMonth',
                        ),
                        DashboardPeriod.yearly => l10n.tr('periodYearly'),
                        DashboardPeriod.custom => l10n.tr('periodCustom'),
                      }),
                      selected: _draft.period == p,
                      onSelected: (_) {
                        if (p == DashboardPeriod.custom) {
                          _pickCustomRange();
                        } else {
                          setState(() => _draft = _draft.copyWith(period: p));
                        }
                      },
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                l10n.tr('currency'),
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: Text(l10n.tr('all')),
                    selected: _draft.currency == null,
                    onSelected: (_) => setState(
                      () => _draft = _draft.copyWith(clearCurrency: true),
                    ),
                  ),
                  ChoiceChip(
                    label: const Text('TRY (₺)'),
                    selected: _draft.currency == CurrencyCode.tryCurrency,
                    onSelected: (_) => setState(
                      () => _draft = _draft.copyWith(
                        currency: CurrencyCode.tryCurrency,
                      ),
                    ),
                  ),
                  ChoiceChip(
                    label: const Text(r'USD ($)'),
                    selected: _draft.currency == CurrencyCode.usd,
                    onSelected: (_) => setState(
                      () =>
                          _draft = _draft.copyWith(currency: CurrencyCode.usd),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<int?>(
                key: ValueKey('bank_${_draft.bankId}'),
                initialValue: _draft.bankId,
                decoration: InputDecoration(labelText: l10n.tr('bank')),
                items: [
                  DropdownMenuItem<int?>(
                    value: null,
                    child: Text(l10n.tr('all')),
                  ),
                  for (final b in widget.banks)
                    DropdownMenuItem<int?>(value: b.id, child: Text(b.name)),
                ],
                onChanged: (v) => setState(() {
                  _draft = _draft.copyWith(
                    bankId: v,
                    clearBankId: v == null,
                    clearAccountId: true,
                  );
                }),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int?>(
                key: ValueKey('acc_${_draft.bankId}_${_draft.accountId}'),
                initialValue:
                    filteredAccounts.any(
                      (a) => a.account.id == _draft.accountId,
                    )
                    ? _draft.accountId
                    : null,
                decoration: InputDecoration(labelText: l10n.tr('account')),
                items: [
                  DropdownMenuItem<int?>(
                    value: null,
                    child: Text(l10n.tr('all')),
                  ),
                  for (final a in filteredAccounts)
                    DropdownMenuItem<int?>(
                      value: a.account.id,
                      child: Text('${a.account.name} (${a.account.currency})'),
                    ),
                ],
                onChanged: (v) => setState(() {
                  _draft = _draft.copyWith(
                    accountId: v,
                    clearAccountId: v == null,
                  );
                }),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int?>(
                key: ValueKey('cat_${_draft.categoryId}'),
                initialValue: _draft.categoryId,
                decoration: InputDecoration(labelText: l10n.tr('category')),
                items: [
                  DropdownMenuItem<int?>(
                    value: null,
                    child: Text(l10n.tr('all')),
                  ),
                  for (final c in widget.categories)
                    DropdownMenuItem<int?>(
                      value: c.id,
                      child: Text(localizedCategoryName(c, l10n)),
                    ),
                ],
                onChanged: (v) => setState(() {
                  _draft = _draft.copyWith(
                    categoryId: v,
                    clearCategoryId: v == null,
                  );
                }),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () => widget.onApply(_draft),
                child: Text(l10n.tr('confirm')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MonthTrend {
  const _MonthTrend({
    required this.year,
    required this.month,
    required this.incomeMinor,
    required this.expenseMinor,
  });

  final int year;
  final int month;
  final int incomeMinor;
  final int expenseMinor;
}

class _UpcomingItem {
  const _UpcomingItem({
    required this.debt,
    required this.installment,
    required this.remainingMinor,
    required this.currency,
    required this.isOverdue,
  });

  final Debt debt;
  final DebtInstallment installment;
  final int remainingMinor;
  final CurrencyCode currency;
  final bool isOverdue;
}

class _DashboardIndicatorsData {
  const _DashboardIndicatorsData({
    required this.income,
    required this.outcome,
    required this.subscriptions,
  });

  final IncomeIndicatorSummary income;
  final OutcomeIndicatorSummary outcome;
  final SubscriptionIndicatorSummary subscriptions;
}

final _dashboardIndicatorsProvider = FutureProvider.autoDispose
    .family<_DashboardIndicatorsData, DashboardFilterState>((
      ref,
      filter,
    ) async {
      ref.watch(activityFeedProvider);
      ref.watch(recurringIncomeRulesProvider);
      ref.watch(recurringExpenseRulesProvider);
      ref.watch(pendingIncomeOccurrencesProvider);
      ref.watch(pendingExpenseOccurrencesProvider);
      ref.watch(subscriptionsWithMetaProvider);
      ref.watch(subscriptionBillingHistoryProvider);

      final range = filter.resolveRange();
      final txFilter = TransactionFilter(
        bankId: filter.bankId,
        accountId: filter.accountId,
        currency: filter.currency,
        categoryId: filter.categoryId,
      );

      final recurringRepo = ref.watch(recurringRepoProvider);
      final subRepo = ref.watch(subscriptionRepoProvider);

      final income = await recurringRepo.getIncomeIndicatorSummary(
        start: range.start,
        end: range.end,
        filter: txFilter,
      );
      final outcome = await recurringRepo.getOutcomeIndicatorSummary(
        start: range.start,
        end: range.end,
        filter: txFilter,
      );
      final subscriptions = await subRepo.getSubscriptionIndicatorSummary(
        start: range.start,
        end: range.end,
        currency: filter.currency,
      );

      return _DashboardIndicatorsData(
        income: income,
        outcome: outcome,
        subscriptions: subscriptions,
      );
    });

class _ThreeFinancialIndicatorsSection extends StatelessWidget {
  const _ThreeFinancialIndicatorsSection({
    required this.data,
    required this.periodLabel,
    required this.onTapIncome,
    required this.onTapOutcome,
    required this.onTapSubscriptions,
  });

  final _DashboardIndicatorsData? data;
  final String periodLabel;
  final VoidCallback onTapIncome;
  final VoidCallback onTapOutcome;
  final VoidCallback onTapSubscriptions;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final incomeColor = WhatMashColors.incomeFor(b);
    final expenseColor = WhatMashColors.expenseFor(b);
    final subColor = WhatMashColors.transferFor(b);
    final expectedColor = WhatMashColors.debtFor(b);

    final income = data?.income;
    final outcome = data?.outcome;
    final subs = data?.subscriptions;
    final df = intl.DateFormat('dd/MM/yyyy');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _IndicatorCard(
          icon: Icons.south_west_rounded,
          title: l10n.tr('indicatorIncome'),
          subtitle: periodLabel,
          accent: incomeColor,
          onTap: onTapIncome,
          badgeText: income != null && income.pendingCount > 0
              ? '${income.pendingCount}'
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CurrencyTotalsPair(
                label: l10n.tr('actualReceived'),
                totals: income?.actualReceived ?? const CurrencyTotals(),
                tryColor: incomeColor,
                usdColor: incomeColor,
                showSign: true,
                compact: true,
              ),
              const SizedBox(height: 8),
              CurrencyTotalsPair(
                label: l10n.tr('expectedUpcoming'),
                totals: income?.expectedUpcoming ?? const CurrencyTotals(),
                tryColor: expectedColor,
                usdColor: expectedColor,
                compact: true,
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _IndicatorCard(
          icon: Icons.north_east_rounded,
          title: l10n.tr('indicatorOutcome'),
          subtitle: periodLabel,
          accent: expenseColor,
          onTap: onTapOutcome,
          badgeText: outcome != null && outcome.pendingCount > 0
              ? '${outcome.pendingCount}'
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CurrencyTotalsPair(
                label: l10n.tr('confirmedExpenses'),
                totals: outcome?.actualConfirmed ?? const CurrencyTotals(),
                tryColor: expenseColor,
                usdColor: expenseColor,
                compact: true,
              ),
              const SizedBox(height: 8),
              CurrencyTotalsPair(
                label: l10n.tr('expectedExpenses'),
                totals: outcome?.expectedUpcoming ?? const CurrencyTotals(),
                tryColor: expectedColor,
                usdColor: expectedColor,
                compact: true,
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _IndicatorCard(
          icon: Icons.subscriptions_rounded,
          title: l10n.tr('indicatorSubscriptions'),
          subtitle: subs != null
              ? l10n.trParams('activeSubscriptionsCount', {
                  'count': '${subs.activeCount}',
                })
              : periodLabel,
          accent: subColor,
          onTap: onTapSubscriptions,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CurrencyTotalsPair(
                label: l10n.tr('monthlyCommitment'),
                totals: subs?.monthlyCommitment ?? const CurrencyTotals(),
                tryColor: subColor,
                usdColor: subColor,
                compact: true,
              ),
              const SizedBox(height: 8),
              CurrencyTotalsPair(
                label: l10n.tr('paidInPeriod'),
                totals: subs?.paidInPeriod ?? const CurrencyTotals(),
                tryColor: incomeColor,
                usdColor: incomeColor,
                compact: true,
              ),
              const SizedBox(height: 8),
              CurrencyTotalsPair(
                label: l10n.tr('dueInPeriod'),
                totals: subs?.dueInPeriod ?? const CurrencyTotals(),
                tryColor: expectedColor,
                usdColor: expectedColor,
                compact: true,
              ),
              if (subs?.nextBillingDate != null) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      Icons.event_rounded,
                      size: 14,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${l10n.tr('nextBillingDate')}: ${df.format(subs!.nextBillingDate!)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 14,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.tr('actualVsExpectedHint'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _IndicatorCard extends StatelessWidget {
  const _IndicatorCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.accent,
    required this.onTap,
    required this.child,
    this.badgeText,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color accent;
  final VoidCallback onTap;
  final Widget child;
  final String? badgeText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsetsDirectional.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: accent.withValues(alpha: 0.14),
                    child: Icon(icon, color: accent, size: 18),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (badgeText != null) ...[
                    Container(
                      padding: const EdgeInsetsDirectional.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: WhatMashColors.debtFor(
                          theme.brightness,
                        ).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        badgeText!,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: WhatMashColors.debtFor(theme.brightness),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Icon(
                    Icons.chevron_right_rounded,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _TodoSummaryCard extends StatelessWidget {
  const _TodoSummaryCard({
    required this.summary,
    required this.onOpenTodo,
    required this.onAddTask,
  });

  final TodoDashboardSummary? summary;
  final VoidCallback onOpenTodo;
  final VoidCallback onAddTask;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;

    final dueToday = summary?.dueTodayCount ?? 0;
    final completed = summary?.completedCount ?? 0;
    final overdue = summary?.overdueCount ?? 0;
    final ratio = (summary?.completionRatio ?? 0.0).clamp(0.0, 1.0);
    final percent = (ratio * 100).round();

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpenTodo,
        child: Padding(
          padding: const EdgeInsetsDirectional.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: theme.colorScheme.primary.withValues(
                      alpha: 0.14,
                    ),
                    child: Icon(
                      Icons.checklist_rounded,
                      color: theme.colorScheme.primary,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.tr('todoTitle'),
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          l10n.trParams('todoCardSummary', {
                            'today': '$dueToday',
                            'overdue': '$overdue',
                            'done': '$completed',
                          }),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton.filledTonal(
                    tooltip: l10n.tr('addTask'),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: onAddTask,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _TodoMiniStat(
                      label: l10n.tr('dueTodayLabel'),
                      value: '$dueToday',
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _TodoMiniStat(
                      label: l10n.tr('overdueLabel'),
                      value: '$overdue',
                      color: WhatMashColors.expenseFor(b),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _TodoMiniStat(
                      label: l10n.tr('completedLabel'),
                      value: '$completed',
                      color: WhatMashColors.incomeFor(b),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: ratio,
                        minHeight: 6,
                        backgroundColor: theme.colorScheme.primary.withValues(
                          alpha: 0.14,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '$percent%',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TodoMiniStat extends StatelessWidget {
  const _TodoMiniStat({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 8,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            value,
            style: theme.textTheme.labelLarge?.copyWith(
              color: color,
              fontWeight: FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final _historicalPeriodEndBalanceProvider = FutureProvider.autoDispose
    .family<CurrencyTotals, DashboardFilterState>((ref, filter) async {
      final range = filter.resolveRange();
      final balanceService = ref.watch(balanceServiceProvider);
      return balanceService.computeTotalsByCurrency(
        bankId: filter.bankId,
        accountId: filter.accountId,
        currency: filter.currency,
        activeOnly: filter.accountId == null,
        asOf: range.end,
      );
    });
