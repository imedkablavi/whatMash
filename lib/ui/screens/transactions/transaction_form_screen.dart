import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;
import 'dart:io';

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';
import 'split_allocation_sheet.dart';

class TransactionFormScreen extends ConsumerStatefulWidget {
  const TransactionFormScreen({
    super.key,
    this.initialType = 'expense',
    this.transactionId,
    this.initialAccountId,
  });

  final String initialType;
  final int? transactionId;
  final int? initialAccountId;

  @override
  ConsumerState<TransactionFormScreen> createState() =>
      _TransactionFormScreenState();
}

class _TransactionFormScreenState extends ConsumerState<TransactionFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _amountCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _refCtrl = TextEditingController();

  late String _type;
  String? _existingType;
  bool _isVoided = false;
  DateTime? _voidedAt;
  String? _voidReason;
  int? _accountId;
  int? _categoryId;
  DateTime _date = DateTime.now();
  TimeOfDay _time = TimeOfDay.now();

  bool _loading = true;
  bool _saving = false;
  bool _invalidInitialAccount = false;
  List<AccountWithBalance> _accounts = const [];
  List<Category> _categories = const [];

  bool get _isEditing => widget.transactionId != null;

  List<AccountWithBalance> get _selectableAccounts => _isEditing
      ? _accounts
      : _accounts.where((a) => !a.account.isArchived).toList();

  @override
  void initState() {
    super.initState();
    _type = widget.initialType == 'income' ? 'income' : 'expense';
    _loadData();
  }

  Future<void> _loadData() async {
    final bankRepo = ref.read(bankAccountRepoProvider);
    final catRepo = ref.read(categoryRepoProvider);
    final txRepo = ref.read(transactionRepoProvider);

    final accounts = await bankRepo.getAccountsWithBalances();
    final categories = await catRepo.getCategories(includeArchived: false);

    if (_isEditing) {
      final txs = await txRepo.getTransactions();
      final existing = txs
          .where((t) => t.id == widget.transactionId)
          .firstOrNull;
      if (existing != null) {
        _existingType = existing.type;
        _isVoided = existing.isVoided;
        _voidedAt = existing.voidedAt;
        _voidReason = existing.voidReason;
        _type = existing.type == 'income' ? 'income' : 'expense';
        _accountId = existing.accountId;
        _categoryId = existing.categoryId;
        _amountCtrl.text = MoneyFormatter.formatForInput(existing.amountMinor);
        _descCtrl.text = existing.description;
        _notesCtrl.text = existing.notes ?? '';
        _refCtrl.text = existing.reference ?? '';
        _date = existing.date;
        _time = TimeOfDay(
          hour: existing.date.hour,
          minute: existing.date.minute,
        );
      }
    } else {
      if (widget.initialAccountId != null) {
        final match = accounts
            .where(
              (a) =>
                  a.account.id == widget.initialAccountId &&
                  !a.account.isArchived,
            )
            .firstOrNull;
        if (match != null) {
          _accountId = match.account.id;
          _invalidInitialAccount = false;
        } else {
          // Never silently fall back to another account on stale/invalid ID.
          _accountId = null;
          _invalidInitialAccount = true;
        }
      } else {
        // Require explicit account choice rather than silently picking one.
        _accountId = null;
        _invalidInitialAccount = false;
      }
    }

    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _categories = categories;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _descCtrl.dispose();
    _notesCtrl.dispose();
    _refCtrl.dispose();
    super.dispose();
  }

  AccountWithBalance? get _selectedAccount =>
      _accounts.where((a) => a.account.id == _accountId).firstOrNull;

  String _accountOptionLabel(AccountWithBalance a) {
    final masked = a.account.maskedAccountNumber?.trim();
    final parts = <String>[
      a.bank.name,
      a.account.name,
      if (masked != null && masked.isNotEmpty) masked,
    ];
    return parts.join(' • ');
  }

  String? _validateAmountText(String? raw, AppLocalizations l10n) {
    final text = raw ?? '';
    if (text.trim().isEmpty) {
      return l10n.tr('invalidAmount');
    }
    final minor = MoneyFormatter.parseToMinor(text);
    if (minor == null) {
      return l10n.tr('invalidOrAmbiguousAmount');
    }
    if (minor <= 0) {
      return l10n.tr('invalidAmount');
    }
    return null;
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2015),
      lastDate: DateTime.now().add(const Duration(days: 365 * 5)),
    );
    if (picked != null && mounted) {
      setState(() => _date = picked);
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (picked != null && mounted) {
      setState(() => _time = picked);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context);
    final acc = _selectedAccount;
    if (acc == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('selectAccount'))));
      return;
    }

    CurrencyCode? resolvedCurrency;
    try {
      resolvedCurrency = CurrencyCode.fromCode(acc.account.currency);
    } catch (_) {
      resolvedCurrency = null;
    }
    if (acc.account.id != _accountId ||
        acc.bank.id != acc.account.bankId ||
        acc.account.isArchived ||
        resolvedCurrency == null ||
        acc.currency != resolvedCurrency) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            acc.account.isArchived
                ? l10n.tr('accountArchivedError')
                : l10n.tr('currencyMismatch'),
          ),
        ),
      );
      return;
    }

    final amountError = _validateAmountText(_amountCtrl.text, l10n);
    final amountMinor = MoneyFormatter.parseToMinor(_amountCtrl.text);
    if (amountError != null || amountMinor == null || amountMinor <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(amountError ?? l10n.tr('invalidAmount'))),
      );
      return;
    }

    final combinedDate = DateTime(
      _date.year,
      _date.month,
      _date.day,
      _time.hour,
      _time.minute,
    );

    setState(() => _saving = true);
    try {
      final repo = ref.read(transactionRepoProvider);
      if (_isEditing) {
        await repo.updateTransaction(
          id: widget.transactionId!,
          accountId: acc.account.id,
          categoryId: _categoryId,
          clearCategory: _categoryId == null,
          amountMinor: amountMinor,
          currency: acc.currency,
          description: _descCtrl.text.trim(),
          date: combinedDate,
          notes: _notesCtrl.text.trim(),
          clearNotes: _notesCtrl.text.trim().isEmpty,
          reference: _refCtrl.text.trim(),
          clearReference: _refCtrl.text.trim().isEmpty,
        );
      } else if (_type == 'income') {
        await repo.addIncome(
          accountId: acc.account.id,
          amountMinor: amountMinor,
          currency: acc.currency,
          categoryId: _categoryId,
          date: combinedDate,
          description: _descCtrl.text.trim(),
          notes: _notesCtrl.text.trim(),
          reference: _refCtrl.text.trim(),
        );
      } else {
        await repo.addExpense(
          accountId: acc.account.id,
          amountMinor: amountMinor,
          currency: acc.currency,
          categoryId: _categoryId,
          date: combinedDate,
          description: _descCtrl.text.trim(),
          notes: _notesCtrl.text.trim(),
          reference: _refCtrl.text.trim(),
        );
      }
      if (!mounted) return;
      context.pop();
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
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _voidTransaction() async {
    final l10n = AppLocalizations.of(context);
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => const _VoidReasonDialog(),
    );
    if (reason == null || reason.trim().isEmpty || !mounted) return;

    setState(() => _saving = true);
    try {
      await ref
          .read(transactionRepoProvider)
          .voidTransaction(widget.transactionId!, reason: reason);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('voidedBadge'))));
      context.pop();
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
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(context);
    if (!confirmed || !mounted) return;

    setState(() => _saving = true);
    try {
      await ref
          .read(transactionRepoProvider)
          .deleteTransaction(widget.transactionId!);
      if (!mounted) return;
      context.pop();
    } on ProtectedEntityException {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('protectedEntityDelete'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final df = intl.DateFormat('dd/MM/yyyy');

    final filteredCategories = _categories
        .where((c) => c.kind == _type)
        .toList();
    final selectableAccounts = _selectableAccounts;
    final selectedAcc = _selectedAccount;
    final accentColor = _type == 'income'
        ? WhatMashColors.incomeFor(b)
        : WhatMashColors.expenseFor(b);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isEditing
              ? l10n.tr('editTransaction')
              : (_type == 'income'
                    ? l10n.tr('addIncome')
                    : l10n.tr('addExpense')),
        ),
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
          : selectableAccounts.isEmpty
          ? EmptyStateView(
              icon: Icons.account_balance_wallet_outlined,
              title: l10n.tr('noAccountsYet'),
              subtitle: _invalidInitialAccount
                  ? l10n.tr('transactionAccountNotFoundWarning')
                  : null,
              actionLabel: l10n.tr('addBank'),
              onAction: () => context.push('/accounts/bank/new'),
            )
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_invalidInitialAccount) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsetsDirectional.all(12),
                      decoration: BoxDecoration(
                        color: WhatMashColors.debtFor(
                          b,
                        ).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: WhatMashColors.debtFor(
                            b,
                          ).withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 20,
                            color: WhatMashColors.debtFor(b),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              l10n.tr('transactionAccountNotFoundWarning'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (_isEditing && _isVoided) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsetsDirectional.all(12),
                      decoration: BoxDecoration(
                        color: WhatMashColors.expenseFor(
                          b,
                        ).withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: WhatMashColors.expenseFor(
                            b,
                          ).withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.block_rounded,
                            size: 20,
                            color: WhatMashColors.expenseFor(b),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  padding:
                                      const EdgeInsetsDirectional.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                  decoration: BoxDecoration(
                                    color: WhatMashColors.expenseFor(
                                      b,
                                    ).withValues(alpha: 0.18),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    l10n.tr('voidedBadge'),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: WhatMashColors.expenseFor(b),
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                if (_voidReason != null &&
                                    _voidReason!.trim().isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    '${l10n.tr('voidReason')}: $_voidReason',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                                if (_voidedAt != null) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    intl.DateFormat(
                                      'dd/MM/yyyy HH:mm',
                                    ).format(_voidedAt!),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'expense',
                        icon: const Icon(Icons.north_east_rounded),
                        label: Text(l10n.tr('expense')),
                      ),
                      ButtonSegment(
                        value: 'income',
                        icon: const Icon(Icons.south_west_rounded),
                        label: Text(l10n.tr('income')),
                      ),
                    ],
                    selected: {_type},
                    onSelectionChanged: _isEditing
                        ? null
                        : (s) => setState(() {
                            _type = s.first;
                            _categoryId = null;
                          }),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _amountCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: accentColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                    decoration: InputDecoration(
                      labelText: l10n.tr('amount'),
                      suffixText: selectedAcc?.account.currency ?? '',
                      prefixIcon: Icon(
                        _type == 'income'
                            ? Icons.add_circle_outline_rounded
                            : Icons.remove_circle_outline_rounded,
                        color: accentColor,
                      ),
                    ),
                    validator: (v) => _validateAmountText(v, l10n),
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<int>(
                    key: ValueKey(_accountId),
                    initialValue: _accountId,
                    isExpanded: true,
                    hint: Text(l10n.tr('selectAccount')),
                    decoration: InputDecoration(
                      labelText: l10n.tr('account'),
                      prefixIcon: const Icon(
                        Icons.account_balance_wallet_outlined,
                      ),
                    ),
                    items: [
                      for (final a in selectableAccounts)
                        DropdownMenuItem<int>(
                          value: a.account.id,
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _accountOptionLabel(a),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.primaryContainer
                                      .withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  a.account.currency,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      _accountId = v;
                      if (v != null) _invalidInitialAccount = false;
                    }),
                    validator: (v) =>
                        v == null ? l10n.tr('selectAccount') : null,
                  ),
                  if (selectedAcc != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsetsDirectional.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: accentColor.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.account_balance_rounded,
                                size: 18,
                                color: accentColor,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  selectedAcc.bank.name,
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.primaryContainer
                                      .withValues(alpha: 0.8),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  selectedAcc.currency.code,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 12,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '${l10n.tr('account')}: ${selectedAcc.account.name}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (selectedAcc.account.maskedAccountNumber
                                      ?.trim()
                                      .isNotEmpty ??
                                  false)
                                Directionality(
                                  textDirection: TextDirection.ltr,
                                  child: Text(
                                    selectedAcc.account.maskedAccountNumber!
                                        .trim(),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              Text(
                                '${l10n.tr('currency')}: ${selectedAcc.currency.code}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Text(
                                '${l10n.tr('currentBalance')}: ',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              MoneyText(
                                amountMinor: selectedAcc.currentBalanceMinor,
                                currency: selectedAcc.currency,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    l10n.tr('category'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final cat in filteredCategories)
                        ChoiceChip(
                          avatar: Icon(
                            iconFromName(cat.iconName),
                            size: 17,
                            color: _categoryId == cat.id
                                ? theme.colorScheme.onSecondaryContainer
                                : WhatMashColors.parseHex(cat.colorHex),
                          ),
                          label: Text(localizedCategoryName(cat, l10n)),
                          selected: _categoryId == cat.id,
                          onSelected: (selected) => setState(() {
                            _categoryId = selected ? cat.id : null;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _pickDate,
                          icon: const Icon(
                            Icons.calendar_today_rounded,
                            size: 18,
                          ),
                          label: Text(df.format(_date)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _pickTime,
                          icon: const Icon(Icons.schedule_rounded, size: 18),
                          label: Text(_time.format(context)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _descCtrl,
                    decoration: InputDecoration(
                      labelText: l10n.tr('description'),
                      prefixIcon: const Icon(Icons.description_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _refCtrl,
                    decoration: InputDecoration(
                      labelText:
                          '${l10n.tr('reference')} (${l10n.tr('optional')})',
                      prefixIcon: const Icon(Icons.tag_rounded),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _notesCtrl,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                      alignLabelWithHint: true,
                    ),
                  ),
                  if (_isEditing && selectedAcc != null) ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final parentMinor = MoneyFormatter.parseToMinor(
                                _amountCtrl.text,
                              );
                              if (parentMinor == null || parentMinor <= 0) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(l10n.tr('invalidAmount')),
                                  ),
                                );
                                return;
                              }
                              final changed = await SplitAllocationSheet.show(
                                context,
                                transactionId: widget.transactionId!,
                                parentAmountMinor: parentMinor,
                                currency: selectedAcc.currency,
                                categories: filteredCategories,
                              );
                              if (changed == true && context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(l10n.tr('success'))),
                                );
                              }
                            },
                            icon: const Icon(
                              Icons.call_split_rounded,
                              size: 18,
                            ),
                            label: Text(l10n.tr('splitTransaction')),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await FilePicker.platform
                                  .pickFiles(
                                    type: FileType.custom,
                                    allowedExtensions: const [
                                      'jpg',
                                      'jpeg',
                                      'png',
                                      'webp',
                                      'pdf',
                                    ],
                                    withData: true,
                                  );
                              if (picked == null || picked.files.isEmpty) {
                                return;
                              }
                              final file = picked.files.first;
                              final svc = ref.read(receiptServiceProvider);
                              try {
                                if (file.path != null) {
                                  await svc.attachFromFile(
                                    sourceFile: File(file.path!),
                                    transactionId: widget.transactionId,
                                    categoryId: _categoryId,
                                    receiptDate: _date,
                                  );
                                } else if (file.bytes != null) {
                                  await svc.attachFromBytes(
                                    bytes: file.bytes!,
                                    originalFileName: file.name,
                                    transactionId: widget.transactionId,
                                    categoryId: _categoryId,
                                    receiptDate: _date,
                                  );
                                }
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(l10n.tr('success'))),
                                );
                              } catch (e) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(
                                  context,
                                ).showSnackBar(SnackBar(content: Text('$e')));
                              }
                            },
                            icon: const Icon(
                              Icons.attach_file_rounded,
                              size: 18,
                            ),
                            label: Text(l10n.tr('attachReceipt')),
                          ),
                        ),
                      ],
                    ),
                    if (!_isVoided &&
                        (_existingType == 'income' ||
                            _existingType == 'expense')) ...[
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: WhatMashColors.debtFor(b),
                          side: BorderSide(
                            color: WhatMashColors.debtFor(
                              b,
                            ).withValues(alpha: 0.6),
                          ),
                        ),
                        onPressed: _saving ? null : _voidTransaction,
                        icon: const Icon(Icons.block_rounded, size: 18),
                        label: Text(l10n.tr('voidTransaction')),
                      ),
                    ],
                  ],
                  const SizedBox(height: 22),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: accentColor),
                    onPressed: (_saving || _isVoided) ? null : _save,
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

class _VoidReasonDialog extends StatefulWidget {
  const _VoidReasonDialog();

  @override
  State<_VoidReasonDialog> createState() => _VoidReasonDialogState();
}

class _VoidReasonDialogState extends State<_VoidReasonDialog> {
  final _formKey = GlobalKey<FormState>();
  final _reasonCtrl = TextEditingController();

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.of(context).pop(_reasonCtrl.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final b = Theme.of(context).brightness;

    return AlertDialog(
      title: Text(l10n.tr('voidTransaction')),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _reasonCtrl,
          autofocus: true,
          maxLines: 3,
          decoration: InputDecoration(
            labelText: l10n.tr('voidReason'),
            alignLabelWithHint: true,
          ),
          validator: (v) =>
              (v == null || v.trim().isEmpty) ? l10n.tr('requiredField') : null,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.tr('cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: WhatMashColors.debtFor(b),
          ),
          onPressed: _submit,
          child: Text(l10n.tr('confirm')),
        ),
      ],
    );
  }
}
