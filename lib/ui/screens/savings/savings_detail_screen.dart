import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../data/repositories/savings_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class SavingsDetailScreen extends ConsumerStatefulWidget {
  const SavingsDetailScreen({super.key, required this.goalId});

  final int goalId;

  @override
  ConsumerState<SavingsDetailScreen> createState() =>
      _SavingsDetailScreenState();
}

class _SavingsDetailScreenState extends ConsumerState<SavingsDetailScreen> {
  Stream<List<SavingsContribution>>? _contributionsStream;

  @override
  void initState() {
    super.initState();
    _contributionsStream = ref
        .read(savingsRepoProvider)
        .watchContributions(widget.goalId);
  }

  String _statusLabel(String status, AppLocalizations l10n) {
    return switch (status) {
      'active' => l10n.tr('statusActive'),
      'paused' => l10n.tr('savingsPaused'),
      'completed' => l10n.tr('savingsCompleted'),
      'cancelled' => l10n.tr('savingsCancelled'),
      _ => status,
    };
  }

  Future<void> _updateStatus(String status) async {
    final l10n = AppLocalizations.of(context);
    try {
      await ref.read(savingsRepoProvider).updateStatus(widget.goalId, status);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _openEditGoal(SavingsGoalSummary summary) async {
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _EditSavingsGoalSheet(summary: summary),
    );
  }

  Future<void> _deleteGoal(SavingsGoalSummary summary) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(
      context,
      message: '${summary.goal.name}\n${l10n.tr('confirmDeleteMessage')}',
    );
    if (!confirmed || !mounted) return;
    try {
      await ref.read(savingsRepoProvider).deleteGoal(summary.goal.id);
      if (!mounted) return;
      context.pop();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _openContributionForm(
    SavingsGoalSummary summary, {
    SavingsContribution? existing,
  }) async {
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) =>
          _ContributionFormSheet(summary: summary, existing: existing),
    );
  }

  Future<void> _deleteContribution(SavingsContribution contribution) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(context);
    if (!confirmed || !mounted) return;
    try {
      await ref.read(savingsRepoProvider).deleteContribution(contribution.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final summariesAsync = ref.watch(savingsGoalSummariesProvider);

    return summariesAsync.when(
      loading: () => Scaffold(
        appBar: AppBar(title: Text(l10n.tr('savingsTitle'))),
        body: const Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        appBar: AppBar(title: Text(l10n.tr('savingsTitle'))),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('${l10n.tr('error')}: $err'),
          ),
        ),
      ),
      data: (summaries) {
        final summary = summaries
            .where((s) => s.goal.id == widget.goalId)
            .firstOrNull;
        if (summary == null) {
          return Scaffold(
            appBar: AppBar(title: Text(l10n.tr('savingsTitle'))),
            body: EmptyStateView(
              icon: Icons.savings_outlined,
              title: l10n.tr('empty'),
            ),
          );
        }

        final goal = summary.goal;
        final percent = (summary.progressRatio * 100).round();
        final barColor = summary.isCompleted || summary.isTargetReached
            ? WhatMashColors.incomeFor(brightness)
            : theme.colorScheme.primary;

        return Scaffold(
          appBar: AppBar(
            title: Text(goal.name),
            actions: [
              IconButton(
                tooltip: l10n.tr('edit'),
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => _openEditGoal(summary),
              ),
              IconButton(
                tooltip: l10n.tr('delete'),
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: () => _deleteGoal(summary),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            heroTag: 'fab_savings_contrib_add',
            onPressed: () => _openContributionForm(summary),
            icon: const Icon(Icons.add_rounded),
            label: Text(l10n.tr('addContribution')),
          ),
          body: ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 96),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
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
                              size: 24,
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
                                const SizedBox(height: 2),
                                Text(
                                  summary.isLinkedAccount
                                      ? '${l10n.tr('modeLinkedAccount')}: ${summary.linkedBankName != null ? '${summary.linkedBankName} · ' : ''}${summary.linkedAccountName ?? ''}'
                                      : l10n.tr('modeVirtual'),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            '$percent%',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: barColor,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: LinearProgressIndicator(
                          value: summary.progressRatio,
                          minHeight: 10,
                          color: barColor,
                          backgroundColor: barColor.withValues(alpha: 0.14),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: _DetailMetric(
                              label: l10n.tr('savedAmount'),
                              amountMinor: summary.savedMinor,
                              currency: summary.currency,
                              color: barColor,
                            ),
                          ),
                          Expanded(
                            child: _DetailMetric(
                              label: l10n.tr('targetAmount'),
                              amountMinor: goal.targetAmountMinor,
                              currency: summary.currency,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                          Expanded(
                            child: _DetailMetric(
                              label: l10n.tr('remainingBalance'),
                              amountMinor: summary.remainingMinor,
                              currency: summary.currency,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      if (goal.targetDate != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          '${l10n.tr('targetDate')}: ${goal.targetDate!.year}-${goal.targetDate!.month.toString().padLeft(2, '0')}-${goal.targetDate!.day.toString().padLeft(2, '0')}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (goal.notes != null &&
                          goal.notes!.trim().isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(goal.notes!, style: theme.textTheme.bodySmall),
                      ],
                      const SizedBox(height: 14),
                      Text(
                        l10n.tr('status'),
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children:
                            const [
                              'active',
                              'paused',
                              'completed',
                              'cancelled',
                            ].map((status) {
                              return ChoiceChip(
                                label: Text(_statusLabel(status, l10n)),
                                selected: goal.status == status,
                                onSelected: (selected) {
                                  if (selected && goal.status != status) {
                                    _updateStatus(status);
                                  }
                                },
                              );
                            }).toList(),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 18),
              SectionHeader(
                title: l10n.tr('contributionHistory'),
                actionLabel: l10n.tr('addContribution'),
                onAction: () => _openContributionForm(summary),
              ),
              const SizedBox(height: 8),
              StreamBuilder<List<SavingsContribution>>(
                stream: _contributionsStream,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting &&
                      !snapshot.hasData) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 32),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  if (snapshot.hasError) {
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text('${l10n.tr('error')}: ${snapshot.error}'),
                      ),
                    );
                  }
                  final items = snapshot.data ?? const <SavingsContribution>[];
                  if (items.isEmpty) {
                    return EmptyStateView(
                      icon: Icons.history_rounded,
                      title: l10n.tr('empty'),
                    );
                  }
                  return Column(
                    children: items
                        .map(
                          (item) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _ContributionCard(
                              contribution: item,
                              onEdit: () => _openContributionForm(
                                summary,
                                existing: item,
                              ),
                              onDelete: () => _deleteContribution(item),
                            ),
                          ),
                        )
                        .toList(),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DetailMetric extends StatelessWidget {
  const _DetailMetric({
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
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _ContributionCard extends StatelessWidget {
  const _ContributionCard({
    required this.contribution,
    required this.onEdit,
    required this.onDelete,
  });

  final SavingsContribution contribution;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final isWithdrawal = contribution.kind == 'withdrawal';
    final amountColor = isWithdrawal
        ? WhatMashColors.expenseFor(brightness)
        : WhatMashColors.incomeFor(brightness);
    final currency = CurrencyCode.fromCode(contribution.currency);
    final d = contribution.contributionDate;
    final dateStr =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final isTransfer = contribution.contributionMode == 'linked_transfer';

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: amountColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                isWithdrawal
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
                color: amountColor,
                size: 18,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      MoneyText(
                        amountMinor: isWithdrawal
                            ? -contribution.amountMinor
                            : contribution.amountMinor,
                        currency: currency,
                        showSign: true,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: amountColor,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color:
                              (isTransfer
                                      ? WhatMashColors.transferFor(brightness)
                                      : theme.colorScheme.primary)
                                  .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          isTransfer
                              ? l10n.tr('transfer')
                              : l10n.tr('calCategoryPersonal'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: isTransfer
                                ? WhatMashColors.transferFor(brightness)
                                : theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    dateStr,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (contribution.notes != null &&
                      contribution.notes!.trim().isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      contribution.notes!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: l10n.tr('edit'),
              icon: const Icon(Icons.edit_outlined, size: 19),
              onPressed: onEdit,
            ),
            IconButton(
              tooltip: l10n.tr('delete'),
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 19,
                color: WhatMashColors.expenseFor(brightness),
              ),
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}

class _EditSavingsGoalSheet extends ConsumerStatefulWidget {
  const _EditSavingsGoalSheet({required this.summary});

  final SavingsGoalSummary summary;

  @override
  ConsumerState<_EditSavingsGoalSheet> createState() =>
      _EditSavingsGoalSheetState();
}

class _EditSavingsGoalSheetState extends ConsumerState<_EditSavingsGoalSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _targetController;
  late final TextEditingController _notesController;

  DateTime? _targetDate;
  late String _allocationMode;
  int? _linkedAccountId;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final g = widget.summary.goal;
    _nameController = TextEditingController(text: g.name);
    _targetController = TextEditingController(
      text: MoneyFormatter.formatForInput(g.targetAmountMinor),
    );
    _notesController = TextEditingController(text: g.notes ?? '');
    _targetDate = g.targetDate;
    _allocationMode = g.allocationMode;
    _linkedAccountId = g.linkedAccountId;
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
      firstDate: DateTime(now.year - 5),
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

    setState(() => _isSaving = true);
    try {
      await ref
          .read(savingsRepoProvider)
          .updateGoal(
            goalId: widget.summary.goal.id,
            name: _nameController.text.trim(),
            targetAmountMinor: targetMinor,
            targetDate: _targetDate,
            clearTargetDate: _targetDate == null,
            allocationMode: _allocationMode,
            linkedAccountId: _allocationMode == 'linked_account'
                ? _linkedAccountId
                : null,
            clearLinkedAccount: _allocationMode == 'virtual',
            notes: _notesController.text,
            clearNotes: _notesController.text.trim().isEmpty,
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
    final currency = widget.summary.currency;
    final allAccounts =
        ref.watch(accountsWithBalancesProvider).valueOrNull ??
        const <AccountWithBalance>[];
    final matchingAccounts = allAccounts
        .where((a) => a.account.currency == currency.code)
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
                l10n.tr('editSavingsGoal'),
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
              TextFormField(
                controller: _targetController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: l10n.tr('targetAmount'),
                  prefixText: '${currency.symbol} ',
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

class _ContributionFormSheet extends ConsumerStatefulWidget {
  const _ContributionFormSheet({required this.summary, this.existing});

  final SavingsGoalSummary summary;
  final SavingsContribution? existing;

  @override
  ConsumerState<_ContributionFormSheet> createState() =>
      _ContributionFormSheetState();
}

class _ContributionFormSheetState
    extends ConsumerState<_ContributionFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountController;
  late final TextEditingController _notesController;

  late String _kind;
  late DateTime _date;
  int? _sourceAccountId;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _amountController = TextEditingController(
      text: e != null ? MoneyFormatter.formatForInput(e.amountMinor) : '',
    );
    _notesController = TextEditingController(text: e?.notes ?? '');
    _kind = e?.kind ?? 'deposit';
    _date = e?.contributionDate ?? DateTime.now();
  }

  @override
  void dispose() {
    _amountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() => _date = picked);
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false) || _isSaving) return;
    final l10n = AppLocalizations.of(context);
    final amountMinor = MoneyFormatter.parseToMinor(_amountController.text);
    if (amountMinor == null || amountMinor <= 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('invalidAmount'))));
      return;
    }

    final needsSourceAccount =
        widget.existing == null && widget.summary.isLinkedAccount;
    if (needsSourceAccount && _sourceAccountId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('selectSourceAccount'))));
      return;
    }

    setState(() => _isSaving = true);
    try {
      final repo = ref.read(savingsRepoProvider);
      final existing = widget.existing;
      if (existing == null) {
        await repo.addContribution(
          goalId: widget.summary.goal.id,
          amountMinor: amountMinor,
          date: _date,
          kind: _kind,
          sourceAccountId: needsSourceAccount ? _sourceAccountId : null,
          notes: _notesController.text,
        );
      } else {
        await repo.editContribution(
          contributionId: existing.id,
          amountMinor: amountMinor,
          date: _date,
          notes: _notesController.text,
          clearNotes: _notesController.text.trim().isEmpty,
        );
      }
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
    final currency = widget.summary.currency;
    final linkedId = widget.summary.goal.linkedAccountId;
    final needsSourceAccount =
        widget.existing == null && widget.summary.isLinkedAccount;

    final allAccounts =
        ref.watch(accountsWithBalancesProvider).valueOrNull ??
        const <AccountWithBalance>[];
    final sourceAccounts = allAccounts
        .where(
          (a) =>
              a.account.currency == currency.code && a.account.id != linkedId,
        )
        .toList();
    final validSourceId =
        sourceAccounts.any((a) => a.account.id == _sourceAccountId)
        ? _sourceAccountId
        : null;

    final dateStr =
        '${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}';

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
                l10n.tr(widget.existing == null ? 'addContribution' : 'edit'),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 16),
              if (widget.existing == null) ...[
                SegmentedButton<String>(
                  segments: [
                    ButtonSegment(
                      value: 'deposit',
                      icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                      label: Text(l10n.tr('add')),
                    ),
                    ButtonSegment(
                      value: 'withdrawal',
                      icon: const Icon(Icons.arrow_upward_rounded, size: 16),
                      label: Text(l10n.tr('clsCashWithdrawal')),
                    ),
                  ],
                  selected: {_kind},
                  onSelectionChanged: (sel) {
                    setState(() => _kind = sel.first);
                  },
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                controller: _amountController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: l10n.tr('contributionAmount'),
                  prefixText: '${currency.symbol} ',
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
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_today_outlined, size: 18),
                label: Text('${l10n.tr('date')}: $dateStr'),
              ),
              if (needsSourceAccount) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<int?>(
                  isExpanded: true,
                  initialValue: validSourceId,
                  decoration: InputDecoration(
                    labelText: l10n.tr('selectSourceAccount'),
                  ),
                  items: sourceAccounts
                      .map(
                        (a) => DropdownMenuItem<int?>(
                          value: a.account.id,
                          child: Text(
                            '${a.bank.name} · ${a.account.name} (${MoneyFormatter.format(a.currentBalanceMinor, currency)})',
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (val) => setState(() => _sourceAccountId = val),
                  validator: (val) => needsSourceAccount && val == null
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
