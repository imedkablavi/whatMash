import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/recurrence/recurrence_calculator.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/repositories/subscription_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class SubscriptionFormScreen extends ConsumerStatefulWidget {
  const SubscriptionFormScreen({super.key, this.subscriptionId});

  final int? subscriptionId;

  bool get isEdit => subscriptionId != null;

  @override
  ConsumerState<SubscriptionFormScreen> createState() =>
      _SubscriptionFormScreenState();
}

class _SubscriptionFormScreenState
    extends ConsumerState<SubscriptionFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _amountController = TextEditingController();
  final _customDaysController = TextEditingController(text: '30');
  final _reminderDaysController = TextEditingController(text: '2');
  final _notesController = TextEditingController();

  CurrencyCode _currency = CurrencyCode.tryCurrency;
  String _billingFrequency = 'monthly';
  DateTime _startDate = RecurrenceCalculator.dateOnly(DateTime.now());
  DateTime _nextBillingDate = RecurrenceCalculator.dateOnly(DateTime.now());
  bool _nextDateManuallySet = false;
  int? _selectedAccountId;
  int? _selectedCategoryId;
  String _recordingMode = 'confirmation';
  bool _reminderEnabled = true;
  bool _isLoading = false;
  bool _isSaving = false;
  String? _loadError;

  static const _frequencies = <String>[
    'weekly',
    'monthly',
    'quarterly',
    'semiannual',
    'annual',
    'custom',
  ];

  @override
  void initState() {
    super.initState();
    _amountController.addListener(_onPreviewInputChanged);
    _customDaysController.addListener(_onPreviewInputChanged);
    _nameController.addListener(_onPreviewInputChanged);
    if (widget.isEdit) {
      _loadExisting();
    }
  }

  void _onPreviewInputChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _amountController.dispose();
    _customDaysController.dispose();
    _reminderDaysController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _loadExisting() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final meta = await ref
          .read(subscriptionRepoProvider)
          .getSubscriptionWithMeta(widget.subscriptionId!);
      if (!mounted) return;
      if (meta == null) {
        setState(() {
          _isLoading = false;
          _loadError = 'not_found';
        });
        return;
      }
      final sub = meta.subscription;
      _nameController.text = sub.name;
      _amountController.text = MoneyFormatter.formatForInput(sub.amountMinor);
      _currency = meta.currency;
      _billingFrequency = sub.billingFrequency;
      _customDaysController.text = '${sub.customIntervalDays ?? 30}';
      _startDate = RecurrenceCalculator.dateOnly(sub.startDate);
      _nextBillingDate = RecurrenceCalculator.dateOnly(sub.nextBillingDate);
      _nextDateManuallySet = true;
      _selectedAccountId = sub.accountId;
      _selectedCategoryId = sub.categoryId;
      _recordingMode = sub.recordingMode;
      _reminderEnabled = sub.reminderEnabled;
      _reminderDaysController.text = '${sub.reminderDaysBefore}';
      _notesController.text = sub.notes ?? '';
      setState(() => _isLoading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadError = '$e';
      });
    }
  }

  void _applyPreset(SubscriptionPreset preset) {
    setState(() {
      _nameController.text = preset.name;
      _billingFrequency = preset.billingFrequency;
    });
  }

  Future<void> _pickDate({required bool isStart}) async {
    final initial = isStart ? _startDate : _nextBillingDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    final normalized = RecurrenceCalculator.dateOnly(picked);
    setState(() {
      if (isStart) {
        _startDate = normalized;
        if (!_nextDateManuallySet && !widget.isEdit) {
          _nextBillingDate = normalized;
        }
      } else {
        _nextBillingDate = normalized;
        _nextDateManuallySet = true;
      }
    });
  }

  Future<void> _save() async {
    if (_isSaving) return;
    final l10n = AppLocalizations.of(context);
    if (!_formKey.currentState!.validate()) return;

    final amountMinor = MoneyFormatter.parseToMinor(_amountController.text);
    if (amountMinor == null || amountMinor <= 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('invalidAmount'))));
      return;
    }

    int? customDays;
    if (_billingFrequency == 'custom') {
      customDays = int.tryParse(_customDaysController.text.trim());
      if (customDays == null || customDays <= 0) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.tr('invalidNumber'))));
        return;
      }
    }

    final reminderDays = _reminderEnabled
        ? (int.tryParse(_reminderDaysController.text.trim()) ?? 2)
        : 0;

    setState(() => _isSaving = true);
    try {
      final repo = ref.read(subscriptionRepoProvider);
      if (widget.isEdit) {
        await repo.updateSubscription(
          id: widget.subscriptionId!,
          name: _nameController.text.trim(),
          amountMinor: amountMinor,
          currency: _currency,
          billingFrequency: _billingFrequency,
          customIntervalDays: customDays,
          startDate: _startDate,
          nextBillingDate: _nextBillingDate,
          accountId: _selectedAccountId,
          clearAccount: _selectedAccountId == null,
          categoryId: _selectedCategoryId,
          clearCategory: _selectedCategoryId == null,
          recordingMode: _recordingMode,
          reminderEnabled: _reminderEnabled,
          reminderDaysBefore: reminderDays < 0 ? 0 : reminderDays,
          notes: _notesController.text.trim(),
          clearNotes: _notesController.text.trim().isEmpty,
        );
      } else {
        await repo.createSubscription(
          name: _nameController.text.trim(),
          amountMinor: amountMinor,
          currency: _currency,
          billingFrequency: _billingFrequency,
          customIntervalDays: customDays,
          startDate: _startDate,
          nextBillingDate: _nextBillingDate,
          accountId: _selectedAccountId,
          categoryId: _selectedCategoryId,
          recordingMode: _recordingMode,
          reminderEnabled: _reminderEnabled,
          reminderDaysBefore: reminderDays < 0 ? 0 : reminderDays,
          notes: _notesController.text.trim(),
        );
      }
      if (!mounted) return;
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

  Future<void> _delete() async {
    if (!widget.isEdit || _isSaving) return;
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(context);
    if (!confirmed || !mounted) return;

    setState(() => _isSaving = true);
    try {
      await ref
          .read(subscriptionRepoProvider)
          .deleteSubscription(widget.subscriptionId!);
      if (!mounted) return;
      context.go('/subscriptions');
    } on ProtectedEntityException {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('protectedEntityDelete'))));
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
    final accountsAsync = ref.watch(activeAccountsWithBalancesProvider);
    final categoriesAsync = ref.watch(expenseCategoriesProvider);
    final dateFmt = DateFormat('yyyy-MM-dd');

    if (_isLoading) {
      return Scaffold(
        appBar: AppBar(
          title: Text(
            widget.isEdit
                ? l10n.tr('editSubscription')
                : l10n.tr('addSubscription'),
          ),
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (_loadError != null) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.tr('editSubscription'))),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(l10n.tr('error')),
          ),
        ),
      );
    }

    final previewAmount =
        MoneyFormatter.parseToMinor(_amountController.text) ?? 0;
    final previewCustomDays =
        int.tryParse(_customDaysController.text.trim()) ?? 30;
    final safeCustomDays = previewCustomDays > 0 ? previewCustomDays : 30;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.isEdit
              ? l10n.tr('editSubscription')
              : l10n.tr('addSubscription'),
        ),
        actions: [
          if (widget.isEdit)
            IconButton(
              tooltip: l10n.tr('delete'),
              onPressed: _isSaving ? null : _delete,
              icon: Icon(
                Icons.delete_outline_rounded,
                color: WhatMashColors.expenseFor(theme.brightness),
              ),
            ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 36),
          children: [
            if (!widget.isEdit) ...[
              Text(
                l10n.tr('subscriptionPresets'),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: SubscriptionPreset.defaults.map((preset) {
                  final isSelected =
                      _nameController.text.trim().toLowerCase() ==
                      preset.name.toLowerCase();
                  return ActionChip(
                    avatar: Icon(
                      _presetIcon(preset.iconHint),
                      size: 16,
                      color: isSelected
                          ? theme.colorScheme.onPrimaryContainer
                          : theme.colorScheme.primary,
                    ),
                    backgroundColor: isSelected
                        ? theme.colorScheme.primaryContainer
                        : null,
                    label: Text(preset.name),
                    onPressed: () => _applyPreset(preset),
                  );
                }).toList(),
              ),
              const SizedBox(height: 18),
            ],

            TextFormField(
              controller: _nameController,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: l10n.tr('subscriptionName'),
                prefixIcon: const Icon(Icons.subscriptions_outlined),
              ),
              validator: (v) {
                if (v == null || v.trim().isEmpty) {
                  return l10n.tr('requiredField');
                }
                return null;
              },
            ),
            const SizedBox(height: 14),

            TextFormField(
              controller: _amountController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: l10n.tr('amount'),
                prefixIcon: const Icon(Icons.payments_outlined),
                suffixText: _currency.code,
              ),
              validator: (v) {
                final parsed = MoneyFormatter.parseToMinor(v ?? '');
                if (parsed == null || parsed <= 0) {
                  return l10n.tr('invalidAmount');
                }
                return null;
              },
            ),
            const SizedBox(height: 14),

            Text(
              l10n.tr('currency'),
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<CurrencyCode>(
                segments: [
                  ButtonSegment(
                    value: CurrencyCode.tryCurrency,
                    label: Text(l10n.tr('currencyTRY')),
                  ),
                  ButtonSegment(
                    value: CurrencyCode.usd,
                    label: Text(l10n.tr('currencyUSD')),
                  ),
                ],
                selected: {_currency},
                onSelectionChanged: (selection) {
                  final next = selection.first;
                  setState(() {
                    _currency = next;
                    final accounts = accountsAsync.valueOrNull ?? const [];
                    if (_selectedAccountId != null) {
                      final match = accounts.where(
                        (a) => a.account.id == _selectedAccountId,
                      );
                      if (match.isNotEmpty &&
                          CurrencyCode.fromCode(match.first.account.currency) !=
                              next) {
                        _selectedAccountId = null;
                      }
                    }
                  });
                },
              ),
            ),
            const SizedBox(height: 14),

            DropdownButtonFormField<String>(
              initialValue: _billingFrequency,
              decoration: InputDecoration(
                labelText: l10n.tr('billingFrequency'),
                prefixIcon: const Icon(Icons.repeat_rounded),
              ),
              items: _frequencies
                  .map(
                    (freq) => DropdownMenuItem(
                      value: freq,
                      child: Text(_frequencyLabel(freq, l10n)),
                    ),
                  )
                  .toList(),
              onChanged: (val) {
                if (val == null) return;
                setState(() => _billingFrequency = val);
              },
            ),
            if (_billingFrequency == 'custom') ...[
              const SizedBox(height: 12),
              TextFormField(
                controller: _customDaysController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: l10n.tr('customIntervalDays'),
                  prefixIcon: const Icon(Icons.calendar_view_day_rounded),
                ),
                validator: (v) {
                  if (_billingFrequency != 'custom') return null;
                  final days = int.tryParse((v ?? '').trim());
                  if (days == null || days <= 0) {
                    return l10n.tr('invalidNumber');
                  }
                  return null;
                },
              ),
            ],
            const SizedBox(height: 14),

            _EquivalentPreviewCard(
              amountMinor: previewAmount > 0 ? previewAmount : 0,
              currency: _currency,
              billingFrequency: _billingFrequency,
              customIntervalDays: _billingFrequency == 'custom'
                  ? safeCustomDays
                  : null,
            ),
            const SizedBox(height: 16),

            Row(
              children: [
                Expanded(
                  child: _DatePickerTile(
                    label: l10n.tr('startDate'),
                    value: dateFmt.format(_startDate),
                    onTap: () => _pickDate(isStart: true),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _DatePickerTile(
                    label: l10n.tr('nextBillingDate'),
                    value: dateFmt.format(_nextBillingDate),
                    onTap: () => _pickDate(isStart: false),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            accountsAsync.when(
              loading: () => const SizedBox.shrink(),
              error: (_, _) => const SizedBox.shrink(),
              data: (accounts) {
                final matching = accounts
                    .where(
                      (a) =>
                          CurrencyCode.fromCode(a.account.currency) ==
                          _currency,
                    )
                    .toList();
                final validSelected =
                    matching.any((a) => a.account.id == _selectedAccountId)
                    ? _selectedAccountId
                    : null;

                return DropdownButtonFormField<int?>(
                  key: ValueKey('acc_${_currency.code}_$validSelected'),
                  initialValue: validSelected,
                  decoration: InputDecoration(
                    labelText:
                        '${l10n.tr('linkedAccount')} (${l10n.tr('optional')})',
                    prefixIcon: const Icon(Icons.account_balance_outlined),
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
                          '${a.bank.name} • ${a.account.name} (${a.account.currency})',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (val) {
                    setState(() {
                      _selectedAccountId = val;
                      if (val != null) {
                        final chosen = matching.firstWhere(
                          (a) => a.account.id == val,
                        );
                        _currency = CurrencyCode.fromCode(
                          chosen.account.currency,
                        );
                      }
                    });
                  },
                );
              },
            ),
            const SizedBox(height: 14),

            categoriesAsync.when(
              loading: () => const SizedBox.shrink(),
              error: (_, _) => const SizedBox.shrink(),
              data: (categories) {
                final validCat =
                    categories.any((c) => c.id == _selectedCategoryId)
                    ? _selectedCategoryId
                    : null;
                return DropdownButtonFormField<int?>(
                  key: ValueKey('cat_$validCat'),
                  initialValue: validCat,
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
                    ...categories.map(
                      (c) => DropdownMenuItem<int?>(
                        value: c.id,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(iconFromName(c.iconName), size: 18),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                localizedCategoryName(c, l10n),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  onChanged: (val) => setState(() => _selectedCategoryId = val),
                );
              },
            ),
            const SizedBox(height: 16),

            Text(
              l10n.tr('recordingMode'),
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            _RecordingModeOption(
              selected: _recordingMode == 'confirmation',
              icon: Icons.touch_app_outlined,
              title: l10n.tr('modeConfirmation'),
              subtitle: l10n.tr('modeConfirmationHint'),
              onTap: () => setState(() => _recordingMode = 'confirmation'),
            ),
            const SizedBox(height: 8),
            _RecordingModeOption(
              selected: _recordingMode == 'automatic',
              icon: Icons.schedule_rounded,
              title: l10n.tr('modeAutomatic'),
              subtitle: l10n.tr('modeAutomaticHint'),
              badge: l10n.tr('scheduledAutoEntryBadge'),
              accentColor: WhatMashColors.debtFor(theme.brightness),
              onTap: () => setState(() => _recordingMode = 'automatic'),
            ),
            if (_recordingMode == 'automatic' &&
                _selectedAccountId == null) ...[
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
                child: Text(
                  l10n.tr('selectAccount'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: WhatMashColors.debtFor(theme.brightness),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),

            Card(
              child: Column(
                children: [
                  SwitchListTile(
                    value: _reminderEnabled,
                    title: Text(
                      l10n.tr('reminderEnabled'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    secondary: const Icon(Icons.notifications_outlined),
                    onChanged: (val) => setState(() => _reminderEnabled = val),
                  ),
                  if (_reminderEnabled)
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        16,
                        0,
                        16,
                        14,
                      ),
                      child: TextFormField(
                        controller: _reminderDaysController,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: l10n.tr('reminderDaysBefore'),
                          prefixIcon: const Icon(Icons.timer_outlined),
                        ),
                        validator: (v) {
                          if (!_reminderEnabled) return null;
                          final days = int.tryParse((v ?? '').trim());
                          if (days == null || days < 0) {
                            return l10n.tr('invalidNumber');
                          }
                          return null;
                        },
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            TextFormField(
              controller: _notesController,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                alignLabelWithHint: true,
                prefixIcon: const Icon(Icons.notes_rounded),
              ),
            ),
            const SizedBox(height: 22),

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
            if (widget.isEdit) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _isSaving ? null : _delete,
                style: OutlinedButton.styleFrom(
                  foregroundColor: WhatMashColors.expenseFor(theme.brightness),
                  side: BorderSide(
                    color: WhatMashColors.expenseFor(theme.brightness),
                  ),
                ),
                icon: const Icon(Icons.delete_outline_rounded),
                label: Text(l10n.tr('delete')),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EquivalentPreviewCard extends StatelessWidget {
  const _EquivalentPreviewCard({
    required this.amountMinor,
    required this.currency,
    required this.billingFrequency,
    this.customIntervalDays,
  });

  final int amountMinor;
  final CurrencyCode currency;
  final String billingFrequency;
  final int? customIntervalDays;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final monthly = RecurrenceCalculator.monthlyEquivalentMinor(
      amountMinor: amountMinor,
      billingFrequency: billingFrequency,
      customIntervalDays: customIntervalDays,
    );
    final annual = RecurrenceCalculator.annualEquivalentMinor(
      amountMinor: amountMinor,
      billingFrequency: billingFrequency,
      customIntervalDays: customIntervalDays,
    );
    final formula = RecurrenceCalculator.monthlyEquivalentFormula(
      billingFrequency: billingFrequency,
      customIntervalDays: customIntervalDays,
    );

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.calculate_outlined,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.tr('equivalentCalculation'),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  formula,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _PreviewMetric(
                  label: l10n.tr('originalBillingAmount'),
                  amountMinor: amountMinor,
                  currency: currency,
                  suffix: '/ ${_frequencyLabel(billingFrequency, l10n)}',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _PreviewMetric(
                  label: l10n.tr('monthlyEquivalent'),
                  amountMinor: monthly,
                  currency: currency,
                  highlight: true,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _PreviewMetric(
                  label: l10n.tr('annualEquivalent'),
                  amountMinor: annual,
                  currency: currency,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PreviewMetric extends StatelessWidget {
  const _PreviewMetric({
    required this.label,
    required this.amountMinor,
    required this.currency,
    this.suffix,
    this.highlight = false,
  });

  final String label;
  final int amountMinor;
  final CurrencyCode currency;
  final String? suffix;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontSize: 10,
            ),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: MoneyText(
              amountMinor: amountMinor,
              currency: currency,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w800,
                color: highlight ? theme.colorScheme.primary : null,
              ),
            ),
          ),
          if (suffix != null)
            Text(
              suffix!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 10,
              ),
            ),
        ],
      ),
    );
  }
}

class _DatePickerTile extends StatelessWidget {
  const _DatePickerTile({
    required this.label,
    required this.value,
    required this.onTap,
  });

  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: const Icon(Icons.calendar_today_outlined, size: 18),
        ),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _RecordingModeOption extends StatelessWidget {
  const _RecordingModeOption({
    required this.selected,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.badge,
    this.accentColor,
  });

  final bool selected;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final String? badge;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = accentColor ?? theme.colorScheme.primary;
    return Material(
      color: selected
          ? color.withValues(alpha: 0.1)
          : (theme.cardTheme.color ?? theme.colorScheme.surface),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? color
                  : theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_off,
                color: selected ? color : theme.colorScheme.onSurfaceVariant,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(icon, size: 17, color: color),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            title,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (badge != null) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          badge!,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: color,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

IconData _presetIcon(String hint) {
  return switch (hint) {
    'movie' => Icons.movie_rounded,
    'music_note' => Icons.music_note_rounded,
    'play_circle' => Icons.play_circle_rounded,
    'cloud' => Icons.cloud_rounded,
    'cloud_queue' => Icons.cloud_queue_rounded,
    'dns' => Icons.dns_rounded,
    'language' => Icons.language_rounded,
    _ => Icons.subscriptions_rounded,
  };
}

String _frequencyLabel(String frequency, AppLocalizations l10n) {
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
