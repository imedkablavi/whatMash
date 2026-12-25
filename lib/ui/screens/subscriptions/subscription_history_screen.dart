import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class SubscriptionHistoryScreen extends ConsumerStatefulWidget {
  const SubscriptionHistoryScreen({super.key});

  @override
  ConsumerState<SubscriptionHistoryScreen> createState() =>
      _SubscriptionHistoryScreenState();
}

class _SubscriptionHistoryScreenState
    extends ConsumerState<SubscriptionHistoryScreen> {
  CurrencyCode? _currencyFilter;
  String _statusFilter = 'all';

  static const _statusOptions = <String>[
    'all',
    'paid',
    'auto_posted',
    'skipped',
    'unpaid',
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final historyAsync = ref.watch(subscriptionBillingHistoryProvider);
    final subsAsync = ref.watch(subscriptionsWithMetaProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('subscriptionHistory'))),
      body: historyAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('${l10n.tr('error')}: $err'),
          ),
        ),
        data: (allPeriods) {
          final subNameById = <int, String>{};
          final subsList = subsAsync.valueOrNull ?? const [];
          for (final meta in subsList) {
            subNameById[meta.subscription.id] = meta.subscription.name;
          }

          final filtered = allPeriods.where((p) {
            if (_currencyFilter != null &&
                CurrencyCode.fromCode(p.currency) != _currencyFilter) {
              return false;
            }
            if (_statusFilter != 'all' && p.status != _statusFilter) {
              return false;
            }
            return true;
          }).toList();

          var paidTotals = const CurrencyTotals();
          for (final p in filtered) {
            if (p.status == 'paid' || p.status == 'auto_posted') {
              paidTotals = paidTotals.add(
                CurrencyCode.fromCode(p.currency),
                p.amountMinor,
              );
            }
          }

          return ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 36),
            children: [
              // Currency filter chips
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: Text(l10n.tr('all')),
                    selected: _currencyFilter == null,
                    onSelected: (_) => setState(() => _currencyFilter = null),
                  ),
                  ChoiceChip(
                    label: const Text('TRY'),
                    selected: _currencyFilter == CurrencyCode.tryCurrency,
                    onSelected: (_) => setState(
                      () => _currencyFilter = CurrencyCode.tryCurrency,
                    ),
                  ),
                  ChoiceChip(
                    label: const Text('USD'),
                    selected: _currencyFilter == CurrencyCode.usd,
                    onSelected: (_) =>
                        setState(() => _currencyFilter = CurrencyCode.usd),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Status filter chips
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: _statusOptions.map((status) {
                    return Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        label: Text(_statusFilterLabel(status, l10n)),
                        selected: _statusFilter == status,
                        onSelected: (_) =>
                            setState(() => _statusFilter = status),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 12),
              if (filtered.isNotEmpty && !paidTotals.isEmpty) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: CurrencyTotalsPair(
                      totals: paidTotals,
                      label: l10n.tr('paidInPeriod'),
                      tryColor: WhatMashColors.incomeFor(theme.brightness),
                      usdColor: WhatMashColors.incomeFor(theme.brightness),
                      compact: true,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (filtered.isEmpty)
                EmptyStateView(
                  icon: Icons.history_rounded,
                  title: l10n.tr('noSubscriptionHistory'),
                )
              else
                ...filtered.map(
                  (period) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _HistoryPeriodCard(
                      period: period,
                      subscriptionName:
                          subNameById[period.subscriptionId] ??
                          '#${period.subscriptionId}',
                      onTap: subNameById.containsKey(period.subscriptionId)
                          ? () => context.push(
                              '/subscriptions/${period.subscriptionId}',
                            )
                          : null,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _HistoryPeriodCard extends StatelessWidget {
  const _HistoryPeriodCard({
    required this.period,
    required this.subscriptionName,
    this.onTap,
  });

  final SubscriptionBillingPeriod period;
  final String subscriptionName;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final dateFmt = DateFormat('yyyy-MM-dd');
    final curr = CurrencyCode.fromCode(period.currency);
    final statusColor = _statusColor(period.status, brightness, theme);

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
                children: [
                  Expanded(
                    child: Text(
                      subscriptionName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  MoneyText(
                    amountMinor: period.amountMinor,
                    currency: curr,
                    showCode: true,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _StatusBadge(
                    label: _statusLabel(period.status, l10n),
                    color: statusColor,
                  ),
                  if (period.isAutoEntry)
                    _StatusBadge(
                      label: l10n.tr('scheduledAutoEntryBadge'),
                      color: WhatMashColors.debtFor(brightness),
                      icon: Icons.schedule_rounded,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    '${dateFmt.format(period.periodStart)} – ${dateFmt.format(period.periodEnd)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${l10n.tr('dueDate')}: ',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          dateFmt.format(period.dueDate),
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (period.paidAt != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${l10n.tr('paidInPeriod')}: ',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(
                            dateFmt.format(period.paidAt!),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: WhatMashColors.incomeFor(brightness),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
              if (period.notes != null && period.notes!.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  period.notes!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.color, this.icon});

  final String label;
  final Color color;
  final IconData? icon;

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
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

String _statusFilterLabel(String status, AppLocalizations l10n) {
  return switch (status) {
    'paid' => l10n.tr('periodPaid'),
    'auto_posted' => l10n.tr('periodAutoPosted'),
    'skipped' => l10n.tr('periodSkipped'),
    'unpaid' => l10n.tr('periodUnpaid'),
    _ => l10n.tr('all'),
  };
}

String _statusLabel(String status, AppLocalizations l10n) {
  return switch (status) {
    'upcoming' => l10n.tr('periodUpcoming'),
    'unpaid' => l10n.tr('periodUnpaid'),
    'paid' => l10n.tr('periodPaid'),
    'auto_posted' => l10n.tr('periodAutoPosted'),
    'skipped' => l10n.tr('periodSkipped'),
    _ => status,
  };
}

Color _statusColor(String status, Brightness brightness, ThemeData theme) {
  return switch (status) {
    'paid' => WhatMashColors.incomeFor(brightness),
    'auto_posted' => WhatMashColors.transferFor(brightness),
    'unpaid' => WhatMashColors.expenseFor(brightness),
    'upcoming' => WhatMashColors.debtFor(brightness),
    'skipped' => theme.colorScheme.onSurfaceVariant,
    _ => theme.colorScheme.onSurfaceVariant,
  };
}
