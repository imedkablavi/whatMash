import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class BankFormScreen extends ConsumerStatefulWidget {
  const BankFormScreen({super.key, this.bankId});

  final int? bankId;

  @override
  ConsumerState<BankFormScreen> createState() => _BankFormScreenState();
}

class _BankFormScreenState extends ConsumerState<BankFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  String _type = 'bank';
  String _iconName = 'account_balance';
  String _colorHex = '#0F766E';
  bool _isActive = true;
  bool _loading = false;
  bool _saving = false;

  static const _bankTypes = [
    ('bank', 'typeBank'),
    ('cash', 'typeCash'),
    ('personal_wallet', 'typePersonalWallet'),
    ('other', 'typeOther'),
  ];

  static const _icons = [
    'account_balance',
    'account_balance_wallet',
    'wallet',
    'payments',
    'savings',
    'credit_card',
    'attach_money',
    'work',
  ];

  static const _colors = [
    '#0F766E',
    '#B91C1C', // Ziraat-like red
    '#1D4ED8', // Yapı Kredi-like blue
    '#CA8A04', // VakıfBank-like amber
    '#15803D',
    '#4338CA',
    '#7C3AED',
    '#334155',
  ];

  bool get _isEditing => widget.bankId != null;

  @override
  void initState() {
    super.initState();
    if (_isEditing) {
      _loadBank();
    }
  }

  Future<void> _loadBank() async {
    setState(() => _loading = true);
    final bank = await ref
        .read(bankAccountRepoProvider)
        .getBankById(widget.bankId!);
    if (!mounted) return;
    if (bank != null) {
      _nameCtrl.text = bank.name;
      _notesCtrl.text = bank.notes ?? '';
      _type = bank.type;
      _iconName = bank.iconName;
      _colorHex = bank.colorHex;
      _isActive = bank.isActive;
    }
    setState(() => _loading = false);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context);

    setState(() => _saving = true);
    try {
      final repo = ref.read(bankAccountRepoProvider);
      if (_isEditing) {
        await repo.updateBank(
          id: widget.bankId!,
          name: _nameCtrl.text.trim(),
          type: _type,
          iconName: _iconName,
          colorHex: _colorHex,
          notes: _notesCtrl.text.trim(),
          clearNotes: _notesCtrl.text.trim().isEmpty,
          isActive: _isActive,
        );
      } else {
        await repo.createBank(
          name: _nameCtrl.text.trim(),
          type: _type,
          iconName: _iconName,
          colorHex: _colorHex,
          notes: _notesCtrl.text.trim(),
          isActive: _isActive,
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
      await ref.read(bankAccountRepoProvider).deleteBank(widget.bankId!);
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
    final selectedColor = WhatMashColors.parseHex(_colorHex);

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? l10n.tr('editBank') : l10n.tr('addBank')),
        actions: [
          if (_isEditing)
            IconButton(
              tooltip: l10n.tr('delete'),
              icon: Icon(
                Icons.delete_outline_rounded,
                color: WhatMashColors.expenseFor(theme.brightness),
              ),
              onPressed: _saving ? null : _delete,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Center(
                    child: Container(
                      width: 68,
                      height: 68,
                      decoration: BoxDecoration(
                        color: selectedColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Icon(
                        iconFromName(_iconName),
                        color: selectedColor,
                        size: 34,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  TextFormField(
                    controller: _nameCtrl,
                    decoration: InputDecoration(
                      labelText: l10n.tr('bankName'),
                      prefixIcon: const Icon(Icons.account_balance_outlined),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? l10n.tr('requiredField')
                        : null,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l10n.tr('institutionType'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (value, key) in _bankTypes)
                        ChoiceChip(
                          label: Text(l10n.tr(key)),
                          selected: _type == value,
                          onSelected: (_) => setState(() => _type = value),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Text(
                    l10n.tr('icon'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final name in _icons)
                        InkWell(
                          onTap: () => setState(() => _iconName = name),
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              color: _iconName == name
                                  ? selectedColor.withValues(alpha: 0.18)
                                  : theme.colorScheme.surfaceContainerHighest
                                        .withValues(alpha: 0.45),
                              border: Border.all(
                                color: _iconName == name
                                    ? selectedColor
                                    : Colors.transparent,
                                width: 1.8,
                              ),
                            ),
                            child: Icon(
                              iconFromName(name),
                              color: _iconName == name
                                  ? selectedColor
                                  : theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Text(
                    l10n.tr('color'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final hex in _colors)
                        InkWell(
                          onTap: () => setState(() => _colorHex = hex),
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: WhatMashColors.parseHex(hex),
                              border: Border.all(
                                color: _colorHex == hex
                                    ? theme.colorScheme.onSurface
                                    : Colors.transparent,
                                width: 2.5,
                              ),
                            ),
                            child: _colorHex == hex
                                ? const Icon(
                                    Icons.check_rounded,
                                    color: Colors.white,
                                    size: 18,
                                  )
                                : null,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  TextFormField(
                    controller: _notesCtrl,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.tr('active')),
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
