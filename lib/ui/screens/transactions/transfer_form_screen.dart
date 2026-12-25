import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class TransferFormScreen extends ConsumerStatefulWidget {
  const TransferFormScreen({
    super.key,
    this.transferId,
    this.initialSourceAccountId,
  });

  final int? transferId;
  final int? initialSourceAccountId;

  @override
  ConsumerState<TransferFormScreen> createState() => _TransferFormScreenState();
}

class _TransferFormScreenState extends ConsumerState<TransferFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _sourceAmountCtrl = TextEditingController();
  final _destAmountCtrl = TextEditingController();
  final _rateCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _refCtrl = TextEditingController();

  int? _sourceAccountId;
  int? _destAccountId;
  DateTime _date = DateTime.now();
  TimeOfDay _time = TimeOfDay.now();

  bool _loading = true;
  bool _saving = false;
  bool _syncingFields = false;
  bool _invalidInitialSourceAccount = false;
  List<AccountWithBalance> _accounts = const [];

  bool get _isEditing => widget.transferId != null;

  List<AccountWithBalance> get _selectableAccounts => _isEditing
      ? _accounts
      : _accounts.where((a) => !a.account.isArchived).toList();

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    final accounts = await ref
        .read(bankAccountRepoProvider)
        .getAccountsWithBalances();

    if (_isEditing) {
      final transfers = await ref.read(transactionRepoProvider).getTransfers();
      final existing = transfers
          .where((t) => t.id == widget.transferId)
          .firstOrNull;
      if (existing != null) {
        _sourceAccountId = existing.sourceAccountId;
        _destAccountId = existing.destinationAccountId;
        _sourceAmountCtrl.text = MoneyFormatter.formatForInput(
          existing.sourceAmountMinor,
        );
        _destAmountCtrl.text = MoneyFormatter.formatForInput(
          existing.destinationAmountMinor,
        );
        if (existing.exchangeRate != null) {
          _rateCtrl.text = existing.exchangeRate!.toStringAsFixed(4);
        }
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
      if (widget.initialSourceAccountId != null) {
        final match = accounts
            .where(
              (a) =>
                  a.account.id == widget.initialSourceAccountId &&
                  !a.account.isArchived,
            )
            .firstOrNull;
        if (match != null) {
          _sourceAccountId = match.account.id;
          _invalidInitialSourceAccount = false;
        } else {
          // Never silently override a stale/invalid source account with another.
          _sourceAccountId = null;
          _invalidInitialSourceAccount = true;
        }
      } else {
        // Require explicit source account selection.
        _sourceAccountId = null;
        _invalidInitialSourceAccount = false;
      }
      // Require explicit destination account selection.
      _destAccountId = null;
    }

    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _sourceAmountCtrl.dispose();
    _destAmountCtrl.dispose();
    _rateCtrl.dispose();
    _descCtrl.dispose();
    _notesCtrl.dispose();
    _refCtrl.dispose();
    super.dispose();
  }

  AccountWithBalance? get _sourceAccount =>
      _accounts.where((a) => a.account.id == _sourceAccountId).firstOrNull;

  AccountWithBalance? get _destAccount =>
      _accounts.where((a) => a.account.id == _destAccountId).firstOrNull;

  String _accountOptionLabel(AccountWithBalance a) {
    final masked = a.account.maskedAccountNumber?.trim();
    final parts = <String>[
      a.bank.name,
      a.account.name,
      if (masked != null && masked.isNotEmpty) masked,
    ];
    return '${parts.join(' • ')} (${MoneyFormatter.format(a.currentBalanceMinor, a.currency)})';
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

  bool _isValidSelectedAccount(AccountWithBalance acc, int? expectedId) {
    CurrencyCode? resolvedCurrency;
    try {
      resolvedCurrency = CurrencyCode.fromCode(acc.account.currency);
    } catch (_) {
      resolvedCurrency = null;
    }
    return acc.account.id == expectedId &&
        acc.bank.id == acc.account.bankId &&
        !acc.account.isArchived &&
        resolvedCurrency != null &&
        acc.currency == resolvedCurrency;
  }

  bool get _isCrossCurrency {
    final s = _sourceAccount;
    final d = _destAccount;
    if (s == null || d == null) return false;
    return s.currency != d.currency;
  }

  double? _parseRate(String raw) {
    final cleaned = raw.trim().replaceAll(',', '.');
    if (cleaned.isEmpty) return null;
    final val = double.tryParse(cleaned);
    if (val == null || val <= 0 || !val.isFinite) return null;
    return val;
  }

  void _recalcDestFromRate() {
    if (_syncingFields || !_isCrossCurrency) return;
    final srcMinor = MoneyFormatter.parseToMinor(_sourceAmountCtrl.text);
    final rate = _parseRate(_rateCtrl.text);
    if (srcMinor == null || srcMinor <= 0 || rate == null) return;
    final dstMinor = (srcMinor * rate).round();
    _syncingFields = true;
    _destAmountCtrl.text = MoneyFormatter.formatForInput(dstMinor);
    _syncingFields = false;
  }

  void _recalcRateFromDest() {
    if (_syncingFields || !_isCrossCurrency) return;
    final srcMinor = MoneyFormatter.parseToMinor(_sourceAmountCtrl.text);
    final dstMinor = MoneyFormatter.parseToMinor(_destAmountCtrl.text);
    if (srcMinor == null ||
        srcMinor <= 0 ||
        dstMinor == null ||
        dstMinor <= 0) {
      return;
    }
    final rate = dstMinor / srcMinor;
    _syncingFields = true;
    _rateCtrl.text = rate.toStringAsFixed(4);
    _syncingFields = false;
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2015),
      lastDate: DateTime.now().add(const Duration(days: 365 * 5)),
    );
    if (picked != null && mounted) setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (picked != null && mounted) setState(() => _time = picked);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context);
    final src = _sourceAccount;
    final dst = _destAccount;
    if (src == null || dst == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('selectAccount'))));
      return;
    }
    if (!_isValidSelectedAccount(src, _sourceAccountId) ||
        !_isValidSelectedAccount(dst, _destAccountId)) {
      final hasArchived = src.account.isArchived || dst.account.isArchived;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            hasArchived
                ? l10n.tr('accountArchivedError')
                : l10n.tr('currencyMismatch'),
          ),
        ),
      );
      return;
    }
    if (src.account.id == dst.account.id) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('sameAccountError'))));
      return;
    }

    final srcAmountError = _validateAmountText(_sourceAmountCtrl.text, l10n);
    final srcMinor = MoneyFormatter.parseToMinor(_sourceAmountCtrl.text);
    if (srcAmountError != null || srcMinor == null || srcMinor <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(srcAmountError ?? l10n.tr('invalidAmount'))),
      );
      return;
    }

    int dstMinor = srcMinor;
    double? rate = 1.0;

    if (_isCrossCurrency) {
      final dstAmountError = _validateAmountText(_destAmountCtrl.text, l10n);
      final parsedDst = MoneyFormatter.parseToMinor(_destAmountCtrl.text);
      final parsedRate = _parseRate(_rateCtrl.text);
      if (dstAmountError != null && parsedDst == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(dstAmountError)));
        return;
      }
      if (parsedDst == null || parsedDst <= 0 || parsedRate == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.tr('exchangeRateRequired'))),
        );
        return;
      }
      dstMinor = parsedDst;
      rate = parsedRate;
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
        await repo.updateTransfer(
          id: widget.transferId!,
          sourceAccountId: src.account.id,
          destinationAccountId: dst.account.id,
          sourceAmountMinor: srcMinor,
          destinationAmountMinor: dstMinor,
          exchangeRate: rate,
          date: combinedDate,
          description: _descCtrl.text.trim(),
          notes: _notesCtrl.text.trim(),
          clearNotes: _notesCtrl.text.trim().isEmpty,
          reference: _refCtrl.text.trim(),
          clearReference: _refCtrl.text.trim().isEmpty,
        );
      } else {
        await repo.addTransfer(
          sourceAccountId: src.account.id,
          destinationAccountId: dst.account.id,
          sourceAmountMinor: srcMinor,
          destinationAmountMinor: dstMinor,
          exchangeRate: rate,
          date: combinedDate,
          description: _descCtrl.text.trim(),
          notes: _notesCtrl.text.trim(),
          reference: _refCtrl.text.trim(),
        );
      }
      if (!mounted) return;
      context.pop();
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
          .deleteTransfer(widget.transferId!);
      if (!mounted) return;
      context.pop();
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
    final transferColor = WhatMashColors.transferFor(b);
    final df = intl.DateFormat('dd/MM/yyyy');

    final selectableAccounts = _selectableAccounts;
    final src = _sourceAccount;
    final dst = _destAccount;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('transferMoney')),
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
          : selectableAccounts.length < 2
          ? EmptyStateView(
              icon: Icons.swap_horiz_rounded,
              title: l10n.tr('sameAccountError'),
              subtitle: _invalidInitialSourceAccount
                  ? l10n.tr('transferSourceAccountNotFoundWarning')
                  : l10n.tr('noAccountsYet'),
              actionLabel: l10n.tr('addAccount'),
              onAction: () => context.push('/accounts/new'),
            )
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_invalidInitialSourceAccount) ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: WhatMashColors.debtFor(
                          b,
                        ).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(14),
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
                            color: WhatMashColors.debtFor(b),
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              l10n.tr('transferSourceAccountNotFoundWarning'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: transferColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: transferColor.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          color: transferColor,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            l10n.tr('transferNotice'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<int>(
                    key: ValueKey('src_$_sourceAccountId'),
                    initialValue: _sourceAccountId,
                    isExpanded: true,
                    hint: Text(l10n.tr('selectSourceAccount')),
                    decoration: InputDecoration(
                      labelText: l10n.tr('sourceAccount'),
                      prefixIcon: const Icon(Icons.output_rounded),
                    ),
                    items: [
                      for (final a in selectableAccounts)
                        DropdownMenuItem<int>(
                          value: a.account.id,
                          child: Text(
                            _accountOptionLabel(a),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      setState(() {
                        _sourceAccountId = v;
                        if (v != null) _invalidInitialSourceAccount = false;
                      });
                      _recalcDestFromRate();
                    },
                    validator: (v) =>
                        v == null ? l10n.tr('selectSourceAccount') : null,
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    key: ValueKey('dst_$_destAccountId'),
                    initialValue: _destAccountId,
                    isExpanded: true,
                    hint: Text(l10n.tr('selectAccount')),
                    decoration: InputDecoration(
                      labelText: l10n.tr('destinationAccount'),
                      prefixIcon: const Icon(Icons.input_rounded),
                    ),
                    items: [
                      for (final a in selectableAccounts)
                        DropdownMenuItem<int>(
                          value: a.account.id,
                          child: Text(
                            _accountOptionLabel(a),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      setState(() {
                        _destAccountId = v;
                      });
                      _recalcDestFromRate();
                    },
                    validator: (v) {
                      if (v == null) return l10n.tr('selectAccount');
                      if (v == _sourceAccountId) {
                        return l10n.tr('sameAccountError');
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _sourceAmountCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    onChanged: (_) => _recalcDestFromRate(),
                    decoration: InputDecoration(
                      labelText: l10n.tr('sourceAmount'),
                      suffixText: src?.account.currency ?? '',
                      prefixIcon: const Icon(Icons.payments_outlined),
                    ),
                    validator: (v) => _validateAmountText(v, l10n),
                  ),
                  if (_isCrossCurrency && src != null && dst != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: WhatMashColors.debtFor(
                          b,
                        ).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        l10n.tr('crossCurrencyNotice'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _rateCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => _recalcDestFromRate(),
                      decoration: InputDecoration(
                        labelText: l10n.tr('exchangeRate'),
                        helperText:
                            '1 ${src.account.currency} = ? ${dst.account.currency}',
                        prefixIcon: const Icon(Icons.currency_exchange_rounded),
                      ),
                      validator: (v) {
                        if (!_isCrossCurrency) return null;
                        if (_parseRate(v ?? '') == null) {
                          return l10n.tr('invalidNumber');
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _destAmountCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => _recalcRateFromDest(),
                      decoration: InputDecoration(
                        labelText: l10n.tr('destinationAmount'),
                        suffixText: dst.account.currency,
                        prefixIcon: const Icon(Icons.savings_outlined),
                      ),
                      validator: (v) {
                        if (!_isCrossCurrency) return null;
                        return _validateAmountText(v, l10n);
                      },
                    ),
                  ],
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
                  const SizedBox(height: 22),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: transferColor,
                    ),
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
                        : const Icon(Icons.swap_horiz_rounded),
                    label: Text(l10n.tr('save')),
                  ),
                ],
              ),
            ),
    );
  }
}
