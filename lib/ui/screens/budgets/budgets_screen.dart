import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../data/repositories/budget_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class BudgetsScreen extends ConsumerStatefulWidget {
  const BudgetsScreen({super.key});

  @override
  ConsumerState<BudgetsScreen> createState() => _BudgetsScreenState();
}

class _BudgetsScreenState extends ConsumerState<BudgetsScreen> {
  late int _year;
  late int _month;
  CurrencyCode? _currencyFilter;
  bool _showInactive = false;

  bool _isLoading = true;
  Object? _error;
  List<BudgetStatus> _statuses = const [];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _year = now.year;
    _month = now.month;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadStatuses());
  }

  Future<void> _loadStatuses() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final results = await ref
          .read(budgetRepoProvider)
          .getBudgetStatusesForMonth(
            _year,
            _month,
            currency: _currencyFilter,
            includeInactive: _showInactive,
          );
      if (!mounted) return;
      setState(() {
        _statuses = results;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _isLoading = false;
      });
    }
  }

  void _shiftMonth(int delta) {
    final next = DateTime(_year, _month + delta, 1);
    setState(() {
      _year = next.year;
      _month = next.month;
    });
    _loadStatuses();
  }

  Future<void> _openBudgetForm({Budget? existing}) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _BudgetFormSheet(existing: existing),
    );
    if (saved == true && mounted) {
      _loadStatuses();
    }
  }

  Future<void> _toggleActive(BudgetStatus status) async {
    final l10n = AppLocalizations.of(context);
    try {
      await ref
          .read(budgetRepoProvider)
          .setBudgetActive(status.budget.id, !status.budget.isActive);
      if (!mounted) return;
      await _loadStatuses();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _deleteBudget(BudgetStatus status) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(
      context,
      message: '${status.budget.name}\n${l10n.tr('confirmDeleteMessage')}',
    );
    if (!confirmed || !mounted) return;
    try {
      await ref.read(budgetRepoProvider).deleteBudget(status.budget.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
      await _loadStatuses();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  String _monthLabel(int year, int month, AppLocalizations l10n) {
    const arMonths = [
      'يناير',
      'فبراير',
      'مارس',
      'أبريل',
      'مايو',
      'يونيو',
      'يوليو',
      'أغسطس',
      'سبتمبر',
      'أكتوبر',
      'نوفمبر',
      'ديسمبر',
    ];
    const trMonths = [
      'Ocak',
      'Şubat',
      'Mart',
      'Nisan',
      'Mayıs',
      'Haziran',
      'Temmuz',
      'Ağustos',
      'Eylül',
      'Ekim',
      'Kasım',
      'Aralık',
    ];
    final names = l10n.isTurkish ? trMonths : arMonths;
    return '${names[month - 1]} $year';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    ref.listen(budgetsProvider, (_, _) => _loadStatuses());
    ref.listen(activityFeedProvider, (_, _) => _loadStatuses());

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('budgetsTitle'))),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'fab_budgets_add',
        onPressed: () => _openBudgetForm(),
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('addBudget')),
      ),
      body: RefreshIndicator(
        onRefresh: _loadStatuses,
        child: ListView(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 96),
          children: [
            _MonthSwitcherCard(
              label: _monthLabel(_year, _month, l10n),
              onPrevious: () => _shiftMonth(-1),
              onNext: () => _shiftMonth(1),
            ),
            const SizedBox(height: 12),
            _AccountingInfoBanner(text: l10n.tr('budgetAccountingNote')),
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  ChoiceChip(
                    label: Text(l10n.tr('all')),
                    selected: _currencyFilter == null,
                    onSelected: (_) {
                      setState(() => _currencyFilter = null);
                      _loadStatuses();
                    },
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('TRY'),
                    selected: _currencyFilter == CurrencyCode.tryCurrency,
                    onSelected: (_) {
                      setState(
                        () => _currencyFilter = CurrencyCode.tryCurrency,
                      );
                      _loadStatuses();
                    },
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('USD'),
                    selected: _currencyFilter == CurrencyCode.usd,
                    onSelected: (_) {
                      setState(() => _currencyFilter = CurrencyCode.usd);
                      _loadStatuses();
                    },
                  ),
                  const SizedBox(width: 12),
                  FilterChip(
                    label: Text(l10n.tr('inactive')),
                    selected: _showInactive,
                    onSelected: (selected) {
                      setState(() => _showInactive = selected);
                      _loadStatuses();
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (_isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        color: theme.colorScheme.error,
                        size: 36,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${l10n.tr('error')}: $_error',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _loadStatuses,
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(l10n.tr('reset')),
                      ),
                    ],
                  ),
                ),
              )
            else if (_statuses.isEmpty)
              EmptyStateView(
                icon: Icons.pie_chart_outline_rounded,
                title: l10n.tr('noBudgetsYet'),
                subtitle: l10n.tr('budgetsSubtitle'),
                actionLabel: l10n.tr('addBudget'),
                onAction: () => _openBudgetForm(),
              )
            else
              ..._statuses.map(
                (status) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _BudgetStatusCard(
                    status: status,
                    onEdit: () => _openBudgetForm(existing: status.budget),
                    onToggleActive: () => _toggleActive(status),
                    onDelete: () => _deleteBudget(status),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _MonthSwitcherCard extends StatelessWidget {
  const _MonthSwitcherCard({
    required this.label,
    required this.onPrevious,
    required this.onNext,
  });

  final String label;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left_rounded),
              onPressed: onPrevious,
            ),
            Expanded(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right_rounded),
              onPressed: onNext,
            ),
          ],
        ),
      ),
    );
  }
}

class _AccountingInfoBanner extends StatelessWidget {
  const _AccountingInfoBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.42),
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
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BudgetStatusCard extends StatelessWidget {
  const _BudgetStatusCard({
    required this.status,
    required this.onEdit,
    required this.onToggleActive,
    required this.onDelete,
  });

  final BudgetStatus status;
  final VoidCallback onEdit;
  final VoidCallback onToggleActive;
  final VoidCallback onDelete;

  String _formatTimestamp(DateTime dt) {
    final y = dt.year.toString();
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final h = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $h:$min';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;

    final progressColor = status.isExceeded
        ? WhatMashColors.expenseFor(brightness)
        : status.isWarning
        ? WhatMashColors.debtFor(brightness)
        : theme.colorScheme.primary;

    final categoryLabel = status.category != null
        ? localizedCategoryName(status.category!, l10n)
        : l10n.tr('allCategories');
    final accountLabel = status.account != null
        ? status.account!.name
        : l10n.tr('allAccounts');

    final percent = (status.utilizationRatio * 100).clamp(0, 999).round();
    final clampedBar = status.utilizationRatio.clamp(0.0, 1.0);
    final deltaColor = status.deltaFromPreviousMinor > 0
        ? WhatMashColors.expenseFor(brightness)
        : status.deltaFromPreviousMinor < 0
        ? WhatMashColors.incomeFor(brightness)
        : theme.colorScheme.onSurfaceVariant;

    return Opacity(
      opacity: status.budget.isActive ? 1.0 : 0.65,
      child: Card(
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
                      color: progressColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      status.category != null
                          ? iconFromName(status.category!.iconName)
                          : Icons.pie_chart_rounded,
                      color: progressColor,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          status.budget.name,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$categoryLabel · $accountLabel',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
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
                      status.currency.code,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (action) {
                      switch (action) {
                        case 'edit':
                          onEdit();
                        case 'toggle':
                          onToggleActive();
                        case 'delete':
                          onDelete();
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'edit',
                        child: Row(
                          children: [
                            const Icon(Icons.edit_outlined, size: 18),
                            const SizedBox(width: 8),
                            Text(l10n.tr('edit')),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'toggle',
                        child: Row(
                          children: [
                            Icon(
                              status.budget.isActive
                                  ? Icons.pause_circle_outline_rounded
                                  : Icons.play_circle_outline_rounded,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.tr(
                                status.budget.isActive
                                    ? 'deactivate'
                                    : 'activate',
                              ),
                            ),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                              color: WhatMashColors.expenseFor(brightness),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.tr('delete'),
                              style: TextStyle(
                                color: WhatMashColors.expenseFor(brightness),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (!status.budget.isActive ||
                  status.isCategoryArchived ||
                  status.isExceeded ||
                  status.isWarning ||
                  status.rolloverMinor > 0) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (!status.budget.isActive)
                      _StatusChip(
                        label: l10n.tr('inactive'),
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    if (status.isCategoryArchived)
                      _StatusChip(
                        label: l10n.tr('budgetCategoryArchived'),
                        color: WhatMashColors.debtFor(brightness),
                      ),
                    if (status.isExceeded)
                      _StatusChip(
                        label: l10n.tr('budgetExceededBadge'),
                        color: WhatMashColors.expenseFor(brightness),
                      )
                    else if (status.isWarning)
                      _StatusChip(
                        label: l10n.tr('budgetWarningBadge'),
                        color: WhatMashColors.debtFor(brightness),
                      ),
                    if (status.rolloverMinor > 0)
                      _StatusChip(
                        label:
                            '${l10n.tr('budgetRollover')}: +${MoneyFormatter.format(status.rolloverMinor, status.currency)}',
                        color: WhatMashColors.incomeFor(brightness),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: clampedBar,
                  minHeight: 8,
                  color: progressColor,
                  backgroundColor: progressColor.withValues(alpha: 0.14),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _MetricColumn(
                      label: l10n.tr('budgetSpent'),
                      amountMinor: status.spentMinor,
                      currency: status.currency,
                      color: progressColor,
                    ),
                  ),
                  Expanded(
                    child: _MetricColumn(
                      label: l10n.tr('budgetRemaining'),
                      amountMinor: status.remainingMinor,
                      currency: status.currency,
                      color: status.remainingMinor < 0
                          ? WhatMashColors.expenseFor(brightness)
                          : theme.colorScheme.onSurface,
                    ),
                  ),
                  Expanded(
                    child: _MetricColumn(
                      label: l10n.tr('budgetEffectiveLimit'),
                      amountMinor: status.effectiveLimitMinor,
                      currency: status.currency,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Divider(height: 1),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Text(
                          '${l10n.tr('budgetVsLastMonth')}: ',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Flexible(
                          child: MoneyText(
                            amountMinor: status.deltaFromPreviousMinor,
                            currency: status.currency,
                            showSign: true,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: deltaColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '$percent%',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: progressColor,
                    ),
                  ),
                ],
              ),
              if (status.alert80SentAt != null ||
                  status.alert100SentAt != null) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    if (status.alert80SentAt != null)
                      Text(
                        '${status.budget.warningThresholdPercent}% • ${_formatTimestamp(status.alert80SentAt!)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: WhatMashColors.debtFor(brightness),
                        ),
                      ),
                    if (status.alert100SentAt != null)
                      Text(
                        '100% • ${_formatTimestamp(status.alert100SentAt!)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: WhatMashColors.expenseFor(brightness),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MetricColumn extends StatelessWidget {
  const _MetricColumn({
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

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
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

class _BudgetFormSheet extends ConsumerStatefulWidget {
  const _BudgetFormSheet({this.existing});

  final Budget? existing;

  @override
  ConsumerState<_BudgetFormSheet> createState() => _BudgetFormSheetState();
}

class _BudgetFormSheetState extends ConsumerState<_BudgetFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _limitController;
  late final TextEditingController _notesController;

  late CurrencyCode _currency;
  int? _categoryId;
  int? _accountId;
  late int _warningThreshold;
  late bool _rolloverEnabled;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final b = widget.existing;
    _nameController = TextEditingController(text: b?.name ?? '');
    _limitController = TextEditingController(
      text: b != null ? MoneyFormatter.formatForInput(b.limitMinor) : '',
    );
    _notesController = TextEditingController(text: b?.notes ?? '');
    _currency = b != null
        ? CurrencyCode.fromCode(b.currency)
        : CurrencyCode.tryCurrency;
    _categoryId = b?.categoryId;
    _accountId = b?.accountId;
    _warningThreshold = (b?.warningThresholdPercent ?? 80).clamp(50, 100);
    _rolloverEnabled = b?.rolloverEnabled ?? false;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _limitController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false) || _isSaving) return;
    final l10n = AppLocalizations.of(context);
    final limitMinor = MoneyFormatter.parseToMinor(_limitController.text);
    if (limitMinor == null || limitMinor <= 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('invalidAmount'))));
      return;
    }

    setState(() => _isSaving = true);
    try {
      final repo = ref.read(budgetRepoProvider);
      final existing = widget.existing;
      if (existing == null) {
        await repo.createBudget(
          name: _nameController.text.trim(),
          categoryId: _categoryId,
          accountId: _accountId,
          currency: _currency,
          limitMinor: limitMinor,
          warningThresholdPercent: _warningThreshold,
          rolloverEnabled: _rolloverEnabled,
          notes: _notesController.text,
        );
      } else {
        await repo.updateBudget(
          id: existing.id,
          name: _nameController.text.trim(),
          categoryId: _categoryId,
          clearCategoryId: _categoryId == null,
          accountId: _accountId,
          clearAccountId: _accountId == null,
          currency: _currency,
          limitMinor: limitMinor,
          warningThresholdPercent: _warningThreshold,
          rolloverEnabled: _rolloverEnabled,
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
    final categories =
        ref.watch(expenseCategoriesProvider).valueOrNull ?? const <Category>[];
    final allAccounts =
        ref.watch(accountsWithBalancesProvider).valueOrNull ??
        const <AccountWithBalance>[];
    final matchingAccounts = allAccounts
        .where((a) => a.account.currency == _currency.code)
        .toList();

    final validCategoryId = categories.any((c) => c.id == _categoryId)
        ? _categoryId
        : null;
    final validAccountId =
        matchingAccounts.any((a) => a.account.id == _accountId)
        ? _accountId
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
                l10n.tr(widget.existing == null ? 'addBudget' : 'editBudget'),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _nameController,
                decoration: InputDecoration(labelText: l10n.tr('budgetName')),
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
                          a.account.id == _accountId &&
                          a.account.currency == _currency.code,
                    )) {
                      _accountId = null;
                    }
                  });
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _limitController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: l10n.tr('budgetLimit'),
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
              DropdownButtonFormField<int?>(
                isExpanded: true,
                initialValue: validCategoryId,
                decoration: InputDecoration(
                  labelText: '${l10n.tr('category')} (${l10n.tr('optional')})',
                ),
                items: [
                  DropdownMenuItem<int?>(
                    value: null,
                    child: Text(l10n.tr('allCategories')),
                  ),
                  ...categories.map(
                    (c) => DropdownMenuItem<int?>(
                      value: c.id,
                      child: Text(localizedCategoryName(c, l10n)),
                    ),
                  ),
                ],
                onChanged: (val) => setState(() => _categoryId = val),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int?>(
                isExpanded: true,
                initialValue: validAccountId,
                decoration: InputDecoration(
                  labelText: '${l10n.tr('account')} (${l10n.tr('optional')})',
                ),
                items: [
                  DropdownMenuItem<int?>(
                    value: null,
                    child: Text(l10n.tr('allAccounts')),
                  ),
                  ...matchingAccounts.map(
                    (a) => DropdownMenuItem<int?>(
                      value: a.account.id,
                      child: Text('${a.bank.name} · ${a.account.name}'),
                    ),
                  ),
                ],
                onChanged: (val) => setState(() => _accountId = val),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.tr('warningThreshold'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '$_warningThreshold%',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
              Slider(
                min: 50,
                max: 100,
                divisions: 10,
                value: _warningThreshold.toDouble(),
                label: '$_warningThreshold%',
                onChanged: (val) {
                  setState(() => _warningThreshold = val.round());
                },
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('rolloverEnabled')),
                value: _rolloverEnabled,
                onChanged: (val) => setState(() => _rolloverEnabled = val),
              ),
              const SizedBox(height: 8),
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
