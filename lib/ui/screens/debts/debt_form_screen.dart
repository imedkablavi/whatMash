import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/repositories/debt_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class DebtFormScreen extends ConsumerStatefulWidget {
  const DebtFormScreen({
    super.key,
    this.debtId,
    this.initialDirection = 'owed_by_me',
  });

  final int? debtId;
  final String initialDirection;

  @override
  ConsumerState<DebtFormScreen> createState() => _DebtFormScreenState();
}

class _DebtFormScreenState extends ConsumerState<DebtFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _counterpartyController = TextEditingController();
  final _principalController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _notesController = TextEditingController();
  final _installmentCountController = TextEditingController(text: '3');
  final _intervalDaysController = TextEditingController(text: '30');

  late String _direction;
  CurrencyCode _currency = CurrencyCode.tryCurrency;
  DateTime _createdDate = DateTime.now();
  DateTime? _dueDate;
  int? _linkedAccountId;

  bool _enableInstallments = false;
  bool _isMonthlyFrequency = true;
  DateTime _firstInstallmentDate = _addMonthsClamped(DateTime.now(), 1);

  bool _isLoading = false;
  bool _isSaving = false;
  bool get _isEdit => widget.debtId != null;

  @override
  void initState() {
    super.initState();
    _direction = widget.initialDirection == 'owed_to_me'
        ? 'owed_to_me'
        : 'owed_by_me';
    _principalController.addListener(_onPreviewChanged);
    _installmentCountController.addListener(_onPreviewChanged);
    _intervalDaysController.addListener(_onPreviewChanged);
    if (_isEdit) {
      _loadDebt();
    }
  }

  void _onPreviewChanged() {
    if (_enableInstallments && mounted) {
      setState(() {});
    }
  }

  Future<void> _loadDebt() async {
    setState(() => _isLoading = true);
    try {
      final summary = await ref
          .read(debtRepoProvider)
          .getDebtSummary(widget.debtId!);
      if (!mounted) return;
      if (summary == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context).tr('error'))),
        );
        context.pop();
        return;
      }
      final debt = summary.debt;
      setState(() {
        _counterpartyController.text = debt.counterparty;
        _direction = debt.direction;
        _currency = CurrencyCode.fromCode(debt.currency);
        _principalController.text = MoneyFormatter.formatForInput(
          debt.principalMinor,
        );
        _createdDate = debt.createdDate;
        _dueDate = debt.dueDate;
        _linkedAccountId = debt.linkedAccountId;
        _descriptionController.text = debt.description;
        _notesController.text = debt.notes ?? '';
      });
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  void dispose() {
    _principalController.removeListener(_onPreviewChanged);
    _installmentCountController.removeListener(_onPreviewChanged);
    _intervalDaysController.removeListener(_onPreviewChanged);
    _counterpartyController.dispose();
    _principalController.dispose();
    _descriptionController.dispose();
    _notesController.dispose();
    _installmentCountController.dispose();
    _intervalDaysController.dispose();
    super.dispose();
  }

  List<InstallmentInput> _computePreview() {
    final principalMinor = MoneyFormatter.parseToMinor(
      _principalController.text,
    );
    final count = int.tryParse(_installmentCountController.text.trim());
    if (principalMinor == null || principalMinor <= 0) return const [];
    if (count == null || count < 2 || count > 60) return const [];
    if (count > principalMinor) return const [];

    int? intervalDays;
    if (!_isMonthlyFrequency) {
      intervalDays = int.tryParse(_intervalDaysController.text.trim());
      if (intervalDays == null || intervalDays <= 0) return const [];
    }

    final base = principalMinor ~/ count;
    final remainder = principalMinor % count;
    final items = <InstallmentInput>[];
    for (var i = 0; i < count; i++) {
      final isLast = i == count - 1;
      final amount = isLast ? base + remainder : base;
      final due = intervalDays != null
          ? _firstInstallmentDate.add(Duration(days: intervalDays * i))
          : _addMonthsClamped(_firstInstallmentDate, i);
      items.add(
        InstallmentInput(
          installmentNumber: i + 1,
          amountMinor: amount,
          dueDate: due,
        ),
      );
    }
    return items;
  }

  Future<void> _pickDate({
    required DateTime initial,
    required ValueChanged<DateTime> onPicked,
  }) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) {
      onPicked(picked);
    }
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    if (!_formKey.currentState!.validate()) return;

    final repo = ref.read(debtRepoProvider);
    setState(() => _isSaving = true);
    try {
      if (_isEdit) {
        await repo.updateDebt(
          id: widget.debtId!,
          counterparty: _counterpartyController.text.trim(),
          dueDate: _dueDate,
          clearDueDate: _dueDate == null,
          description: _descriptionController.text.trim(),
          linkedAccountId: _linkedAccountId,
          clearLinkedAccount: _linkedAccountId == null,
          notes: _notesController.text.trim(),
          clearNotes: _notesController.text.trim().isEmpty,
        );
      } else {
        final principalMinor = MoneyFormatter.parseToMinor(
          _principalController.text,
        );
        if (principalMinor == null || principalMinor <= 0) {
          throw ValidationException(l10n.tr('invalidAmount'));
        }

        int? installmentCount;
        DateTime? firstInstDate;
        int? intervalDays;
        if (_enableInstallments) {
          final parsedCount = int.tryParse(
            _installmentCountController.text.trim(),
          );
          if (parsedCount == null || parsedCount < 2 || parsedCount > 60) {
            throw ValidationException(l10n.tr('invalidNumber'));
          }
          installmentCount = parsedCount;
          firstInstDate = _firstInstallmentDate;
          if (!_isMonthlyFrequency) {
            final parsedDays = int.tryParse(
              _intervalDaysController.text.trim(),
            );
            if (parsedDays == null || parsedDays <= 0) {
              throw ValidationException(l10n.tr('invalidNumber'));
            }
            intervalDays = parsedDays;
          }
        }

        await repo.createDebt(
          counterparty: _counterpartyController.text.trim(),
          principalMinor: principalMinor,
          currency: _currency,
          direction: _direction,
          createdDate: _createdDate,
          dueDate: _dueDate,
          description: _descriptionController.text.trim(),
          linkedAccountId: _linkedAccountId,
          notes: _notesController.text.trim(),
          installmentCount: installmentCount,
          firstInstallmentDate: firstInstDate,
          intervalDays: intervalDays,
        );
      }

      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
      context.pop(true);
    } on CurrencyMismatchException {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('currencyMismatch'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final accountsAsync = ref.watch(activeAccountsWithBalancesProvider);
    final dateFmt = DateFormat('yyyy-MM-dd');
    final preview = (!_isEdit && _enableInstallments)
        ? _computePreview()
        : const <InstallmentInput>[];

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEdit ? l10n.tr('editDebt') : l10n.tr('addDebt')),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 32),
                children: [
                  // Info banner
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer.withValues(
                        alpha: 0.45,
                      ),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: theme.colorScheme.primary.withValues(
                          alpha: 0.25,
                        ),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          color: theme.colorScheme.primary,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            l10n.tr('debtNoBalanceChangeHint'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurface,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Direction toggle
                  Text(
                    l10n.tr('direction'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'owed_by_me',
                        icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                        label: Text(
                          l10n.tr('debtsOwedByMe'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ButtonSegment(
                        value: 'owed_to_me',
                        icon: const Icon(
                          Icons.arrow_downward_rounded,
                          size: 18,
                        ),
                        label: Text(
                          l10n.tr('moneyOwedToMe'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    selected: {_direction},
                    onSelectionChanged: _isEdit
                        ? null
                        : (selection) {
                            setState(() => _direction = selection.first);
                          },
                  ),
                  const SizedBox(height: 16),

                  // Counterparty
                  TextFormField(
                    controller: _counterpartyController,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: l10n.tr('counterparty'),
                      prefixIcon: const Icon(Icons.person_outline_rounded),
                    ),
                    validator: (val) {
                      if (val == null || val.trim().isEmpty) {
                        return l10n.tr('requiredField');
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 14),

                  // Principal & Currency
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextFormField(
                          controller: _principalController,
                          enabled: !_isEdit,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          textDirection: TextDirection.ltr,
                          decoration: InputDecoration(
                            labelText: l10n.tr('principal'),
                            prefixText: '${_currency.symbol} ',
                          ),
                          validator: (val) {
                            final parsed = MoneyFormatter.parseToMinor(
                              val ?? '',
                            );
                            if (parsed == null || parsed <= 0) {
                              return l10n.tr('invalidAmount');
                            }
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<CurrencyCode>(
                          initialValue: _currency,
                          decoration: InputDecoration(
                            labelText: l10n.tr('currency'),
                          ),
                          items: CurrencyCode.values
                              .map(
                                (c) => DropdownMenuItem(
                                  value: c,
                                  child: Text(c.code),
                                ),
                              )
                              .toList(),
                          onChanged: _isEdit
                              ? null
                              : (value) {
                                  if (value == null) return;
                                  setState(() {
                                    _currency = value;
                                    _linkedAccountId = null;
                                  });
                                },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Dates
                  Row(
                    children: [
                      Expanded(
                        child: _DateFieldTile(
                          label: l10n.tr('createdDate'),
                          value: dateFmt.format(_createdDate),
                          enabled: !_isEdit,
                          onTap: () => _pickDate(
                            initial: _createdDate,
                            onPicked: (d) => setState(() => _createdDate = d),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _DateFieldTile(
                          label:
                              '${l10n.tr('dueDate')} (${l10n.tr('optional')})',
                          value: _dueDate != null
                              ? dateFmt.format(_dueDate!)
                              : l10n.tr('none'),
                          trailing: _dueDate != null
                              ? IconButton(
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 18,
                                  ),
                                  onPressed: () =>
                                      setState(() => _dueDate = null),
                                )
                              : null,
                          onTap: () => _pickDate(
                            initial: _dueDate ?? _createdDate,
                            onPicked: (d) => setState(() => _dueDate = d),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Linked Account filtered to matching currency
                  accountsAsync.when(
                    loading: () => const SizedBox.shrink(),
                    error: (_, _) => const SizedBox.shrink(),
                    data: (accounts) {
                      final matching = accounts
                          .where((a) => a.currency == _currency)
                          .toList();
                      final validSelection =
                          matching.any((a) => a.account.id == _linkedAccountId)
                          ? _linkedAccountId
                          : null;

                      return DropdownButtonFormField<int?>(
                        initialValue: validSelection,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText:
                              '${l10n.tr('linkedAccount')} (${l10n.tr('optional')})',
                          prefixIcon: const Icon(
                            Icons.account_balance_outlined,
                          ),
                        ),
                        items: [
                          DropdownMenuItem<int?>(
                            value: null,
                            child: Text(l10n.tr('none')),
                          ),
                          ...matching.map(
                            (a) => DropdownMenuItem<int?>(
                              value: a.account.id,
                              child: Text(
                                '${a.bank.name} — ${a.account.name} (${a.currency.code})',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                        onChanged: (val) =>
                            setState(() => _linkedAccountId = val),
                      );
                    },
                  ),
                  const SizedBox(height: 14),

                  // Description & Notes
                  TextFormField(
                    controller: _descriptionController,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText:
                          '${l10n.tr('description')} (${l10n.tr('optional')})',
                      prefixIcon: const Icon(Icons.description_outlined),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _notesController,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                      alignLabelWithHint: true,
                    ),
                  ),

                  // Installment Plan (Create mode only)
                  if (!_isEdit) ...[
                    const SizedBox(height: 20),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                l10n.tr('enableInstallments'),
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: Text(l10n.tr('installmentPlan')),
                              value: _enableInstallments,
                              onChanged: (val) =>
                                  setState(() => _enableInstallments = val),
                            ),
                            if (_enableInstallments) ...[
                              const Divider(height: 20),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: TextFormField(
                                      controller: _installmentCountController,
                                      keyboardType: TextInputType.number,
                                      textDirection: TextDirection.ltr,
                                      decoration: InputDecoration(
                                        labelText: l10n.tr('installmentCount'),
                                        helperText: '2 - 60',
                                      ),
                                      validator: (val) {
                                        if (!_enableInstallments) return null;
                                        final n = int.tryParse(
                                          val?.trim() ?? '',
                                        );
                                        if (n == null || n < 2 || n > 60) {
                                          return l10n.tr('invalidNumber');
                                        }
                                        return null;
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _DateFieldTile(
                                      label: l10n.tr('firstInstallmentDate'),
                                      value: dateFmt.format(
                                        _firstInstallmentDate,
                                      ),
                                      onTap: () => _pickDate(
                                        initial: _firstInstallmentDate,
                                        onPicked: (d) => setState(
                                          () => _firstInstallmentDate = d,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Text(
                                l10n.tr('installmentFrequency'),
                                style: theme.textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 8),
                              SegmentedButton<bool>(
                                segments: [
                                  ButtonSegment(
                                    value: true,
                                    label: Text(l10n.tr('monthly')),
                                  ),
                                  ButtonSegment(
                                    value: false,
                                    label: Text(l10n.tr('customInterval')),
                                  ),
                                ],
                                selected: {_isMonthlyFrequency},
                                onSelectionChanged: (sel) => setState(
                                  () => _isMonthlyFrequency = sel.first,
                                ),
                              ),
                              if (!_isMonthlyFrequency) ...[
                                const SizedBox(height: 12),
                                TextFormField(
                                  controller: _intervalDaysController,
                                  keyboardType: TextInputType.number,
                                  textDirection: TextDirection.ltr,
                                  decoration: InputDecoration(
                                    labelText: l10n.tr('intervalDays'),
                                  ),
                                  validator: (val) {
                                    if (!_enableInstallments ||
                                        _isMonthlyFrequency) {
                                      return null;
                                    }
                                    final d = int.tryParse(val?.trim() ?? '');
                                    if (d == null || d <= 0) {
                                      return l10n.tr('invalidNumber');
                                    }
                                    return null;
                                  },
                                ),
                              ],
                              if (preview.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                Text(
                                  '${l10n.tr('installmentPlan')} (${preview.length})',
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Container(
                                  constraints: const BoxConstraints(
                                    maxHeight: 240,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme
                                        .colorScheme
                                        .surfaceContainerHighest
                                        .withValues(alpha: 0.4),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: ListView.separated(
                                    shrinkWrap: true,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                      horizontal: 10,
                                    ),
                                    itemCount: preview.length,
                                    separatorBuilder: (_, _) =>
                                        const Divider(height: 8),
                                    itemBuilder: (context, idx) {
                                      final item = preview[idx];
                                      final isLast = idx == preview.length - 1;
                                      return Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              l10n.trParams('installmentNumber', {
                                                'n':
                                                    '${item.installmentNumber}',
                                              }),
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                    fontWeight: isLast
                                                        ? FontWeight.w700
                                                        : FontWeight.w500,
                                                  ),
                                            ),
                                          ),
                                          Text(
                                            dateFmt.format(item.dueDate),
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                                  color: theme
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                          ),
                                          const SizedBox(width: 12),
                                          MoneyText(
                                            amountMinor: item.amountMinor,
                                            currency: _currency,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                  color: isLast
                                                      ? WhatMashColors.debtFor(
                                                          brightness,
                                                        )
                                                      : null,
                                                ),
                                          ),
                                        ],
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],

                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: _isSaving ? null : _save,
                    icon: _isSaving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.check_rounded),
                    label: Text(l10n.tr('save')),
                  ),
                ],
              ),
            ),
    );
  }
}

class _DateFieldTile extends StatelessWidget {
  const _DateFieldTile({
    required this.label,
    required this.value,
    required this.onTap,
    this.trailing,
    this.enabled = true,
  });

  final String label;
  final String value;
  final VoidCallback onTap;
  final Widget? trailing;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(14),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          enabled: enabled,
          suffixIcon:
              trailing ?? const Icon(Icons.calendar_today_rounded, size: 18),
        ),
        child: Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: enabled
                ? theme.colorScheme.onSurface
                : theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

DateTime _addMonthsClamped(DateTime base, int monthsToAdd) {
  final totalMonths = (base.month - 1) + monthsToAdd;
  final targetYear = base.year + (totalMonths ~/ 12);
  final targetMonth = (totalMonths % 12) + 1;
  final lastDay = DateTime(targetYear, targetMonth + 1, 0).day;
  final targetDay = base.day > lastDay ? lastDay : base.day;
  return DateTime(targetYear, targetMonth, targetDay);
}
