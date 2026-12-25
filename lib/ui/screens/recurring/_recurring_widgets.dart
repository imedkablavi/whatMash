import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../data/repositories/recurring_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

String formatRecurringDate(DateTime date) =>
    intl.DateFormat('dd/MM/yyyy').format(date);

String localizedFrequency(
  String frequency,
  int? customIntervalDays,
  AppLocalizations l10n,
) {
  return switch (frequency) {
    'weekly' => l10n.tr('freqWeekly'),
    'biweekly' => l10n.tr('freqBiweekly'),
    'monthly' => l10n.tr('freqMonthly'),
    'quarterly' => l10n.tr('freqQuarterly'),
    'semiannual' => l10n.tr('freqSemiannual'),
    'annual' => l10n.tr('freqAnnual'),
    'custom' =>
      customIntervalDays != null && customIntervalDays > 0
          ? '${l10n.tr('freqCustom')} ($customIntervalDays)'
          : l10n.tr('freqCustom'),
    _ => frequency,
  };
}

String localizedRuleStatus(String status, AppLocalizations l10n) {
  return switch (status) {
    'active' => l10n.tr('ruleStatusActive'),
    'paused' => l10n.tr('ruleStatusPaused'),
    'stopped' => l10n.tr('ruleStatusStopped'),
    _ => status,
  };
}

Color ruleStatusColor(String status, Brightness brightness) {
  return switch (status) {
    'active' => WhatMashColors.incomeFor(brightness),
    'paused' => WhatMashColors.debtFor(brightness),
    _ =>
      brightness == Brightness.dark
          ? const Color(0xFF94A3B8)
          : const Color(0xFF64748B),
  };
}

String localizedOccurrenceStatus(String status, AppLocalizations l10n) {
  return switch (status) {
    'pending' => l10n.tr('occPending'),
    'confirmed' => l10n.tr('occConfirmed'),
    'auto_posted' => l10n.tr('scheduledAutoEntryBadge'),
    'skipped' => l10n.tr('occSkipped'),
    _ => status,
  };
}

Color occurrenceStatusColor(String status, Brightness brightness) {
  return switch (status) {
    'pending' => WhatMashColors.debtFor(brightness),
    'confirmed' => WhatMashColors.incomeFor(brightness),
    'auto_posted' => WhatMashColors.transferFor(brightness),
    _ =>
      brightness == Brightness.dark
          ? const Color(0xFF94A3B8)
          : const Color(0xFF64748B),
  };
}

String localizedPeriodLabel(
  DashboardFilterState filter,
  AppLocalizations l10n,
) {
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

class StatusBadgeChip extends StatelessWidget {
  const StatusBadgeChip({
    super.key,
    required this.label,
    required this.color,
    this.icon,
  });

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
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class RecurringPeriodStrip extends StatelessWidget {
  const RecurringPeriodStrip({
    super.key,
    required this.selected,
    required this.onSelected,
  });

  final DashboardPeriod selected;
  final ValueChanged<DashboardPeriod> onSelected;

  static const List<DashboardPeriod> _periods = [
    DashboardPeriod.daily,
    DashboardPeriod.weekly,
    DashboardPeriod.monthly,
    DashboardPeriod.previousMonth,
    DashboardPeriod.yearly,
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _periods.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final p = _periods[index];
          final label = switch (p) {
            DashboardPeriod.daily => l10n.tr('periodDaily'),
            DashboardPeriod.weekly => l10n.tr('periodWeekly'),
            DashboardPeriod.monthly => l10n.tr('periodMonthly'),
            DashboardPeriod.previousMonth => l10n.tr('periodPreviousMonth'),
            DashboardPeriod.yearly => l10n.tr('periodYearly'),
            DashboardPeriod.custom => l10n.tr('periodCustom'),
          };
          return ChoiceChip(
            label: Text(label),
            selected: selected == p,
            onSelected: (_) => onSelected(p),
          );
        },
      ),
    );
  }
}

class RecurringRuleCard extends StatelessWidget {
  const RecurringRuleCard({super.key, required this.rule, required this.onTap});

  final RecurringRuleWithMeta rule;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final isIncome = rule.kind == 'income';
    final accent = isIncome
        ? WhatMashColors.incomeFor(b)
        : WhatMashColors.expenseFor(b);
    final statusCol = ruleStatusColor(rule.status, b);
    final isAuto = rule.recordingMode == 'automatic';
    final modeColor = isAuto
        ? WhatMashColors.transferFor(b)
        : theme.colorScheme.primary;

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
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 20,
                    backgroundColor: accent.withValues(alpha: 0.14),
                    child: Icon(
                      rule.category != null
                          ? iconFromName(rule.category!.iconName)
                          : (isIncome
                                ? Icons.repeat_rounded
                                : Icons.event_repeat_rounded),
                      color: accent,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          rule.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (rule.account != null) rule.account!.name,
                            if (rule.category != null)
                              localizedCategoryName(rule.category!, l10n),
                          ].join(' • '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  MoneyText(
                    amountMinor: rule.amountMinor,
                    currency: rule.currency,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: accent,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  StatusBadgeChip(
                    label: localizedFrequency(
                      rule.frequency,
                      rule.customIntervalDays,
                      l10n,
                    ),
                    color: theme.colorScheme.secondary,
                    icon: Icons.repeat_rounded,
                  ),
                  StatusBadgeChip(
                    label: isAuto
                        ? l10n.tr('modeAutomatic')
                        : l10n.tr('modeConfirmation'),
                    color: modeColor,
                    icon: isAuto
                        ? Icons.schedule_send_rounded
                        : Icons.fact_check_outlined,
                  ),
                  StatusBadgeChip(
                    label: localizedRuleStatus(rule.status, l10n),
                    color: statusCol,
                  ),
                ],
              ),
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
                      '${l10n.tr('nextScheduledDate')}: ${formatRecurringDate(rule.nextScheduledDate)}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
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

class PendingOccurrenceTile extends StatelessWidget {
  const PendingOccurrenceTile({
    super.key,
    required this.occurrence,
    required this.ruleName,
    required this.accountName,
    required this.onConfirm,
    required this.onSkip,
  });

  final RecurringOccurrence occurrence;
  final String ruleName;
  final String? accountName;
  final VoidCallback onConfirm;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final isIncome = occurrence.ruleKind == 'income';
    final accent = isIncome
        ? WhatMashColors.incomeFor(b)
        : WhatMashColors.expenseFor(b);
    final warnColor = WhatMashColors.debtFor(b);
    final curr = CurrencyCode.fromCode(occurrence.currency);

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: warnColor.withValues(alpha: 0.14),
                  child: Icon(
                    Icons.pending_actions_rounded,
                    color: warnColor,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ruleName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        [
                          formatRecurringDate(occurrence.scheduledDate),
                          ?accountName,
                        ].join(' • '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                MoneyText(
                  amountMinor: occurrence.amountMinor,
                  currency: curr,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: accent,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      minimumSize: const Size.fromHeight(40),
                    ),
                    onPressed: onConfirm,
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(
                      isIncome
                          ? l10n.tr('confirmReceipt')
                          : l10n.tr('confirmPayment'),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                  ),
                  onPressed: onSkip,
                  child: Text(l10n.tr('skipOccurrence')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class RecurringHistoryTile extends StatelessWidget {
  const RecurringHistoryTile({
    super.key,
    required this.tx,
    required this.accountName,
    required this.category,
  });

  final Transaction tx;
  final String? accountName;
  final Category? category;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final isIncome = tx.type == 'income';
    final accent = isIncome
        ? WhatMashColors.incomeFor(b)
        : WhatMashColors.expenseFor(b);
    final curr = CurrencyCode.fromCode(tx.currency);

    final (sourceLabel, sourceColor, sourceIcon) = switch (tx.source) {
      'recurring_auto' => (
        l10n.tr('scheduledAutoEntryBadge'),
        WhatMashColors.transferFor(b),
        Icons.schedule_send_rounded,
      ),
      'recurring_confirmed' => (
        l10n.tr('occConfirmed'),
        WhatMashColors.incomeFor(b),
        Icons.repeat_rounded,
      ),
      'subscription_auto' => (
        l10n.tr('scheduledAutoEntryBadge'),
        WhatMashColors.transferFor(b),
        Icons.subscriptions_rounded,
      ),
      'subscription_confirmed' => (
        l10n.tr('indicatorSubscriptions'),
        theme.colorScheme.primary,
        Icons.subscriptions_rounded,
      ),
      _ => (
        isIncome ? l10n.tr('oneTimeIncome') : l10n.tr('oneTimeExpenses'),
        theme.colorScheme.onSurfaceVariant,
        isIncome ? Icons.south_west_rounded : Icons.north_east_rounded,
      ),
    };

    final title = tx.description.isNotEmpty
        ? tx.description
        : (category != null
              ? localizedCategoryName(category!, l10n)
              : (isIncome ? l10n.tr('income') : l10n.tr('expense')));

    return ListTile(
      contentPadding: const EdgeInsetsDirectional.symmetric(
        horizontal: 14,
        vertical: 4,
      ),
      leading: CircleAvatar(
        backgroundColor: accent.withValues(alpha: 0.14),
        child: Icon(
          category != null
              ? iconFromName(category!.iconName)
              : (isIncome
                    ? Icons.south_west_rounded
                    : Icons.north_east_rounded),
          color: accent,
          size: 20,
        ),
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 2),
          Text(
            [?accountName, formatRecurringDate(tx.date)].join(' • '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          StatusBadgeChip(
            label: sourceLabel,
            color: sourceColor,
            icon: sourceIcon,
          ),
        ],
      ),
      trailing: MoneyText(
        amountMinor: isIncome ? tx.amountMinor : -tx.amountMinor,
        currency: curr,
        showSign: true,
        style: TextStyle(fontWeight: FontWeight.w800, color: accent),
      ),
    );
  }
}

Future<bool> showConfirmOccurrenceDialog({
  required BuildContext context,
  required WidgetRef ref,
  required RecurringOccurrence occurrence,
  required String ruleName,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) =>
        _ConfirmOccurrenceDialog(occurrence: occurrence, ruleName: ruleName),
  );
  if (result == true) {
    ref.invalidate(accountsWithBalancesProvider);
    ref.invalidate(activityFeedProvider);
    ref.invalidate(pendingIncomeOccurrencesProvider);
    ref.invalidate(pendingExpenseOccurrencesProvider);
    ref.invalidate(recurringIncomeRulesProvider);
    ref.invalidate(recurringExpenseRulesProvider);
    return true;
  }
  return false;
}

class _ConfirmOccurrenceDialog extends ConsumerStatefulWidget {
  const _ConfirmOccurrenceDialog({
    required this.occurrence,
    required this.ruleName,
  });

  final RecurringOccurrence occurrence;
  final String ruleName;

  @override
  ConsumerState<_ConfirmOccurrenceDialog> createState() =>
      _ConfirmOccurrenceDialogState();
}

class _ConfirmOccurrenceDialogState
    extends ConsumerState<_ConfirmOccurrenceDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountCtrl;
  late DateTime _actualDate;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _amountCtrl = TextEditingController(
      text: MoneyFormatter.formatForInput(widget.occurrence.amountMinor),
    );
    _actualDate = widget.occurrence.scheduledDate;
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _actualDate,
      firstDate: DateTime(2015),
      lastDate: DateTime.now().add(const Duration(days: 365 * 5)),
    );
    if (picked != null && mounted) {
      setState(() => _actualDate = picked);
    }
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context);
    final amountMinor = MoneyFormatter.parseToMinor(_amountCtrl.text);
    if (amountMinor == null || amountMinor <= 0) return;

    setState(() => _saving = true);
    try {
      await ref
          .read(recurringRepoProvider)
          .confirmOccurrence(
            widget.occurrence.id,
            amountMinor: amountMinor,
            actualDate: _actualDate,
          );
      if (!mounted) return;
      Navigator.of(context).pop(true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('occurrenceConfirmed'))));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final isIncome = widget.occurrence.ruleKind == 'income';
    final curr = CurrencyCode.fromCode(widget.occurrence.currency);

    return AlertDialog(
      title: Text(
        isIncome ? l10n.tr('confirmReceipt') : l10n.tr('confirmPayment'),
      ),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.ruleName,
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _amountCtrl,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: '${l10n.tr('amount')} (${curr.code})',
                prefixText: '${curr.symbol} ',
              ),
              validator: (v) {
                final minor = MoneyFormatter.parseToMinor(v ?? '');
                if (minor == null || minor <= 0) {
                  return l10n.tr('invalidAmount');
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            InkWell(
              onTap: _pickDate,
              borderRadius: BorderRadius.circular(14),
              child: InputDecorator(
                decoration: InputDecoration(
                  labelText: l10n.tr('date'),
                  suffixIcon: const Icon(
                    Icons.calendar_today_rounded,
                    size: 18,
                  ),
                ),
                child: Text(formatRecurringDate(_actualDate)),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: Text(l10n.tr('cancel')),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.tr('confirm')),
        ),
      ],
    );
  }
}

Future<bool> skipOccurrenceWithFeedback({
  required BuildContext context,
  required WidgetRef ref,
  required RecurringOccurrence occurrence,
}) async {
  final l10n = AppLocalizations.of(context);
  try {
    await ref.read(recurringRepoProvider).skipOccurrence(occurrence.id);
    ref.invalidate(pendingIncomeOccurrencesProvider);
    ref.invalidate(pendingExpenseOccurrencesProvider);
    ref.invalidate(recurringIncomeRulesProvider);
    ref.invalidate(recurringExpenseRulesProvider);
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('occurrenceSkipped'))));
    }
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.toString())));
    }
    return false;
  }
}

class RecurringRuleFormView extends ConsumerStatefulWidget {
  const RecurringRuleFormView({super.key, required this.kind, this.ruleId});

  /// Either `'income'` or `'expense'`.
  final String kind;
  final int? ruleId;

  @override
  ConsumerState<RecurringRuleFormView> createState() =>
      _RecurringRuleFormViewState();
}

class _RecurringRuleFormViewState extends ConsumerState<RecurringRuleFormView> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _amountCtrl = TextEditingController();
  final _customDaysCtrl = TextEditingController(text: '30');
  final _reminderDaysCtrl = TextEditingController(text: '1');
  final _notesCtrl = TextEditingController();

  String _frequency = 'monthly';
  String _recordingMode = 'confirmation';
  DateTime _startDate = DateTime.now();
  int? _accountId;
  int? _categoryId;

  bool _loading = true;
  bool _saving = false;
  List<AccountWithBalance> _accounts = const [];
  List<Category> _categories = const [];

  bool get _isIncome => widget.kind == 'income';
  bool get _isEditing => widget.ruleId != null;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _amountCtrl.dispose();
    _customDaysCtrl.dispose();
    _reminderDaysCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final bankRepo = ref.read(bankAccountRepoProvider);
    final catRepo = ref.read(categoryRepoProvider);
    final recRepo = ref.read(recurringRepoProvider);

    final accounts = await bankRepo.getAccountsWithBalances();
    final categories = await catRepo.getCategories(
      kind: widget.kind,
      includeArchived: false,
    );

    if (_isEditing) {
      final existing = _isIncome
          ? await recRepo.getIncomeRuleById(widget.ruleId!)
          : await recRepo.getExpenseRuleById(widget.ruleId!);
      if (existing != null) {
        _nameCtrl.text = existing.name;
        _amountCtrl.text = MoneyFormatter.formatForInput(existing.amountMinor);
        _frequency = existing.frequency;
        _customDaysCtrl.text = '${existing.customIntervalDays ?? 30}';
        _reminderDaysCtrl.text = '${existing.reminderDaysBefore}';
        _notesCtrl.text = existing.notes ?? '';
        _recordingMode = existing.recordingMode;
        _startDate = existing.startDate;
        _accountId = existing.accountId;
        _categoryId = existing.categoryId;
      }
    } else {
      final firstActive = accounts
          .where((a) => a.account.isActive && a.bank.isActive)
          .firstOrNull;
      _accountId =
          firstActive?.account.id ??
          (accounts.isNotEmpty ? accounts.first.account.id : null);
    }

    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _categories = categories;
      _loading = false;
    });
  }

  AccountWithBalance? get _selectedAccount =>
      _accounts.where((a) => a.account.id == _accountId).firstOrNull;

  Future<void> _pickStartDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate,
      firstDate: DateTime(2015),
      lastDate: DateTime.now().add(const Duration(days: 365 * 10)),
    );
    if (picked != null && mounted) {
      setState(() => _startDate = picked);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context);
    final selectedAcc = _selectedAccount;
    if (selectedAcc == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('noAccountsYet'))));
      return;
    }
    final amountMinor = MoneyFormatter.parseToMinor(_amountCtrl.text);
    if (amountMinor == null || amountMinor <= 0) return;

    final customDays = _frequency == 'custom'
        ? int.tryParse(_customDaysCtrl.text.trim())
        : null;
    final reminderDays = int.tryParse(_reminderDaysCtrl.text.trim()) ?? 1;

    setState(() => _saving = true);
    try {
      final recRepo = ref.read(recurringRepoProvider);
      if (_isEditing) {
        if (_isIncome) {
          await recRepo.updateIncomeRule(
            id: widget.ruleId!,
            name: _nameCtrl.text,
            amountMinor: amountMinor,
            currency: selectedAcc.currency,
            frequency: _frequency,
            customIntervalDays: customDays,
            accountId: selectedAcc.account.id,
            categoryId: _categoryId,
            clearCategory: _categoryId == null,
            recordingMode: _recordingMode,
            startDate: _startDate,
            reminderDaysBefore: reminderDays,
            notes: _notesCtrl.text,
            clearNotes: _notesCtrl.text.trim().isEmpty,
          );
        } else {
          await recRepo.updateExpenseRule(
            id: widget.ruleId!,
            name: _nameCtrl.text,
            amountMinor: amountMinor,
            currency: selectedAcc.currency,
            frequency: _frequency,
            customIntervalDays: customDays,
            accountId: selectedAcc.account.id,
            categoryId: _categoryId,
            clearCategory: _categoryId == null,
            recordingMode: _recordingMode,
            startDate: _startDate,
            reminderDaysBefore: reminderDays,
            notes: _notesCtrl.text,
            clearNotes: _notesCtrl.text.trim().isEmpty,
          );
        }
      } else {
        if (_isIncome) {
          await recRepo.createIncomeRule(
            name: _nameCtrl.text,
            amountMinor: amountMinor,
            currency: selectedAcc.currency,
            frequency: _frequency,
            customIntervalDays: customDays,
            accountId: selectedAcc.account.id,
            categoryId: _categoryId,
            recordingMode: _recordingMode,
            startDate: _startDate,
            reminderDaysBefore: reminderDays,
            notes: _notesCtrl.text,
          );
        } else {
          await recRepo.createExpenseRule(
            name: _nameCtrl.text,
            amountMinor: amountMinor,
            currency: selectedAcc.currency,
            frequency: _frequency,
            customIntervalDays: customDays,
            accountId: selectedAcc.account.id,
            categoryId: _categoryId,
            recordingMode: _recordingMode,
            startDate: _startDate,
            reminderDaysBefore: reminderDays,
            notes: _notesCtrl.text,
          );
        }
      }
      ref.invalidate(recurringIncomeRulesProvider);
      ref.invalidate(recurringExpenseRulesProvider);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on CurrencyMismatchException {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('currencyMismatch'))));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(context);
    if (!confirmed || !mounted) return;

    setState(() => _saving = true);
    try {
      final recRepo = ref.read(recurringRepoProvider);
      if (_isIncome) {
        await recRepo.deleteIncomeRule(widget.ruleId!);
      } else {
        await recRepo.deleteExpenseRule(widget.ruleId!);
      }
      ref.invalidate(recurringIncomeRulesProvider);
      ref.invalidate(recurringExpenseRulesProvider);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on ProtectedEntityException {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('protectedEntityDelete'))));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final title = _isEditing
        ? (_isIncome
              ? l10n.tr('editRecurringIncome')
              : l10n.tr('editRecurringExpense'))
        : (_isIncome
              ? l10n.tr('addRecurringIncome')
              : l10n.tr('addRecurringExpense'));
    final selectedAcc = _selectedAccount;
    final modeHintColor = _recordingMode == 'automatic'
        ? WhatMashColors.transferFor(b)
        : theme.colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          if (_isEditing)
            IconButton(
              tooltip: l10n.tr('delete'),
              icon: Icon(
                Icons.delete_outline_rounded,
                color: WhatMashColors.expenseFor(b),
              ),
              onPressed: _saving ? null : _delete,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _accounts.isEmpty
          ? EmptyStateView(
              icon: Icons.account_balance_outlined,
              title: l10n.tr('noAccountsYet'),
            )
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 32),
                children: [
                  TextFormField(
                    controller: _nameCtrl,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: l10n.tr('ruleName'),
                      prefixIcon: const Icon(Icons.label_outline_rounded),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? l10n.tr('requiredField')
                        : null,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _amountCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: selectedAcc != null
                          ? '${l10n.tr('amount')} (${selectedAcc.currency.code})'
                          : l10n.tr('amount'),
                      prefixText: selectedAcc != null
                          ? '${selectedAcc.currency.symbol} '
                          : null,
                      helperText: selectedAcc != null
                          ? '${l10n.tr('currency')}: ${selectedAcc.currency.code}'
                          : null,
                    ),
                    validator: (v) {
                      final minor = MoneyFormatter.parseToMinor(v ?? '');
                      if (minor == null || minor <= 0) {
                        return l10n.tr('invalidAmount');
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<int>(
                    key: ValueKey('rec_acc_$_accountId'),
                    initialValue:
                        _accounts.any((a) => a.account.id == _accountId)
                        ? _accountId
                        : null,
                    decoration: InputDecoration(
                      labelText: l10n.tr('account'),
                      prefixIcon: const Icon(Icons.account_balance_outlined),
                    ),
                    items: [
                      for (final a in _accounts)
                        DropdownMenuItem<int>(
                          value: a.account.id,
                          child: Text(
                            '${a.bank.name} • ${a.account.name} (${a.account.currency})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() => _accountId = v),
                    validator: (v) =>
                        v == null ? l10n.tr('requiredField') : null,
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<int?>(
                    key: ValueKey('rec_cat_$_categoryId'),
                    initialValue: _categories.any((c) => c.id == _categoryId)
                        ? _categoryId
                        : null,
                    decoration: InputDecoration(
                      labelText:
                          '${l10n.tr('category')} (${l10n.tr('optional')})',
                      prefixIcon: const Icon(Icons.category_outlined),
                    ),
                    items: [
                      DropdownMenuItem<int?>(
                        value: null,
                        child: Text(l10n.tr('none')),
                      ),
                      for (final c in _categories)
                        DropdownMenuItem<int?>(
                          value: c.id,
                          child: Text(localizedCategoryName(c, l10n)),
                        ),
                    ],
                    onChanged: (v) => setState(() => _categoryId = v),
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<String>(
                    key: ValueKey('rec_freq_$_frequency'),
                    initialValue: _frequency,
                    decoration: InputDecoration(
                      labelText: l10n.tr('frequency'),
                      prefixIcon: const Icon(Icons.repeat_rounded),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: 'weekly',
                        child: Text(l10n.tr('freqWeekly')),
                      ),
                      DropdownMenuItem(
                        value: 'biweekly',
                        child: Text(l10n.tr('freqBiweekly')),
                      ),
                      DropdownMenuItem(
                        value: 'monthly',
                        child: Text(l10n.tr('freqMonthly')),
                      ),
                      DropdownMenuItem(
                        value: 'custom',
                        child: Text(l10n.tr('freqCustom')),
                      ),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _frequency = v);
                    },
                  ),
                  if (_frequency == 'custom') ...[
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _customDaysCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: l10n.tr('customIntervalDays'),
                        prefixIcon: const Icon(Icons.timelapse_rounded),
                      ),
                      validator: (v) {
                        if (_frequency != 'custom') return null;
                        final days = int.tryParse((v ?? '').trim());
                        if (days == null || days <= 0) {
                          return l10n.tr('invalidNumber');
                        }
                        return null;
                      },
                    ),
                  ],
                  const SizedBox(height: 14),
                  InkWell(
                    onTap: _pickStartDate,
                    borderRadius: BorderRadius.circular(14),
                    child: InputDecorator(
                      decoration: InputDecoration(
                        labelText: l10n.tr('startDate'),
                        prefixIcon: const Icon(Icons.calendar_today_rounded),
                      ),
                      child: Text(formatRecurringDate(_startDate)),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    l10n.tr('recordingMode'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: 'confirmation',
                        icon: const Icon(Icons.fact_check_outlined, size: 18),
                        label: Text(
                          l10n.tr('modeConfirmation'),
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      ButtonSegment(
                        value: 'automatic',
                        icon: const Icon(Icons.schedule_send_rounded, size: 18),
                        label: Text(
                          l10n.tr('modeAutomatic'),
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                    selected: {_recordingMode},
                    onSelectionChanged: (s) =>
                        setState(() => _recordingMode = s.first),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsetsDirectional.all(12),
                    decoration: BoxDecoration(
                      color: modeHintColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: modeHintColor.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          _recordingMode == 'automatic'
                              ? Icons.info_outline_rounded
                              : Icons.verified_user_outlined,
                          size: 18,
                          color: modeHintColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _recordingMode == 'automatic'
                                ? l10n.tr('modeAutomaticHint')
                                : l10n.tr('modeConfirmationHint'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurface,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _reminderDaysCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: l10n.tr('reminderDaysBefore'),
                      prefixIcon: const Icon(
                        Icons.notifications_active_outlined,
                      ),
                    ),
                    validator: (v) {
                      final days = int.tryParse((v ?? '').trim());
                      if (days == null || days < 0) {
                        return l10n.tr('invalidNumber');
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _notesCtrl,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.save_rounded),
                    label: Text(l10n.tr('save')),
                  ),
                ],
              ),
            ),
    );
  }
}

class RecurringRuleDetailView extends ConsumerStatefulWidget {
  const RecurringRuleDetailView({
    super.key,
    required this.kind,
    required this.ruleId,
    required this.onEdit,
  });

  final String kind;
  final int ruleId;
  final VoidCallback onEdit;

  @override
  ConsumerState<RecurringRuleDetailView> createState() =>
      _RecurringRuleDetailViewState();
}

class _RecurringRuleDetailViewState
    extends ConsumerState<RecurringRuleDetailView> {
  bool _updating = false;

  bool get _isIncome => widget.kind == 'income';

  Future<void> _setStatus(String status) async {
    setState(() => _updating = true);
    try {
      final repo = ref.read(recurringRepoProvider);
      if (_isIncome) {
        await repo.setIncomeRuleStatus(widget.ruleId, status);
      } else {
        await repo.setExpenseRuleStatus(widget.ruleId, status);
      }
      ref.invalidate(recurringIncomeRulesProvider);
      ref.invalidate(recurringExpenseRulesProvider);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;

    final rulesAsync = _isIncome
        ? ref.watch(recurringIncomeRulesProvider)
        : ref.watch(recurringExpenseRulesProvider);
    final occsStream = ref.watch(
      _ruleOccurrencesProvider((kind: widget.kind, ruleId: widget.ruleId)),
    );
    final accounts =
        ref.watch(accountsWithBalancesProvider).valueOrNull ??
        const <AccountWithBalance>[];
    final accountMap = {for (final a in accounts) a.account.id: a.account.name};

    final rule = rulesAsync.valueOrNull
        ?.where((r) => r.id == widget.ruleId)
        .firstOrNull;
    final accent = _isIncome
        ? WhatMashColors.incomeFor(b)
        : WhatMashColors.expenseFor(b);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isIncome
              ? l10n.tr('recurringIncomeDetails')
              : l10n.tr('recurringExpenseDetails'),
        ),
        actions: [
          if (rule != null)
            IconButton(
              tooltip: l10n.tr('edit'),
              icon: const Icon(Icons.edit_outlined),
              onPressed: widget.onEdit,
            ),
        ],
      ),
      body: rulesAsync.isLoading && rule == null
          ? const Center(child: CircularProgressIndicator())
          : rule == null
          ? EmptyStateView(
              icon: Icons.event_busy_rounded,
              title: l10n.tr('empty'),
            )
          : ListView(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 32),
              children: [
                _DetailHeroCard(rule: rule, accent: accent),
                const SizedBox(height: 14),
                _StatusActionButtons(
                  status: rule.status,
                  busy: _updating,
                  onPause: () => _setStatus('paused'),
                  onResume: () => _setStatus('active'),
                  onStop: () => _setStatus('stopped'),
                  onEdit: widget.onEdit,
                ),
                const SizedBox(height: 22),
                SectionHeader(title: l10n.tr('occurrenceHistory')),
                const SizedBox(height: 8),
                occsStream.when(
                  loading: () => const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: CircularProgressIndicator(),
                    ),
                  ),
                  error: (e, _) => Card(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.all(16),
                      child: Text(e.toString()),
                    ),
                  ),
                  data: (occs) {
                    if (occs.isEmpty) {
                      return Card(
                        child: Padding(
                          padding: const EdgeInsetsDirectional.all(18),
                          child: Text(
                            l10n.tr('noPendingOccurrences'),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      );
                    }
                    return Column(
                      children: [
                        for (var i = 0; i < occs.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          if (occs[i].status == 'pending')
                            PendingOccurrenceTile(
                              occurrence: occs[i],
                              ruleName: rule.name,
                              accountName: accountMap[occs[i].accountId],
                              onConfirm: () => showConfirmOccurrenceDialog(
                                context: context,
                                ref: ref,
                                occurrence: occs[i],
                                ruleName: rule.name,
                              ),
                              onSkip: () => skipOccurrenceWithFeedback(
                                context: context,
                                ref: ref,
                                occurrence: occs[i],
                              ),
                            )
                          else
                            _ResolvedOccurrenceCard(
                              occurrence: occs[i],
                              accountName: accountMap[occs[i].accountId],
                              accent: accent,
                            ),
                        ],
                      ],
                    );
                  },
                ),
              ],
            ),
    );
  }
}

final _ruleOccurrencesProvider = StreamProvider.autoDispose
    .family<List<RecurringOccurrence>, ({String kind, int ruleId})>(
      (ref, arg) => ref
          .watch(recurringRepoProvider)
          .watchOccurrences(ruleKind: arg.kind, ruleId: arg.ruleId),
    );

class _DetailHeroCard extends StatelessWidget {
  const _DetailHeroCard({required this.rule, required this.accent});

  final RecurringRuleWithMeta rule;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final isAuto = rule.recordingMode == 'automatic';
    final statusCol = ruleStatusColor(rule.status, b);
    final modeColor = isAuto
        ? WhatMashColors.transferFor(b)
        : theme.colorScheme.primary;

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    rule.name,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                StatusBadgeChip(
                  label: localizedRuleStatus(rule.status, l10n),
                  color: statusCol,
                ),
              ],
            ),
            const SizedBox(height: 10),
            MoneyText(
              amountMinor: rule.amountMinor,
              currency: rule.currency,
              showCode: true,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
                color: accent,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                StatusBadgeChip(
                  label: localizedFrequency(
                    rule.frequency,
                    rule.customIntervalDays,
                    l10n,
                  ),
                  color: theme.colorScheme.secondary,
                  icon: Icons.repeat_rounded,
                ),
                StatusBadgeChip(
                  label: isAuto
                      ? l10n.tr('scheduledAutoEntryBadge')
                      : l10n.tr('modeConfirmation'),
                  color: modeColor,
                  icon: isAuto
                      ? Icons.schedule_send_rounded
                      : Icons.fact_check_outlined,
                ),
              ],
            ),
            if (isAuto) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsetsDirectional.all(10),
                decoration: BoxDecoration(
                  color: modeColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 16,
                      color: modeColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.tr('modeAutomaticHint'),
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const Divider(height: 24),
            _DetailInfoRow(
              icon: Icons.account_balance_outlined,
              label: l10n.tr('account'),
              value: rule.account != null
                  ? '${rule.bank?.name ?? ''} • ${rule.account!.name}'
                  : l10n.tr('none'),
            ),
            const SizedBox(height: 8),
            _DetailInfoRow(
              icon: Icons.category_outlined,
              label: l10n.tr('category'),
              value: rule.category != null
                  ? localizedCategoryName(rule.category!, l10n)
                  : l10n.tr('none'),
            ),
            const SizedBox(height: 8),
            _DetailInfoRow(
              icon: Icons.event_rounded,
              label: l10n.tr('nextScheduledDate'),
              value: formatRecurringDate(rule.nextScheduledDate),
            ),
            if (rule.lastGeneratedDate != null) ...[
              const SizedBox(height: 8),
              _DetailInfoRow(
                icon: Icons.history_rounded,
                label: l10n.tr('lastGeneratedDate'),
                value: formatRecurringDate(rule.lastGeneratedDate!),
              ),
            ],
            if (rule.notes != null && rule.notes!.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              _DetailInfoRow(
                icon: Icons.notes_rounded,
                label: l10n.tr('notes'),
                value: rule.notes!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailInfoRow extends StatelessWidget {
  const _DetailInfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Text(
          '$label: ',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

class _StatusActionButtons extends StatelessWidget {
  const _StatusActionButtons({
    required this.status,
    required this.busy,
    required this.onPause,
    required this.onResume,
    required this.onStop,
    required this.onEdit,
  });

  final String status;
  final bool busy;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onStop;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final b = Theme.of(context).brightness;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (status == 'active')
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42)),
            onPressed: busy ? null : onPause,
            icon: const Icon(Icons.pause_rounded, size: 18),
            label: Text(l10n.tr('pauseRule')),
          ),
        if (status != 'active')
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 42)),
            onPressed: busy ? null : onResume,
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: Text(l10n.tr('resumeRule')),
          ),
        if (status != 'stopped')
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 42),
              foregroundColor: WhatMashColors.expenseFor(b),
            ),
            onPressed: busy ? null : onStop,
            icon: const Icon(Icons.stop_circle_outlined, size: 18),
            label: Text(l10n.tr('stopRule')),
          ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42)),
          onPressed: busy ? null : onEdit,
          icon: const Icon(Icons.edit_outlined, size: 18),
          label: Text(l10n.tr('edit')),
        ),
      ],
    );
  }
}

class _ResolvedOccurrenceCard extends StatelessWidget {
  const _ResolvedOccurrenceCard({
    required this.occurrence,
    required this.accountName,
    required this.accent,
  });

  final RecurringOccurrence occurrence;
  final String? accountName;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final statusCol = occurrenceStatusColor(occurrence.status, b);
    final curr = CurrencyCode.fromCode(occurrence.currency);

    return Card(
      child: ListTile(
        contentPadding: const EdgeInsetsDirectional.symmetric(
          horizontal: 14,
          vertical: 6,
        ),
        leading: CircleAvatar(
          backgroundColor: statusCol.withValues(alpha: 0.14),
          child: Icon(
            occurrence.status == 'auto_posted'
                ? Icons.schedule_send_rounded
                : (occurrence.status == 'confirmed'
                      ? Icons.check_circle_outline_rounded
                      : Icons.skip_next_rounded),
            color: statusCol,
            size: 20,
          ),
        ),
        title: Row(
          children: [
            Text(
              formatRecurringDate(occurrence.scheduledDate),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: StatusBadgeChip(
                label: localizedOccurrenceStatus(occurrence.status, l10n),
                color: statusCol,
              ),
            ),
          ],
        ),
        subtitle: accountName != null
            ? Text(
                accountName!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            : null,
        trailing: MoneyText(
          amountMinor: occurrence.amountMinor,
          currency: curr,
          style: TextStyle(
            fontWeight: FontWeight.w800,
            color: occurrence.status == 'skipped'
                ? theme.colorScheme.onSurfaceVariant
                : accent,
          ),
        ),
      ),
    );
  }
}
