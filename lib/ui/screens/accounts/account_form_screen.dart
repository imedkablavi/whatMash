import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';

class AccountFormScreen extends ConsumerStatefulWidget {
  const AccountFormScreen({super.key, this.accountId, this.initialBankId});

  final int? accountId;
  final int? initialBankId;

  @override
  ConsumerState<AccountFormScreen> createState() => _AccountFormScreenState();
}

class _AccountFormScreenState extends ConsumerState<AccountFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _openingCtrl = TextEditingController(text: '0.00');
  final _maskedNumberCtrl = TextEditingController();
  final _identifierCtrl = TextEditingController();
  final _descCtrl = TextEditingController();

  int? _bankId;
  String _accountType = 'current';
  CurrencyCode _currency = CurrencyCode.tryCurrency;
  DateTime? _openingBalanceDate;
  String _openingBalanceSource = 'manual';
  bool _isActive = true;
  bool _currencyLocked = false;
  bool _bankLocked = false;
  bool _loading = true;
  bool _saving = false;
  List<Bank> _banks = const [];

  static const _accountTypes = [
    ('current', 'accCurrent'),
    ('savings', 'accSavings'),
    ('wallet', 'accWallet'),
    ('cash', 'accCash'),
    ('credit_card', 'accCreditCard'),
    ('other', 'accOther'),
  ];

  static const _openingBalanceSources = [
    ('manual', 'sourceManualEntry'),
    ('bank_confirmed', 'sourceBankConfirmed'),
    ('inferred_statement', 'sourceInferredStatement'),
  ];

  bool get _isEditing => widget.accountId != null;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    final bankRepo = ref.read(bankAccountRepoProvider);
    final banks = await bankRepo.getBanks();

    if (_isEditing) {
      final account = await bankRepo.getAccountById(widget.accountId!);
      if (account != null) {
        _bankId = account.bankId;
        _nameCtrl.text = account.name;
        _accountType = account.accountType;
        _currency = CurrencyCode.fromCode(account.currency);
        _openingCtrl.text = MoneyFormatter.formatForInput(
          account.openingBalanceMinor,
        );
        _openingBalanceDate = account.openingBalanceDate;
        _openingBalanceSource = account.openingBalanceSource;
        _maskedNumberCtrl.text = account.maskedAccountNumber ?? '';
        _identifierCtrl.text = account.accountIdentifier ?? '';
        _descCtrl.text = account.description ?? '';
        _isActive = account.isActive;

        _currencyLocked = await bankRepo.hasCurrencyLockedRecords(account.id);
        _bankLocked = await bankRepo.hasFinancialHistory(account.id);
      }
    } else {
      if (widget.initialBankId != null &&
          banks.any((b) => b.id == widget.initialBankId)) {
        _bankId = widget.initialBankId;
      } else if (banks.isNotEmpty) {
        _bankId = banks.first.id;
      }
    }

    if (!mounted) return;
    setState(() {
      _banks = banks;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _openingCtrl.dispose();
    _maskedNumberCtrl.dispose();
    _identifierCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickOpeningBalanceDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final rawInitial = _openingBalanceDate != null
        ? DateTime(
            _openingBalanceDate!.year,
            _openingBalanceDate!.month,
            _openingBalanceDate!.day,
          )
        : today;
    final initial = rawInitial.isAfter(today) ? today : rawInitial;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: today,
    );
    if (picked != null && mounted) {
      setState(() => _openingBalanceDate = picked);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context);

    if (_bankId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('selectBank'))));
      return;
    }

    final openingMinor = MoneyFormatter.parseToMinor(
      _openingCtrl.text.trim().isEmpty ? '0' : _openingCtrl.text,
      allowNegative: true,
    );
    if (openingMinor == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('invalidNumber'))));
      return;
    }

    if (_openingBalanceDate != null) {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final effectiveDay = DateTime(
        _openingBalanceDate!.year,
        _openingBalanceDate!.month,
        _openingBalanceDate!.day,
      );
      if (effectiveDay.isAfter(today)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.tr('futureOpeningBalanceDateError'))),
        );
        return;
      }
    }

    setState(() => _saving = true);
    try {
      final repo = ref.read(bankAccountRepoProvider);
      if (_isEditing) {
        final masked = _maskedNumberCtrl.text.trim();
        final identifier = _identifierCtrl.text.trim();
        await repo.updateAccount(
          id: widget.accountId!,
          bankId: _bankLocked ? null : _bankId,
          name: _nameCtrl.text.trim(),
          accountType: _accountType,
          currency: _currencyLocked ? null : _currency,
          openingBalanceMinor: openingMinor,
          maskedAccountNumber: masked,
          clearMaskedAccountNumber: masked.isEmpty,
          accountIdentifier: identifier,
          clearAccountIdentifier: identifier.isEmpty,
          description: _descCtrl.text.trim(),
          clearDescription: _descCtrl.text.trim().isEmpty,
          isActive: _isActive,
        );
        await repo.updateOpeningBalance(
          accountId: widget.accountId!,
          openingBalanceMinor: openingMinor,
          openingBalanceDate: _openingBalanceDate,
          clearOpeningBalanceDate: _openingBalanceDate == null,
          source: _openingBalanceSource,
        );
      } else {
        final masked = _maskedNumberCtrl.text.trim();
        final identifier = _identifierCtrl.text.trim();
        await repo.createAccount(
          bankId: _bankId!,
          name: _nameCtrl.text.trim(),
          accountType: _accountType,
          currency: _currency,
          openingBalanceMinor: openingMinor,
          openingBalanceDate: _openingBalanceDate,
          openingBalanceSource: _openingBalanceSource,
          maskedAccountNumber: masked.isEmpty ? null : masked,
          accountIdentifier: identifier.isEmpty ? null : identifier,
          description: _descCtrl.text.trim(),
          isActive: _isActive,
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
      final message = switch (e.code) {
        'future_opening_balance_date' => l10n.tr(
          'futureOpeningBalanceDateError',
        ),
        'account_bank_locked' => l10n.tr('bankLockedNote'),
        _ => e.message,
      };
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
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

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isEditing ? l10n.tr('editAccount') : l10n.tr('addAccount'),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _banks.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(l10n.tr('noBanksHint'), textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () async {
                        await context.push('/accounts/bank/new');
                        if (mounted) {
                          setState(() => _loading = true);
                          await _loadData();
                        }
                      },
                      icon: const Icon(Icons.add),
                      label: Text(l10n.tr('addBank')),
                    ),
                  ],
                ),
              ),
            )
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  DropdownButtonFormField<int>(
                    key: ValueKey(_bankId),
                    initialValue: _bankId,
                    decoration: InputDecoration(
                      labelText: l10n.tr('bank'),
                      prefixIcon: const Icon(Icons.account_balance_rounded),
                    ),
                    items: [
                      for (final bank in _banks)
                        DropdownMenuItem<int>(
                          value: bank.id,
                          child: Text(bank.name),
                        ),
                    ],
                    onChanged: _bankLocked
                        ? null
                        : (v) => setState(() => _bankId = v),
                    validator: (v) =>
                        v == null ? l10n.tr('requiredField') : null,
                  ),
                  if (_bankLocked) ...[
                    const SizedBox(height: 6),
                    Text(
                      l10n.tr('bankLockedNote'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _nameCtrl,
                    decoration: InputDecoration(
                      labelText: l10n.tr('accountName'),
                      prefixIcon: const Icon(Icons.credit_card_rounded),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? l10n.tr('requiredField')
                        : null,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l10n.tr('accountType'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (value, key) in _accountTypes)
                        ChoiceChip(
                          avatar: value == 'credit_card'
                              ? const Icon(Icons.credit_card_rounded, size: 16)
                              : null,
                          label: Text(l10n.tr(key)),
                          selected: _accountType == value,
                          onSelected: (_) =>
                              setState(() => _accountType = value),
                        ),
                    ],
                  ),
                  if (_accountType == 'credit_card') ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsetsDirectional.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.secondaryContainer.withValues(
                          alpha: 0.45,
                        ),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: theme.colorScheme.secondary.withValues(
                            alpha: 0.35,
                          ),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 18,
                            color: theme.colorScheme.secondary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              l10n.tr('creditCardLiabilityNote'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    l10n.tr('currency'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<CurrencyCode>(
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
                    onSelectionChanged: _currencyLocked
                        ? null
                        : (s) => setState(() => _currency = s.first),
                  ),
                  if (_currencyLocked) ...[
                    const SizedBox(height: 6),
                    Text(
                      l10n.tr('protectedEntityDelete'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _openingCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: InputDecoration(
                      labelText: l10n.tr('openingBalance'),
                      prefixIcon: const Icon(Icons.savings_outlined),
                      suffixText: _currency.code,
                    ),
                    validator: (v) {
                      final raw = v?.trim() ?? '';
                      if (raw.isEmpty) return null;
                      if (MoneyFormatter.parseToMinor(
                            raw,
                            allowNegative: true,
                          ) ==
                          null) {
                        return l10n.tr('invalidNumber');
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _pickOpeningBalanceDate,
                          icon: const Icon(
                            Icons.event_available_outlined,
                            size: 18,
                          ),
                          label: Text(
                            _openingBalanceDate != null
                                ? '${l10n.tr('openingBalanceDate')}: ${intl.DateFormat('dd/MM/yyyy').format(_openingBalanceDate!)}'
                                : '${l10n.tr('openingBalanceDate')} (${l10n.tr('optional')})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      if (_openingBalanceDate != null) ...[
                        const SizedBox(width: 8),
                        IconButton.outlined(
                          tooltip: l10n.tr('reset'),
                          icon: const Icon(Icons.clear_rounded, size: 18),
                          onPressed: () =>
                              setState(() => _openingBalanceDate = null),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    l10n.tr('openingBalanceSource'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (value, key) in _openingBalanceSources)
                        ChoiceChip(
                          label: Text(l10n.tr(key)),
                          selected: _openingBalanceSource == value,
                          onSelected: (_) =>
                              setState(() => _openingBalanceSource = value),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _maskedNumberCtrl,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      labelText: l10n.tr('maskedAccountNumber'),
                      prefixIcon: const Icon(Icons.pin_outlined),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _identifierCtrl,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      labelText: l10n.tr('accountIdentifierOptional'),
                      helperText: l10n.tr('accountIdentifierHint'),
                      helperMaxLines: 2,
                      prefixIcon: const Icon(Icons.badge_outlined),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _descCtrl,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText:
                          '${l10n.tr('description')} (${l10n.tr('optional')})',
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.tr('accountActive')),
                    value: _isActive,
                    onChanged: (v) => setState(() => _isActive = v),
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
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
