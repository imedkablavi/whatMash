import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/split_transaction_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class _SplitRowDraft {
  _SplitRowDraft({
    required this.categoryId,
    String initialAmount = '',
    String initialNotes = '',
  }) : amountController = TextEditingController(text: initialAmount),
       notesController = TextEditingController(text: initialNotes);

  int? categoryId;
  final TextEditingController amountController;
  final TextEditingController notesController;
  bool _disposed = false;

  int? get parsedAmountMinor =>
      MoneyFormatter.parseToMinor(amountController.text);

  bool get isValid {
    final amt = parsedAmountMinor;
    return categoryId != null && amt != null && amt > 0;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    amountController.dispose();
    notesController.dispose();
  }
}

class SplitAllocationSheet extends ConsumerStatefulWidget {
  const SplitAllocationSheet({
    super.key,
    required this.transactionId,
    required this.parentAmountMinor,
    required this.currency,
    required this.categories,
  });

  final int transactionId;
  final int parentAmountMinor;
  final CurrencyCode currency;
  final List<Category> categories;

  static Future<bool?> show(
    BuildContext context, {
    required int transactionId,
    required int parentAmountMinor,
    required CurrencyCode currency,
    required List<Category> categories,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => SplitAllocationSheet(
        transactionId: transactionId,
        parentAmountMinor: parentAmountMinor,
        currency: currency,
        categories: categories,
      ),
    );
  }

  @override
  ConsumerState<SplitAllocationSheet> createState() =>
      _SplitAllocationSheetState();
}

class _SplitAllocationSheetState extends ConsumerState<SplitAllocationSheet> {
  final List<_SplitRowDraft> _rows = [];
  final List<_SplitRowDraft> _retiredRows = [];
  bool _loading = true;
  bool _saving = false;
  bool _hasExisting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadExisting();
  }

  @override
  void dispose() {
    for (final row in _rows) {
      row.dispose();
    }
    for (final row in _retiredRows) {
      row.dispose();
    }
    super.dispose();
  }

  void _attachListeners(_SplitRowDraft draft) {
    draft.amountController.addListener(_onAmountChanged);
  }

  void _onAmountChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadExisting() async {
    try {
      final existing = await ref
          .read(splitTransactionRepoProvider)
          .getAllocationsForTransaction(widget.transactionId);
      if (!mounted) return;
      if (existing.isNotEmpty) {
        _hasExisting = true;
        for (final alloc in existing) {
          final draft = _SplitRowDraft(
            categoryId: alloc.categoryId,
            initialAmount: MoneyFormatter.formatForInput(alloc.amountMinor),
            initialNotes: alloc.notes ?? '',
          );
          _attachListeners(draft);
          _rows.add(draft);
        }
      } else {
        _addRow(
          categoryId: widget.categories.isNotEmpty
              ? widget.categories.first.id
              : null,
        );
        if (widget.categories.length > 1) {
          _addRow(categoryId: widget.categories[1].id);
        } else {
          _addRow(categoryId: null);
        }
      }
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _addRow({int? categoryId}) {
    final defaultCat =
        categoryId ??
        (widget.categories.isNotEmpty ? widget.categories.first.id : null);
    final draft = _SplitRowDraft(categoryId: defaultCat);
    _attachListeners(draft);
    setState(() => _rows.add(draft));
  }

  void _removeRow(int index) {
    if (_rows.length <= 1) return;
    final removed = _rows[index];
    removed.amountController.removeListener(_onAmountChanged);
    _retiredRows.add(removed);
    setState(() => _rows.removeAt(index));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      removed.dispose();
      _retiredRows.remove(removed);
    });
  }

  int get _allocatedSum {
    var total = 0;
    for (final row in _rows) {
      final amt = row.parsedAmountMinor;
      if (amt != null && amt > 0) {
        total += amt;
      }
    }
    return total;
  }

  int get _remaining => widget.parentAmountMinor - _allocatedSum;

  bool get _allRowsValid => _rows.isNotEmpty && _rows.every((r) => r.isValid);

  bool get _canSave =>
      !_saving && !_loading && _allRowsValid && _remaining == 0;

  Future<void> _save() async {
    if (!_canSave) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final inputs = _rows
          .map(
            (r) => SplitAllocationInput(
              categoryId: r.categoryId!,
              amountMinor: r.parsedAmountMinor!,
              notes: r.notesController.text,
            ),
          )
          .toList();

      await ref
          .read(splitTransactionRepoProvider)
          .saveAllocations(
            transactionId: widget.transactionId,
            allocations: inputs,
          );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _saving = false;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _clearSplits() async {
    if (_saving) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(splitTransactionRepoProvider)
          .clearAllocations(widget.transactionId);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _saving = false;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final balanced = _remaining == 0 && _allRowsValid;
    final balanceColor = balanced
        ? WhatMashColors.incomeFor(b)
        : (_remaining < 0
              ? WhatMashColors.expenseFor(b)
              : WhatMashColors.debtFor(b));

    return Padding(
      padding: EdgeInsetsDirectional.only(bottom: bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.tr('splitTransaction'),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.tr('splitAllocations'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  MoneyText(
                    amountMinor: widget.parentAmountMinor,
                    currency: widget.currency,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 8),
                  child: Column(
                    children: [
                      if (_error != null) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: WhatMashColors.expenseFor(
                              b,
                            ).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _error!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: WhatMashColors.expenseFor(b),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      for (var i = 0; i < _rows.length; i++) ...[
                        _SplitLineCard(
                          index: i,
                          draft: _rows[i],
                          categories: widget.categories,
                          currency: widget.currency,
                          canRemove: _rows.length > 1,
                          onCategoryChanged: (catId) =>
                              setState(() => _rows[i].categoryId = catId),
                          onRemove: () => _removeRow(i),
                          l10n: l10n,
                        ),
                        const SizedBox(height: 10),
                      ],
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          onPressed: _saving ? null : () => _addRow(),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: Text(l10n.tr('addSplitLine')),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  border: Border(
                    top: BorderSide(
                      color: theme.colorScheme.outlineVariant.withValues(
                        alpha: 0.5,
                      ),
                    ),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.isArabic
                                ? 'المجموع الموزع'
                                : 'Dağıtılan Toplam',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        MoneyText(
                          amountMinor: _allocatedSum,
                          currency: widget.currency,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.tr('splitRemaining'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: balanceColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        MoneyText(
                          amountMinor: _remaining,
                          currency: widget.currency,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: balanceColor,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsetsDirectional.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: balanceColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            balanced
                                ? Icons.check_circle_outline_rounded
                                : Icons.warning_amber_rounded,
                            size: 16,
                            color: balanceColor,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              balanced
                                  ? l10n.tr('splitBalanced')
                                  : l10n.tr('splitMismatchError'),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: balanceColor,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        if (_hasExisting) ...[
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: WhatMashColors.expenseFor(b),
                              ),
                              onPressed: _saving ? null : _clearSplits,
                              child: Text(l10n.tr('clearSplits')),
                            ),
                          ),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                          child: FilledButton(
                            onPressed: _canSave ? _save : null,
                            child: _saving
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Text(l10n.tr('save')),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SplitLineCard extends StatelessWidget {
  const _SplitLineCard({
    required this.index,
    required this.draft,
    required this.categories,
    required this.currency,
    required this.canRemove,
    required this.onCategoryChanged,
    required this.onRemove,
    required this.l10n,
  });

  final int index;
  final _SplitRowDraft draft;
  final List<Category> categories;
  final CurrencyCode currency;
  final bool canRemove;
  final ValueChanged<int?> onCategoryChanged;
  final VoidCallback onRemove;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedExists = categories.any((c) => c.id == draft.categoryId);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              children: [
                Text(
                  '#${index + 1}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const Spacer(),
                if (canRemove)
                  IconButton(
                    tooltip: l10n.tr('delete'),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    onPressed: onRemove,
                  ),
              ],
            ),
            DropdownButtonFormField<int>(
              initialValue: selectedExists ? draft.categoryId : null,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: l10n.tr('category'),
                isDense: true,
              ),
              items: [
                for (final cat in categories)
                  DropdownMenuItem(
                    value: cat.id,
                    child: Text(
                      localizedCategoryName(cat, l10n),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: onCategoryChanged,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: draft.amountController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: '${l10n.tr('amount')} (${currency.code})',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: draft.notesController,
                    decoration: InputDecoration(
                      labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
