import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class PendingSuggestionsScreen extends ConsumerStatefulWidget {
  const PendingSuggestionsScreen({super.key});

  @override
  ConsumerState<PendingSuggestionsScreen> createState() =>
      _PendingSuggestionsScreenState();
}

class _PendingSuggestionsScreenState
    extends ConsumerState<PendingSuggestionsScreen> {
  bool _draining = false;

  Future<void> _drain() async {
    if (_draining) return;
    setState(() => _draining = true);
    try {
      await ref.read(bankMonitoringServiceProvider).drainNativeEvents();
    } finally {
      if (mounted) setState(() => _draining = false);
    }
  }

  Future<void> _reject(PendingBankSuggestion item) async {
    final l10n = AppLocalizations.of(context);
    try {
      await ref.read(bankMonitoringServiceProvider).rejectSuggestion(item.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('suggestionRejected'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _approve(PendingBankSuggestion item) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ApproveSuggestionSheet(suggestion: item),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final pendingAsync = ref.watch(pendingSuggestionsProvider);
    final dateFmt = DateFormat('yyyy-MM-dd HH:mm');

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('pendingSuggestions')),
        actions: [
          IconButton(
            tooltip: l10n.isTurkish ? 'Yenile' : 'تحديث',
            onPressed: _draining ? null : _drain,
            icon: _draining
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: pendingAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('${l10n.tr('error')}: $err')),
        data: (items) {
          if (items.isEmpty) {
            return RefreshIndicator(
              onRefresh: _drain,
              child: ListView(
                children: [
                  SizedBox(
                    height: MediaQuery.of(context).size.height * 0.65,
                    child: EmptyStateView(
                      icon: Icons.mark_email_read_outlined,
                      title: l10n.tr('noPendingSuggestions'),
                    ),
                  ),
                ],
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: _drain,
            child: ListView.separated(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 32),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, idx) {
                final item = items[idx];
                final dir = item.suggestedDirection;
                final isIncome = dir == 'income';
                final isExpense = dir == 'expense';
                final dirColor = isIncome
                    ? WhatMashColors.incomeFor(brightness)
                    : (isExpense
                          ? WhatMashColors.expenseFor(brightness)
                          : WhatMashColors.debtFor(brightness));
                final dirLabel = isIncome
                    ? l10n.tr('income')
                    : (isExpense
                          ? l10n.tr('expense')
                          : l10n.tr('directionUnknown'));
                final detectedCurr = CurrencyCode.tryParse(item.currency);

                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsetsDirectional.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    item.sourceType == 'sms'
                                        ? Icons.sms_outlined
                                        : Icons.notifications_outlined,
                                    size: 13,
                                    color: theme.colorScheme.primary,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    item.sourceType == 'sms'
                                        ? 'SMS'
                                        : 'Notification',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: theme.colorScheme.primary,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                item.senderIdentifier,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsetsDirectional.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: dirColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                dirLabel,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: dirColor,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          dateFmt.format(item.receivedAt),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            item.snippet,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        if (item.amountMinor != null &&
                            detectedCurr != null) ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Text(
                                '${l10n.tr('amount')}: ',
                                style: theme.textTheme.labelMedium,
                              ),
                              MoneyText(
                                amountMinor: item.amountMinor!,
                                currency: detectedCurr,
                                showCode: true,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color: dirColor,
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: WhatMashColors.expenseFor(
                                    brightness,
                                  ),
                                  minimumSize: const Size(0, 42),
                                ),
                                onPressed: () => _reject(item),
                                icon: const Icon(Icons.close_rounded, size: 18),
                                label: Text(l10n.tr('reject')),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 42),
                                ),
                                onPressed: () => _approve(item),
                                icon: const Icon(Icons.check_rounded, size: 18),
                                label: Text(l10n.tr('approve')),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

class _ApproveSuggestionSheet extends ConsumerStatefulWidget {
  const _ApproveSuggestionSheet({required this.suggestion});

  final PendingBankSuggestion suggestion;

  @override
  ConsumerState<_ApproveSuggestionSheet> createState() =>
      _ApproveSuggestionSheetState();
}

class _ApproveSuggestionSheetState
    extends ConsumerState<_ApproveSuggestionSheet> {
  final _formKey = GlobalKey<FormState>();
  late String _direction;
  late CurrencyCode _currency;
  late final TextEditingController _amountController;
  late final TextEditingController _descriptionController;
  int? _accountId;
  int? _categoryId;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final s = widget.suggestion;
    _direction = s.suggestedDirection == 'income' ? 'income' : 'expense';
    _currency = CurrencyCode.tryParse(s.currency) ?? CurrencyCode.tryCurrency;
    _amountController = TextEditingController(
      text: s.amountMinor != null
          ? MoneyFormatter.formatForInput(s.amountMinor!)
          : '',
    );
    _descriptionController = TextEditingController(text: s.snippet);
    _accountId = s.accountId;
  }

  @override
  void dispose() {
    _amountController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context);
    if (!_formKey.currentState!.validate()) return;
    if (_accountId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('noAccountsYet'))));
      return;
    }

    final amountMinor = MoneyFormatter.parseToMinor(_amountController.text)!;
    setState(() => _submitting = true);
    try {
      await ref
          .read(bankMonitoringServiceProvider)
          .approveSuggestion(
            suggestionId: widget.suggestion.id,
            accountId: _accountId!,
            direction: _direction,
            amountMinor: amountMinor,
            currency: _currency,
            categoryId: _categoryId,
            description: _descriptionController.text.trim(),
            date: widget.suggestion.receivedAt,
          );
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('suggestionApproved'))));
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
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final accountsAsync = ref.watch(activeAccountsWithBalancesProvider);
    final catsAsync = _direction == 'income'
        ? ref.watch(incomeCategoriesProvider)
        : ref.watch(expenseCategoriesProvider);

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        16,
        0,
        16,
        MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.tr('approve'),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'expense',
                    label: Text(l10n.tr('expense')),
                  ),
                  ButtonSegment(
                    value: 'income',
                    label: Text(l10n.tr('income')),
                  ),
                ],
                selected: {_direction},
                onSelectionChanged: (sel) {
                  setState(() {
                    _direction = sel.first;
                    _categoryId = null;
                  });
                },
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      controller: _amountController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: l10n.tr('amount'),
                        prefixText: '${_currency.symbol} ',
                      ),
                      validator: (v) {
                        final minor = MoneyFormatter.parseToMinor(v ?? '');
                        if (minor == null || minor <= 0) {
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
                            (c) =>
                                DropdownMenuItem(value: c, child: Text(c.code)),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v == null) return;
                        setState(() {
                          _currency = v;
                          _accountId = null;
                        });
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              accountsAsync.when(
                loading: () => const LinearProgressIndicator(),
                error: (_, _) => Text(l10n.tr('error')),
                data: (accounts) {
                  final matching = accounts
                      .where((a) => a.currency == _currency)
                      .toList();
                  if (matching.isEmpty) {
                    return Text(
                      l10n.tr('noAccountsYet'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: WhatMashColors.expenseFor(theme.brightness),
                      ),
                    );
                  }
                  final effective =
                      matching.any((a) => a.account.id == _accountId)
                      ? _accountId
                      : matching.first.account.id;
                  if (_accountId != effective) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) setState(() => _accountId = effective);
                    });
                  }
                  return DropdownButtonFormField<int>(
                    initialValue: effective,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: l10n.tr('account')),
                    items: matching
                        .map(
                          (a) => DropdownMenuItem<int>(
                            value: a.account.id,
                            child: Text(
                              '${a.bank.name} — ${a.account.name}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setState(() => _accountId = v),
                  );
                },
              ),
              const SizedBox(height: 12),
              catsAsync.when(
                loading: () => const SizedBox.shrink(),
                error: (_, _) => const SizedBox.shrink(),
                data: (cats) => DropdownButtonFormField<int?>(
                  initialValue: cats.any((c) => c.id == _categoryId)
                      ? _categoryId
                      : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText:
                        '${l10n.tr('category')} (${l10n.tr('optional')})',
                  ),
                  items: [
                    DropdownMenuItem<int?>(
                      value: null,
                      child: Text(l10n.tr('none')),
                    ),
                    ...cats.map(
                      (c) => DropdownMenuItem<int?>(
                        value: c.id,
                        child: Text(
                          localizedCategoryName(c, l10n),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (v) => setState(() => _categoryId = v),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _descriptionController,
                maxLines: 2,
                decoration: InputDecoration(labelText: l10n.tr('description')),
              ),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: _submitting ? null : _submit,
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(l10n.tr('confirm')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
