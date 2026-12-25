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

class IncomeOverviewScreen extends ConsumerStatefulWidget {
  const IncomeOverviewScreen({super.key});

  @override
  ConsumerState<IncomeOverviewScreen> createState() =>
      _IncomeOverviewScreenState();
}

class _IncomeOverviewScreenState extends ConsumerState<IncomeOverviewScreen> {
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
      ref.invalidate(recurringIncomeRulesProvider);
      ref.invalidate(pendingIncomeOccurrencesProvider);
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
    final accent = WhatMashColors.incomeFor(b);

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
                  child: Icon(Icons.repeat_rounded, color: accent),
                ),
                title: Text(
                  l10n.tr('addRecurringIncome'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(l10n.tr('modeConfirmationHint')),
                onTap: () {
                  Navigator.of(ctx).pop();
                  context.push('/income/recurring/new').then((_) {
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
                  child: Icon(Icons.south_west_rounded, color: accent),
                ),
                title: Text(
                  l10n.tr('addIncome'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(l10n.tr('oneTimeIncome')),
                onTap: () {
                  Navigator.of(ctx).pop();
                  context.push('/transactions/new?type=income').then((_) {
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
    final incomeColor = WhatMashColors.incomeFor(b);
    final expectedColor = WhatMashColors.debtFor(b);

    final filter = DashboardFilterState(period: _period);
    final range = filter.resolveRange();

    final rulesAsync = ref.watch(recurringIncomeRulesProvider);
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
      _incomeSummaryProvider((
        start: range.start,
        end: range.end,
        token: _refreshToken,
      )),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('incomeOverview')),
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
        heroTag: 'income_overview_fab',
        onPressed: _showAddSheet,
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('add')),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(recurringIncomeRulesProvider);
          ref.invalidate(pendingIncomeOccurrencesProvider);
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
                                color: incomeColor,
                                icon: Icons.trending_up_rounded,
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          CurrencyTotalsPair(
                            label: l10n.tr('actualReceived'),
                            totals: summary.actualReceived,
                            tryColor: incomeColor,
                            usdColor: incomeColor,
                            showSign: true,
                          ),
                          const SizedBox(height: 10),
                          CurrencyTotalsPair(
                            label: l10n.tr('recurringIncome'),
                            totals: summary.recurringReceived,
                            tryColor: incomeColor,
                            usdColor: incomeColor,
                            compact: true,
                          ),
                          const SizedBox(height: 10),
                          CurrencyTotalsPair(
                            label: l10n.tr('oneTimeIncome'),
                            totals: summary.oneTimeReceived,
                            tryColor: theme.colorScheme.onSurface,
                            usdColor: theme.colorScheme.onSurface,
                            compact: true,
                          ),
                          const SizedBox(height: 10),
                          CurrencyTotalsPair(
                            label: l10n.tr('expectedUpcoming'),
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
                                  l10n.tr('actualVsExpectedHint'),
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
                            l10n.tr('recurringIncome'),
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
                                l10n.tr('recurringIncome'),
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
                    title: l10n.tr('recurringIncome'),
                    actionLabel: l10n.tr('add'),
                    onAction: () =>
                        context.push('/income/recurring/new').then((_) {
                          if (mounted) setState(() => _refreshToken++);
                        }),
                  ),
                  const SizedBox(height: 8),
                  if (rules.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.all(18),
                        child: Text(
                          l10n.tr('noRecurringIncomeYet'),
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
                            .push('/income/recurring/${rules[i].id}')
                            .then((_) {
                              if (mounted) setState(() => _refreshToken++);
                            }),
                      ),
                    ],
                  const SizedBox(height: 20),
                  SectionHeader(title: l10n.tr('incomeHistory')),
                  const SizedBox(height: 8),
                  if (summary.incomeHistory.isEmpty)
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
                            i < summary.incomeHistory.length;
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
                              tx: summary.incomeHistory[i],
                              accountName:
                                  accountMap[summary
                                      .incomeHistory[i]
                                      .accountId],
                              category:
                                  summary.incomeHistory[i].categoryId != null
                                  ? categoryMap[summary
                                        .incomeHistory[i]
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

final _incomeSummaryProvider = FutureProvider.autoDispose
    .family<
      IncomeIndicatorSummary,
      ({DateTime start, DateTime end, int token})
    >((ref, arg) {
      ref.watch(activityFeedProvider);
      ref.watch(recurringIncomeRulesProvider);
      ref.watch(pendingIncomeOccurrencesProvider);
      return ref
          .watch(recurringRepoProvider)
          .getIncomeIndicatorSummary(start: arg.start, end: arg.end);
    });
