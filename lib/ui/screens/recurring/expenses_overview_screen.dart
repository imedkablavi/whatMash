import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../data/repositories/recurring_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';
import '_recurring_widgets.dart';

class ExpensesOverviewScreen extends ConsumerStatefulWidget {
  const ExpensesOverviewScreen({super.key});

  @override
  ConsumerState<ExpensesOverviewScreen> createState() =>
      _ExpensesOverviewScreenState();
}

class _ExpensesOverviewScreenState
    extends ConsumerState<ExpensesOverviewScreen> {
  late DashboardPeriod _period;
  bool _processing = false;
  int _refreshToken = 0;

  @override
  void initState() {
    super.initState();
    final initial = ref.read(dashboardFilterProvider).period;
    _period = initial == DashboardPeriod.custom
        ? DashboardPeriod.monthly
        : initial;
  }

  Future<void> _processDue() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _processing = true);
    try {
      await ref.read(recurringRepoProvider).processDueOccurrences();
      ref.invalidate(accountsWithBalancesProvider);
      ref.invalidate(activityFeedProvider);
      ref.invalidate(recurringExpenseRulesProvider);
      ref.invalidate(pendingExpenseOccurrencesProvider);
      if (mounted) {
        setState(() => _refreshToken++);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.tr('processedSummary'))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  Future<void> _showAddSheet() async {
    final l10n = AppLocalizations.of(context);
    final b = Theme.of(context).brightness;
    final accent = WhatMashColors.expenseFor(b);

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                leading: CircleAvatar(
                  backgroundColor: accent.withValues(alpha: 0.14),
                  child: Icon(Icons.event_repeat_rounded, color: accent),
                ),
                title: Text(
                  l10n.tr('addRecurringExpense'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(l10n.tr('modeConfirmationHint')),
                onTap: () {
                  Navigator.of(ctx).pop();
                  context.push('/expenses/recurring/new').then((_) {
                    if (mounted) setState(() => _refreshToken++);
                  });
                },
              ),
              const SizedBox(height: 6),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                leading: CircleAvatar(
                  backgroundColor: accent.withValues(alpha: 0.14),
                  child: Icon(Icons.north_east_rounded, color: accent),
                ),
                title: Text(
                  l10n.tr('addExpense'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(l10n.tr('oneTimeExpenses')),
                onTap: () {
                  Navigator.of(ctx).pop();
                  context.push('/transactions/new?type=expense').then((_) {
                    if (mounted) setState(() => _refreshToken++);
                  });
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final expenseColor = WhatMashColors.expenseFor(b);
    final expectedColor = WhatMashColors.debtFor(b);

    final filter = DashboardFilterState(period: _period);
    final range = filter.resolveRange();

    final rulesAsync = ref.watch(recurringExpenseRulesProvider);
    final accounts =
        ref.watch(accountsWithBalancesProvider).valueOrNull ??
        const <AccountWithBalance>[];
    final categories =
        ref.watch(allCategoriesProvider).valueOrNull ?? const <Category>[];

    final rules = rulesAsync.valueOrNull ?? const <RecurringRuleWithMeta>[];
    final ruleNameMap = {for (final r in rules) r.id: r.name};
    final accountMap = {for (final a in accounts) a.account.id: a.account.name};
    final categoryMap = {for (final c in categories) c.id: c};

    final summaryAsync = ref.watch(
      _outcomeSummaryProvider((
        start: range.start,
        end: range.end,
        token: _refreshToken,
      )),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('expensesOverview')),
        actions: [
          IconButton(
            tooltip: l10n.tr('processDueNow'),
            onPressed: _processing ? null : _processDue,
            icon: _processing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync_rounded),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'expenses_overview_fab',
        onPressed: _showAddSheet,
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('add')),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(recurringExpenseRulesProvider);
          ref.invalidate(pendingExpenseOccurrencesProvider);
          ref.invalidate(accountsWithBalancesProvider);
          ref.invalidate(activityFeedProvider);
          setState(() => _refreshToken++);
        },
        child: ListView(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 96),
          children: [
            RecurringPeriodStrip(
              selected: _period,
              onSelected: (p) => setState(() => _period = p),
            ),
            const SizedBox(height: 14),
            summaryAsync.when(
              loading: () => const Card(
                child: Padding(
                  padding: EdgeInsetsDirectional.all(32),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
              error: (e, _) => Card(
                child: Padding(
                  padding: const EdgeInsetsDirectional.all(16),
                  child: Text(e.toString()),
                ),
              ),
              data: (summary) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  localizedPeriodLabel(filter, l10n),
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              StatusBadgeChip(
                                label: l10n.tr('expectedVsActual'),
                                color: expenseColor,
                                icon: Icons.trending_down_rounded,
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          CurrencyTotalsPair(
                            label: l10n.tr('confirmedExpenses'),
                            totals: summary.actualConfirmed,
                            tryColor: expenseColor,
                            usdColor: expenseColor,
                          ),
                          const SizedBox(height: 10),
                          CurrencyTotalsPair(
                            label: l10n.tr('recurringExpenses'),
                            totals: summary.recurringConfirmed,
                            tryColor: expenseColor,
                            usdColor: expenseColor,
                            compact: true,
                          ),
                          const SizedBox(height: 10),
                          InkWell(
                            onTap: () => context.push('/subscriptions'),
                            borderRadius: BorderRadius.circular(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        l10n.tr('indicatorSubscriptions'),
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                              color: theme.colorScheme.primary,
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                    ),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 16,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                CurrencyTotalsPair(
                                  totals: summary.subscriptionConfirmed,
                                  tryColor: theme.colorScheme.primary,
                                  usdColor: theme.colorScheme.primary,
                                  compact: true,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          CurrencyTotalsPair(
                            label: l10n.tr('oneTimeExpenses'),
                            totals: summary.oneTimeConfirmed,
                            tryColor: theme.colorScheme.onSurface,
                            usdColor: theme.colorScheme.onSurface,
                            compact: true,
                          ),
                          const SizedBox(height: 10),
                          CurrencyTotalsPair(
                            label: l10n.tr('expectedExpenses'),
                            totals: summary.expectedUpcoming,
                            tryColor: expectedColor,
                            usdColor: expectedColor,
                            compact: true,
                          ),
                          const SizedBox(height: 12),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.info_outline_rounded,
                                size: 15,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  l10n.tr('transferNotice'),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (summary.pendingOccurrences.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    SectionHeader(title: l10n.tr('pendingOccurrences')),
                    const SizedBox(height: 8),
                    for (
                      var i = 0;
                      i < summary.pendingOccurrences.length;
                      i++
                    ) ...[
                      if (i > 0) const SizedBox(height: 8),
                      PendingOccurrenceTile(
                        occurrence: summary.pendingOccurrences[i],
                        ruleName:
                            ruleNameMap[summary.pendingOccurrences[i].ruleId] ??
                            l10n.tr('recurringExpenses'),
                        accountName:
                            accountMap[summary.pendingOccurrences[i].accountId],
                        onConfirm: () async {
                          final ok = await showConfirmOccurrenceDialog(
                            context: context,
                            ref: ref,
                            occurrence: summary.pendingOccurrences[i],
                            ruleName:
                                ruleNameMap[summary
                                    .pendingOccurrences[i]
                                    .ruleId] ??
                                l10n.tr('recurringExpenses'),
                          );
                          if (ok && mounted) {
                            setState(() => _refreshToken++);
                          }
                        },
                        onSkip: () async {
                          final ok = await skipOccurrenceWithFeedback(
                            context: context,
                            ref: ref,
                            occurrence: summary.pendingOccurrences[i],
                          );
                          if (ok && mounted) {
                            setState(() => _refreshToken++);
                          }
                        },
                      ),
                    ],
                  ],
                  const SizedBox(height: 20),
                  SectionHeader(
                    title: l10n.tr('recurringExpenses'),
                    actionLabel: l10n.tr('add'),
                    onAction: () =>
                        context.push('/expenses/recurring/new').then((_) {
                          if (mounted) setState(() => _refreshToken++);
                        }),
                  ),
                  const SizedBox(height: 8),
                  if (rules.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.all(18),
                        child: Text(
                          l10n.tr('noRecurringExpenseYet'),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    )
                  else
                    for (var i = 0; i < rules.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      RecurringRuleCard(
                        rule: rules[i],
                        onTap: () => context
                            .push('/expenses/recurring/${rules[i].id}')
                            .then((_) {
                              if (mounted) setState(() => _refreshToken++);
                            }),
                      ),
                    ],
                  const SizedBox(height: 20),
                  SectionHeader(title: l10n.tr('expenseHistory')),
                  const SizedBox(height: 8),
                  if (summary.expenseHistory.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.all(18),
                        child: Text(
                          l10n.tr('noRecentTransactions'),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    )
                  else
                    Card(
                      child: Column(
                        children: [
                          for (
                            var i = 0;
                            i < summary.expenseHistory.length;
                            i++
                          ) ...[
                            if (i > 0)
                              Divider(
                                height: 1,
                                indent: 64,
                                color: theme.colorScheme.outlineVariant
                                    .withValues(alpha: 0.45),
                              ),
                            RecurringHistoryTile(
                              tx: summary.expenseHistory[i],
                              accountName:
                                  accountMap[summary
                                      .expenseHistory[i]
                                      .accountId],
                              category:
                                  summary.expenseHistory[i].categoryId != null
                                  ? categoryMap[summary
                                        .expenseHistory[i]
                                        .categoryId!]
                                  : null,
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final _outcomeSummaryProvider = FutureProvider.autoDispose
    .family<
      OutcomeIndicatorSummary,
      ({DateTime start, DateTime end, int token})
    >((ref, arg) {
      ref.watch(activityFeedProvider);
      ref.watch(recurringExpenseRulesProvider);
      ref.watch(pendingExpenseOccurrencesProvider);
      return ref
          .watch(recurringRepoProvider)
          .getOutcomeIndicatorSummary(start: arg.start, end: arg.end);
    });
