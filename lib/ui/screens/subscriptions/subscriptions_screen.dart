import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/repositories/subscription_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class SubscriptionsScreen extends ConsumerStatefulWidget {
  const SubscriptionsScreen({super.key});

  @override
  ConsumerState<SubscriptionsScreen> createState() =>
      _SubscriptionsScreenState();
}

class _SubscriptionsScreenState extends ConsumerState<SubscriptionsScreen> {
  String _statusFilter = 'all';
  bool _isProcessing = false;

  static const _statusOptions = <String>[
    'all',
    'active',
    'paused',
    'cancelled',
  ];

  Future<void> _processDuePeriods() async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    final l10n = AppLocalizations.of(context);
    try {
      final result = await ref
          .read(subscriptionRepoProvider)
          .processDueBillingPeriods();
      if (!mounted) return;
      final detail = (result.periodsCreated > 0 || result.autoPosted > 0)
          ? ' (+${result.periodsCreated} / ${result.autoPosted})'
          : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${l10n.tr('processedSummary')}$detail')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final subsAsync = ref.watch(subscriptionsWithMetaProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('subscriptions')),
        actions: [
          IconButton(
            tooltip: l10n.tr('subscriptionHistory'),
            icon: const Icon(Icons.history_rounded),
            onPressed: () => context.push('/subscriptions/history'),
          ),
          IconButton(
            tooltip: l10n.tr('processDueNow'),
            onPressed: _isProcessing ? null : _processDuePeriods,
            icon: _isProcessing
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
        heroTag: 'subscriptions_fab',
        onPressed: () => context.push('/subscriptions/new'),
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('addSubscription')),
      ),
      body: subsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('${l10n.tr('error')}: $err'),
          ),
        ),
        data: (allSubs) {
          final summary = _computeCurrentMonthSummary(allSubs);
          final filtered = _statusFilter == 'all'
              ? allSubs
              : allSubs
                    .where((s) => s.subscription.status == _statusFilter)
                    .toList();

          return ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 96),
            children: [
              _AccountingDisclosureBanner(
                text: l10n.tr('subscriptionAccountingNote'),
              ),
              const SizedBox(height: 12),
              _CommitmentsSummaryCard(summary: summary),
              const SizedBox(height: 14),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: _statusOptions.map((status) {
                    final selected = _statusFilter == status;
                    return Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        label: Text(_statusFilterLabel(status, l10n)),
                        selected: selected,
                        onSelected: (_) {
                          setState(() => _statusFilter = status);
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 12),
              if (allSubs.isEmpty)
                EmptyStateView(
                  icon: Icons.subscriptions_outlined,
                  title: l10n.tr('subscriptions'),
                  subtitle: l10n.tr('noSubscriptionsYet'),
                  actionLabel: l10n.tr('addSubscription'),
                  onAction: () => context.push('/subscriptions/new'),
                )
              else if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 40),
                  child: Center(
                    child: Text(
                      l10n.tr('empty'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                ...filtered.map(
                  (meta) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _SubscriptionCard(
                      meta: meta,
                      onTap: () => context.push(
                        '/subscriptions/${meta.subscription.id}',
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  _ComputedSummary _computeCurrentMonthSummary(
    List<SubscriptionWithMeta> allSubs,
  ) {
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month, 1);
    final monthEnd = DateTime(now.year, now.month + 1, 0);

    var activeCount = 0;
    var monthlyCommitment = const CurrencyTotals();
    var annualCommitment = const CurrencyTotals();
    var paidInPeriod = const CurrencyTotals();
    var dueInPeriod = const CurrencyTotals();
    DateTime? nextBillingDate;

    for (final meta in allSubs) {
      final sub = meta.subscription;
      if (sub.status == 'active') {
        activeCount++;
        final curr = meta.currency;
        monthlyCommitment = monthlyCommitment.add(
          curr,
          meta.monthlyEquivalentMinor,
        );
        annualCommitment = annualCommitment.add(
          curr,
          meta.annualEquivalentMinor,
        );
        final due = DateTime(
          sub.nextBillingDate.year,
          sub.nextBillingDate.month,
          sub.nextBillingDate.day,
        );
        if (nextBillingDate == null || due.isBefore(nextBillingDate)) {
          nextBillingDate = due;
        }
      }

      for (final p in meta.periods) {
        final dueDay = DateTime(p.dueDate.year, p.dueDate.month, p.dueDate.day);
        if (dueDay.isBefore(monthStart) || dueDay.isAfter(monthEnd)) continue;
        final curr = CurrencyCode.fromCode(p.currency);
        if (p.status == 'paid' || p.status == 'auto_posted') {
          paidInPeriod = paidInPeriod.add(curr, p.amountMinor);
        } else if (p.status == 'upcoming' || p.status == 'unpaid') {
          dueInPeriod = dueInPeriod.add(curr, p.amountMinor);
        }
      }
    }

    return _ComputedSummary(
      activeCount: activeCount,
      monthlyCommitment: monthlyCommitment,
      annualCommitment: annualCommitment,
      paidInPeriod: paidInPeriod,
      dueInPeriod: dueInPeriod,
      nextBillingDate: nextBillingDate,
    );
  }
}

class _ComputedSummary {
  const _ComputedSummary({
    required this.activeCount,
    required this.monthlyCommitment,
    required this.annualCommitment,
    required this.paidInPeriod,
    required this.dueInPeriod,
    this.nextBillingDate,
  });

  final int activeCount;
  final CurrencyTotals monthlyCommitment;
  final CurrencyTotals annualCommitment;
  final CurrencyTotals paidInPeriod;
  final CurrencyTotals dueInPeriod;
  final DateTime? nextBillingDate;
}

class _AccountingDisclosureBanner extends StatelessWidget {
  const _AccountingDisclosureBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 12,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: theme.colorScheme.onSecondaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CommitmentsSummaryCard extends StatelessWidget {
  const _CommitmentsSummaryCard({required this.summary});

  final _ComputedSummary summary;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final dateFmt = DateFormat('yyyy-MM-dd');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.subscriptions_rounded,
                    color: theme.colorScheme.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l10n.tr('monthlyCommitment'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    l10n.trParams('activeSubscriptionsCount', {
                      'count': '${summary.activeCount}',
                    }),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            CurrencyTotalsPair(
              totals: summary.monthlyCommitment,
              tryColor: theme.colorScheme.primary,
              usdColor: WhatMashColors.transferFor(brightness),
            ),
            const SizedBox(height: 12),
            CurrencyTotalsPair(
              totals: summary.annualCommitment,
              label: l10n.tr('annualCommitment'),
              compact: true,
            ),
            const Divider(height: 24),
            CurrencyTotalsPair(
              totals: summary.paidInPeriod,
              label: l10n.tr('paidInPeriod'),
              tryColor: WhatMashColors.incomeFor(brightness),
              usdColor: WhatMashColors.incomeFor(brightness),
              compact: true,
            ),
            const SizedBox(height: 10),
            CurrencyTotalsPair(
              totals: summary.dueInPeriod,
              label: l10n.tr('dueInPeriod'),
              tryColor: WhatMashColors.debtFor(brightness),
              usdColor: WhatMashColors.debtFor(brightness),
              compact: true,
            ),
            if (summary.nextBillingDate != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(
                    Icons.event_rounded,
                    size: 16,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${l10n.tr('nextBillingDate')}: ',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(
                      dateFmt.format(summary.nextBillingDate!),
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SubscriptionCard extends StatelessWidget {
  const _SubscriptionCard({required this.meta, required this.onTap});

  final SubscriptionWithMeta meta;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final sub = meta.subscription;
    final dateFmt = DateFormat('yyyy-MM-dd');
    final statusColor = _subscriptionStatusColor(sub.status, brightness, theme);
    final isAuto = sub.recordingMode == 'automatic';
    final freqShort = _frequencyShortLabel(sub.billingFrequency, l10n);

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      meta.category != null
                          ? iconFromName(meta.category!.iconName)
                          : Icons.subscriptions_rounded,
                      color: statusColor,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                sub.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _StatusPill(
                              label: _subscriptionStatusLabel(sub.status, l10n),
                              color: statusColor,
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            MoneyText(
                              amountMinor: sub.amountMinor,
                              currency: meta.currency,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '/ $freqShort',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.5,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '≈',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    MoneyText(
                      amountMinor: meta.monthlyEquivalentMinor,
                      currency: meta.currency,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    Text(
                      '/ ${_frequencyShortLabel('monthly', l10n)}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        '(${meta.equivalentFormula})',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.event_outlined,
                        size: 15,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${sub.status == 'cancelled' && sub.cancellationDate != null ? l10n.tr('cancellationDate') : l10n.tr('nextBillingDate')}: ',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          dateFmt.format(
                            sub.status == 'cancelled' &&
                                    sub.cancellationDate != null
                                ? sub.cancellationDate!
                                : sub.nextBillingDate,
                          ),
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  _ModeBadge(
                    isAutomatic: isAuto,
                    label: isAuto
                        ? l10n.tr('modeAutomatic')
                        : l10n.tr('modeConfirmation'),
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

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 8,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _ModeBadge extends StatelessWidget {
  const _ModeBadge({required this.isAutomatic, required this.label});

  final bool isAutomatic;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = isAutomatic
        ? WhatMashColors.debtFor(theme.brightness)
        : theme.colorScheme.primary;
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 8,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isAutomatic ? Icons.schedule_rounded : Icons.touch_app_outlined,
            size: 13,
            color: color,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _statusFilterLabel(String status, AppLocalizations l10n) {
  return switch (status) {
    'active' => l10n.tr('subStatusActive'),
    'paused' => l10n.tr('subStatusPaused'),
    'cancelled' => l10n.tr('subStatusCancelled'),
    _ => l10n.tr('all'),
  };
}

String _subscriptionStatusLabel(String status, AppLocalizations l10n) {
  return switch (status) {
    'active' => l10n.tr('subStatusActive'),
    'paused' => l10n.tr('subStatusPaused'),
    'cancelled' => l10n.tr('subStatusCancelled'),
    _ => status,
  };
}

Color _subscriptionStatusColor(
  String status,
  Brightness brightness,
  ThemeData theme,
) {
  return switch (status) {
    'active' => WhatMashColors.incomeFor(brightness),
    'paused' => WhatMashColors.debtFor(brightness),
    'cancelled' => WhatMashColors.expenseFor(brightness),
    _ => theme.colorScheme.onSurfaceVariant,
  };
}

String _frequencyShortLabel(String frequency, AppLocalizations l10n) {
  return switch (frequency) {
    'weekly' => l10n.tr('freqWeekly'),
    'monthly' => l10n.tr('freqMonthly'),
    'quarterly' => l10n.tr('freqQuarterly'),
    'semiannual' => l10n.tr('freqSemiannual'),
    'annual' => l10n.tr('freqAnnual'),
    'custom' => l10n.tr('freqCustom'),
    _ => frequency,
  };
}
