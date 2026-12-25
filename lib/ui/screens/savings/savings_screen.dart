import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../data/repositories/savings_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class SavingsScreen extends ConsumerStatefulWidget {
  const SavingsScreen({super.key});

  @override
  ConsumerState<SavingsScreen> createState() => _SavingsScreenState();
}

class _SavingsScreenState extends ConsumerState<SavingsScreen> {
  String _statusFilter = 'all';

  static const _statusOptions = [
    'all',
    'active',
    'paused',
    'completed',
    'cancelled',
  ];

  Future<void> _openCreateGoal() async {
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const _SavingsGoalCreateSheet(),
    );
  }

  String _statusLabel(String status, AppLocalizations l10n) {
    return switch (status) {
      'all' => l10n.tr('all'),
      'active' => l10n.tr('statusActive'),
      'paused' => l10n.tr('savingsPaused'),
      'completed' => l10n.tr('savingsCompleted'),
      'cancelled' => l10n.tr('savingsCancelled'),
      _ => status,
    };
  }

  Color _statusColor(String status, Brightness brightness, ColorScheme scheme) {
    return switch (status) {
      'active' => scheme.primary,
      'completed' => WhatMashColors.incomeFor(brightness),
      'paused' => WhatMashColors.debtFor(brightness),
      'cancelled' => WhatMashColors.expenseFor(brightness),
      _ => scheme.onSurfaceVariant,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final summariesAsync = ref.watch(savingsGoalSummariesProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('savingsTitle'))),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'fab_savings_add',
        onPressed: _openCreateGoal,
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('addSavingsGoal')),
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
          var totals = const CurrencyTotals();
          for (final s in allSummaries) {
            if (s.goal.status == 'cancelled') continue;
            totals = totals.add(s.currency, s.savedMinor);
          }

          final filtered = _statusFilter == 'all'
              ? allSummaries
              : allSummaries
                    .where((s) => s.goal.status == _statusFilter)
                    .toList();

          return ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 96),
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(
                    alpha: 0.4,
                  ),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: theme.colorScheme.primary.withValues(alpha: 0.25),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l10n.tr('savingsAccountingNote'),
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: CurrencyTotalsPair(
                    totals: totals,
                    label: l10n.tr('savedAmount'),
                    tryColor: WhatMashColors.incomeFor(brightness),
                    usdColor: WhatMashColors.incomeFor(brightness),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: _statusOptions.map((status) {
                    return Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        label: Text(_statusLabel(status, l10n)),
                        selected: _statusFilter == status,
                        onSelected: (_) {
                          setState(() => _statusFilter = status);
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 14),
              if (allSummaries.isEmpty)
                EmptyStateView(
                  icon: Icons.savings_outlined,
                  title: l10n.tr('noSavingsGoalsYet'),
                  subtitle: l10n.tr('savingsSubtitle'),
                  actionLabel: l10n.tr('addSavingsGoal'),
                  onAction: _openCreateGoal,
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
                  (summary) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _SavingsGoalCard(
                      summary: summary,
                      statusLabel: _statusLabel(summary.goal.status, l10n),
                      statusColor: _statusColor(
                        summary.goal.status,
                        brightness,
                        theme.colorScheme,
                      ),
                      onTap: () => context.push('/savings/${summary.goal.id}'),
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

class _SavingsGoalCard extends StatelessWidget {
  const _SavingsGoalCard({
    required this.summary,
    required this.statusLabel,
    required this.statusColor,
    required this.onTap,
  });

  final SavingsGoalSummary summary;
  final String statusLabel;
  final Color statusColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final goal = summary.goal;
    final percent = (summary.progressRatio * 100).round();
    final barColor = summary.isCompleted || summary.isTargetReached
        ? WhatMashColors.incomeFor(brightness)
        : theme.colorScheme.primary;

    final modeColor = summary.isLinkedAccount
        ? WhatMashColors.transferFor(brightness)
        : theme.colorScheme.primary;

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: barColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      iconFromName(goal.iconName),
                      color: barColor,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          goal.name,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            _Badge(label: statusLabel, color: statusColor),
                            _Badge(
                              label: summary.isLinkedAccount
                                  ? (summary.linkedAccountName ??
                                        l10n.tr('linkedAccount'))
                                  : l10n.tr('modeVirtual'),
                              color: modeColor,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      summary.currency.code,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: summary.progressRatio,
                  minHeight: 8,
                  color: barColor,
                  backgroundColor: barColor.withValues(alpha: 0.14),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _GoalMetric(
                      label: l10n.tr('savedAmount'),
                      amountMinor: summary.savedMinor,
                      currency: summary.currency,
                      color: barColor,
                    ),
                  ),
                  Expanded(
                    child: _GoalMetric(
                      label: l10n.tr('targetAmount'),
                      amountMinor: goal.targetAmountMinor,
                      currency: summary.currency,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  Expanded(
                    child: _GoalMetric(
                      label: l10n.tr('remainingBalance'),
                      amountMinor: summary.remainingMinor,
                      currency: summary.currency,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (goal.targetDate != null)
                    Text(
                      '${l10n.tr('targetDate')}: ${goal.targetDate!.year}-${goal.targetDate!.month.toString().padLeft(2, '0')}-${goal.targetDate!.day.toString().padLeft(2, '0')}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  const Spacer(),
                  Text(
                    '$percent%',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: barColor,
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

class _GoalMetric extends StatelessWidget {
  const _GoalMetric({
    required this.label,
    required this.amountMinor,
    required this.currency,
    required this.color,
  });

  final String label;
  final int amountMinor;
  final CurrencyCode currency;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: MoneyText(
            amountMinor: amountMinor,
            currency: currency,
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 10.5,
        ),
      ),
    );
  }
}

class _SavingsGoalCreateSheet extends ConsumerStatefulWidget {
  const _SavingsGoalCreateSheet();

  @override
  ConsumerState<_SavingsGoalCreateSheet> createState() =>
      _SavingsGoalCreateSheetState();
}

class _SavingsGoalCreateSheetState
    extends ConsumerState<_SavingsGoalCreateSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _targetController;
  late final TextEditingController _notesController;

  CurrencyCode _currency = CurrencyCode.tryCurrency;
  DateTime? _targetDate;
  String _allocationMode = 'virtual';
  int? _linkedAccountId;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController();
    _targetController = TextEditingController();
    _notesController = TextEditingController();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _targetController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _pickTargetDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _targetDate ?? DateTime(now.year, now.month + 3, now.day),
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 30),
    );
    if (picked != null && mounted) {
      setState(() => _targetDate = picked);
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false) || _isSaving) return;
    final l10n = AppLocalizations.of(context);
    final targetMinor = MoneyFormatter.parseToMinor(_targetController.text);
    if (targetMinor == null || targetMinor <= 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('invalidAmount'))));
      return;
    }
    if (_allocationMode == 'linked_account' && _linkedAccountId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('selectAccount'))));
      return;
    }

    setState(() => _isSaving = true);
    try {
      await ref
          .read(savingsRepoProvider)
          .createGoal(
            name: _nameController.text.trim(),
            targetAmountMinor: targetMinor,
            currency: _currency,
            targetDate: _targetDate,
            allocationMode: _allocationMode,
            linkedAccountId: _allocationMode == 'linked_account'
                ? _linkedAccountId
                : null,
            notes: _notesController.text,
          );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
      setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final allAccounts =
        ref.watch(accountsWithBalancesProvider).valueOrNull ??
        const <AccountWithBalance>[];
    final matchingAccounts = allAccounts
        .where((a) => a.account.currency == _currency.code)
        .toList();
    final validAccountId =
        matchingAccounts.any((a) => a.account.id == _linkedAccountId)
        ? _linkedAccountId
        : null;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.tr('addSavingsGoal'),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _nameController,
                decoration: InputDecoration(labelText: l10n.tr('goalName')),
                validator: (val) => (val == null || val.trim().isEmpty)
                    ? l10n.tr('requiredField')
                    : null,
              ),
              const SizedBox(height: 12),
              Text(
                l10n.tr('currency'),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              SegmentedButton<CurrencyCode>(
                segments: const [
                  ButtonSegment(
                    value: CurrencyCode.tryCurrency,
                    label: Text('TRY (₺)'),
                  ),
                  ButtonSegment(
                    value: CurrencyCode.usd,
                    label: Text(r'USD ($)'),
                  ),
                ],
                selected: {_currency},
                onSelectionChanged: (sel) {
                  setState(() {
                    _currency = sel.first;
                    if (!allAccounts.any(
                      (a) =>
                          a.account.id == _linkedAccountId &&
                          a.account.currency == _currency.code,
                    )) {
                      _linkedAccountId = null;
                    }
                  });
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _targetController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: l10n.tr('targetAmount'),
                  prefixText: '${_currency.symbol} ',
                ),
                validator: (val) {
                  final parsed = MoneyFormatter.parseToMinor(val ?? '');
                  if (parsed == null || parsed <= 0) {
                    return l10n.tr('invalidAmount');
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _pickTargetDate,
                      icon: const Icon(Icons.calendar_today_outlined, size: 18),
                      label: Text(
                        _targetDate != null
                            ? '${_targetDate!.year}-${_targetDate!.month.toString().padLeft(2, '0')}-${_targetDate!.day.toString().padLeft(2, '0')}'
                            : '${l10n.tr('targetDate')} (${l10n.tr('optional')})',
                      ),
                    ),
                  ),
                  if (_targetDate != null) ...[
                    const SizedBox(width: 8),
                    IconButton(
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () => setState(() => _targetDate = null),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _allocationMode,
                decoration: InputDecoration(
                  labelText: l10n.tr('allocationMode'),
                ),
                items: [
                  DropdownMenuItem(
                    value: 'virtual',
                    child: Text(
                      l10n.tr('modeVirtual'),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  DropdownMenuItem(
                    value: 'linked_account',
                    child: Text(
                      l10n.tr('modeLinkedAccount'),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                onChanged: (val) {
                  if (val != null) {
                    setState(() {
                      _allocationMode = val;
                      if (val == 'virtual') _linkedAccountId = null;
                    });
                  }
                },
              ),
              if (_allocationMode == 'linked_account') ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<int?>(
                  isExpanded: true,
                  initialValue: validAccountId,
                  decoration: InputDecoration(
                    labelText: l10n.tr('linkedAccount'),
                  ),
                  items: matchingAccounts
                      .map(
                        (a) => DropdownMenuItem<int?>(
                          value: a.account.id,
                          child: Text('${a.bank.name} · ${a.account.name}'),
                        ),
                      )
                      .toList(),
                  onChanged: (val) => setState(() => _linkedAccountId = val),
                  validator: (val) =>
                      _allocationMode == 'linked_account' && val == null
                      ? l10n.tr('requiredField')
                      : null,
                ),
              ],
              const SizedBox(height: 12),
              TextFormField(
                controller: _notesController,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                ),
              ),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: _isSaving ? null : _save,
                child: _isSaving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(l10n.tr('save')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
