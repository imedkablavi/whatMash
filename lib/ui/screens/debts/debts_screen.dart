import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/repositories/debt_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class DebtsScreen extends ConsumerStatefulWidget {
  const DebtsScreen({super.key});

  @override
  ConsumerState<DebtsScreen> createState() => _DebtsScreenState();
}

class _DebtsScreenState extends ConsumerState<DebtsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  String _selectedDirection = 'owed_by_me';
  String _statusFilter = 'all';

  static const _statusOptions = <String>[
    'all',
    'active',
    'partially_paid',
    'paid',
    'overdue',
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) return;
      final next = _tabController.index == 0 ? 'owed_by_me' : 'owed_to_me';
      if (next != _selectedDirection) {
        setState(() {
          _selectedDirection = next;
        });
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final summariesAsync = ref.watch(debtSummariesProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('debts')),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(54),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.55,
                ),
                borderRadius: BorderRadius.circular(14),
              ),
              child: TabBar(
                controller: _tabController,
                padding: const EdgeInsets.all(4),
                indicator: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(11),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.06),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                labelColor: theme.colorScheme.primary,
                unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
                tabs: [
                  Tab(text: l10n.tr('debtsOwedByMe')),
                  Tab(text: l10n.tr('moneyOwedToMe')),
                ],
              ),
            ),
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'debts_fab',
        onPressed: () =>
            context.push('/debts/new?direction=$_selectedDirection'),
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('addDebt')),
      ),
      body: summariesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('${l10n.tr('error')}: $err'),
          ),
        ),
        data: (allSummaries) {
          final directionSummaries = allSummaries
              .where((s) => s.debt.direction == _selectedDirection)
              .toList();

          var outstandingTotals = const CurrencyTotals();
          for (final s in directionSummaries) {
            if (s.remainingMinor > 0) {
              outstandingTotals = outstandingTotals.add(
                s.currency,
                s.remainingMinor,
              );
            }
          }

          final filtered = _statusFilter == 'all'
              ? directionSummaries
              : directionSummaries
                    .where((s) => s.debt.status == _statusFilter)
                    .toList();

          final accentColor = _selectedDirection == 'owed_by_me'
              ? WhatMashColors.debtFor(brightness)
              : WhatMashColors.incomeFor(brightness);

          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 0),
                  child: Card(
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
                                  color: accentColor.withValues(alpha: 0.14),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  _selectedDirection == 'owed_by_me'
                                      ? Icons.arrow_upward_rounded
                                      : Icons.arrow_downward_rounded,
                                  color: accentColor,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _selectedDirection == 'owed_by_me'
                                      ? l10n.tr('owedByMe')
                                      : l10n.tr('owedToMe'),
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
                                  color: theme
                                      .colorScheme
                                      .surfaceContainerHighest
                                      .withValues(alpha: 0.6),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  '${directionSummaries.where((s) => s.remainingMinor > 0).length}',
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          CurrencyTotalsPair(
                            totals: outstandingTotals,
                            label: l10n.tr('remainingBalance'),
                            tryColor: accentColor,
                            usdColor: accentColor,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 8),
                  child: Row(
                    children: _statusOptions.map((status) {
                      final selected = _statusFilter == status;
                      return Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: FilterChip(
                          selected: selected,
                          label: Text(_statusLabel(status, l10n)),
                          onSelected: (_) =>
                              setState(() => _statusFilter = status),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
              if (filtered.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyStateView(
                    icon: Icons.handshake_outlined,
                    title: l10n.tr('empty'),
                    subtitle: l10n.tr('debtNoBalanceChangeHint'),
                    actionLabel: l10n.tr('addDebt'),
                    onAction: () => context.push(
                      '/debts/new?direction=$_selectedDirection',
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 16, 96),
                  sliver: SliverList.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final summary = filtered[index];
                      return _DebtCard(
                        summary: summary,
                        onTap: () => context.push('/debts/${summary.debt.id}'),
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  String _statusLabel(String status, AppLocalizations l10n) {
    return switch (status) {
      'all' => l10n.tr('all'),
      'active' => l10n.tr('statusActive'),
      'partially_paid' => l10n.tr('statusPartiallyPaid'),
      'paid' => l10n.tr('statusPaid'),
      'overdue' => l10n.tr('statusOverdue'),
      _ => status,
    };
  }
}

class _DebtCard extends StatelessWidget {
  const _DebtCard({required this.summary, required this.onTap});

  final DebtSummary summary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final debt = summary.debt;
    final isOwedByMe = debt.direction == 'owed_by_me';
    final statusColor = _debtStatusColor(debt.status, brightness);
    final directionColor = isOwedByMe
        ? WhatMashColors.debtFor(brightness)
        : WhatMashColors.incomeFor(brightness);
    final dateFmt = DateFormat('yyyy-MM-dd');
    final paidInstCount = summary.installments
        .where((i) => i.status == 'paid')
        .length;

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
                      color: directionColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      isOwedByMe
                          ? Icons.call_made_rounded
                          : Icons.call_received_rounded,
                      color: directionColor,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          debt.counterparty,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (debt.description.trim().isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            debt.description,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _StatusBadge(
                    label: _debtStatusLabel(debt.status, l10n),
                    color: statusColor,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.tr('remainingBalance'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: MoneyText(
                            amountMinor: summary.remainingMinor,
                            currency: summary.currency,
                            showCode: true,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: summary.remainingMinor > 0
                                  ? theme.colorScheme.onSurface
                                  : WhatMashColors.incomeFor(brightness),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        l10n.tr('principal'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      MoneyText(
                        amountMinor: debt.principalMinor,
                        currency: summary.currency,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: summary.progress.clamp(0.0, 1.0),
                  minHeight: 7,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    debt.status == 'paid'
                        ? WhatMashColors.incomeFor(brightness)
                        : (debt.status == 'overdue'
                              ? WhatMashColors.expenseFor(brightness)
                              : directionColor),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 6,
                children: [
                  if (debt.dueDate != null)
                    _MetaChip(
                      icon: Icons.event_rounded,
                      label:
                          '${l10n.tr('dueDate')}: ${dateFmt.format(debt.dueDate!)}',
                      color: debt.status == 'overdue'
                          ? WhatMashColors.expenseFor(brightness)
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  if (summary.installments.isNotEmpty)
                    _MetaChip(
                      icon: Icons.calendar_view_month_rounded,
                      label:
                          '${l10n.tr('installments')}: $paidInstCount/${summary.installments.length}',
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  if (summary.linkedAccount != null)
                    _MetaChip(
                      icon: Icons.account_balance_wallet_outlined,
                      label: summary.linkedAccount!.name,
                      color: theme.colorScheme.onSurfaceVariant,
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

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 10,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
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

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

Color _debtStatusColor(String status, Brightness brightness) {
  return switch (status) {
    'paid' => WhatMashColors.incomeFor(brightness),
    'overdue' => WhatMashColors.expenseFor(brightness),
    'partially_paid' => WhatMashColors.transferFor(brightness),
    _ => WhatMashColors.debtFor(brightness),
  };
}

String _debtStatusLabel(String status, AppLocalizations l10n) {
  return switch (status) {
    'active' => l10n.tr('statusActive'),
    'partially_paid' => l10n.tr('statusPartiallyPaid'),
    'paid' => l10n.tr('statusPaid'),
    'overdue' => l10n.tr('statusOverdue'),
    'pending' => l10n.tr('statusPending'),
    _ => status,
  };
}
