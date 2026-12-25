import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/debt_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class DebtDetailScreen extends ConsumerWidget {
  const DebtDetailScreen({super.key, required this.debtId});

  final int debtId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final summariesAsync = ref.watch(debtSummariesProvider);

    return summariesAsync.when(
      loading: () => Scaffold(
        appBar: AppBar(title: Text(l10n.tr('debtDetails'))),
        body: const Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        appBar: AppBar(title: Text(l10n.tr('debtDetails'))),
        body: Center(child: Text('${l10n.tr('error')}: $err')),
      ),
      data: (summaries) {
        DebtSummary? summary;
        for (final s in summaries) {
          if (s.debt.id == debtId) {
            summary = s;
            break;
          }
        }
        if (summary == null) {
          return Scaffold(
            appBar: AppBar(title: Text(l10n.tr('debtDetails'))),
            body: EmptyStateView(
              icon: Icons.search_off_rounded,
              title: l10n.tr('empty'),
            ),
          );
        }

        final item = summary;
        final debt = item.debt;
        final isOwedByMe = debt.direction == 'owed_by_me';
        final accentColor = isOwedByMe
            ? WhatMashColors.debtFor(brightness)
            : WhatMashColors.incomeFor(brightness);
        final statusColor = _statusColor(debt.status, brightness);
        final dateFmt = DateFormat('yyyy-MM-dd');
        final unpaidInstallments = item.installments
            .where((i) => i.amountMinor - i.paidMinor > 0)
            .toList();

        return Scaffold(
          appBar: AppBar(
            title: Text(l10n.tr('debtDetails')),
            actions: [
              IconButton(
                tooltip: l10n.tr('edit'),
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => context.push('/debts/${debt.id}/edit'),
              ),
              IconButton(
                tooltip: l10n.tr('delete'),
                icon: Icon(
                  Icons.delete_outline_rounded,
                  color: WhatMashColors.expenseFor(brightness),
                ),
                onPressed: () => _handleDelete(context, ref, debt.id),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 32),
            children: [
              // Hero Summary Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(11),
                            decoration: BoxDecoration(
                              color: accentColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Icon(
                              isOwedByMe
                                  ? Icons.call_made_rounded
                                  : Icons.call_received_rounded,
                              color: accentColor,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  debt.counterparty,
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                Text(
                                  isOwedByMe
                                      ? l10n.tr('owedByMe')
                                      : l10n.tr('owedToMe'),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsetsDirectional.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              _statusLabel(debt.status, l10n),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: statusColor,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(
                            child: _MetricBlock(
                              label: l10n.tr('principal'),
                              amountMinor: debt.principalMinor,
                              currency: item.currency,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _MetricBlock(
                              label: l10n.tr('paidAmount'),
                              amountMinor: item.paidMinor,
                              currency: item.currency,
                              color: WhatMashColors.incomeFor(brightness),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _MetricBlock(
                              label: l10n.tr('remainingBalance'),
                              amountMinor: item.remainingMinor,
                              currency: item.currency,
                              color: item.remainingMinor > 0
                                  ? accentColor
                                  : WhatMashColors.incomeFor(brightness),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: LinearProgressIndicator(
                          value: item.progress.clamp(0.0, 1.0),
                          minHeight: 10,
                          backgroundColor:
                              theme.colorScheme.surfaceContainerHighest,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            debt.status == 'paid'
                                ? WhatMashColors.incomeFor(brightness)
                                : accentColor,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 14,
                        runSpacing: 8,
                        children: [
                          _InfoTag(
                            icon: Icons.currency_exchange_rounded,
                            text: item.currency.code,
                          ),
                          if (debt.dueDate != null)
                            _InfoTag(
                              icon: Icons.event_rounded,
                              text:
                                  '${l10n.tr('dueDate')}: ${dateFmt.format(debt.dueDate!)}',
                            ),
                          if (item.linkedAccount != null)
                            _InfoTag(
                              icon: Icons.account_balance_outlined,
                              text:
                                  '${item.linkedBank?.name ?? ''} — ${item.linkedAccount!.name}',
                            ),
                        ],
                      ),
                      if (debt.description.trim().isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          debt.description,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ],
                      if (debt.notes != null &&
                          debt.notes!.trim().isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          debt.notes!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // Action buttons when remaining > 0
              if (item.remainingMinor > 0) ...[
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: () => _showPaymentSheet(context, ref, item),
                  icon: const Icon(Icons.payments_outlined),
                  label: Text(
                    isOwedByMe
                        ? l10n.tr('recordPayment')
                        : l10n.tr('recordCollection'),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (unpaidInstallments.length > 1) ...[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _showMultiInstallmentSheet(
                            context,
                            ref,
                            item,
                            unpaidInstallments,
                          ),
                          icon: const Icon(Icons.checklist_rounded, size: 18),
                          label: Text(
                            l10n.tr('payMultiple'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () =>
                            _showAdjustmentSheet(context, ref, item),
                        icon: const Icon(Icons.tune_rounded, size: 18),
                        label: Text(
                          l10n.tr('manualAdjustment'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
              ],

              // Installments Schedule
              if (item.installments.isNotEmpty) ...[
                const SizedBox(height: 22),
                SectionHeader(
                  title:
                      '${l10n.tr('installments')} (${item.installments.length})',
                ),
                const SizedBox(height: 8),
                ...item.installments.map((inst) {
                  final instRemaining = inst.amountMinor - inst.paidMinor;
                  final isPaid = instRemaining <= 0;
                  final instStatusColor = _statusColor(inst.status, brightness);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        l10n.trParams('installmentNumber', {
                                          'n': '${inst.installmentNumber}',
                                        }),
                                        style: theme.textTheme.titleSmall
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                      const SizedBox(width: 8),
                                      Container(
                                        padding:
                                            const EdgeInsetsDirectional.symmetric(
                                              horizontal: 8,
                                              vertical: 2,
                                            ),
                                        decoration: BoxDecoration(
                                          color: instStatusColor.withValues(
                                            alpha: 0.14,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                        ),
                                        child: Text(
                                          _statusLabel(inst.status, l10n),
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: instStatusColor,
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    dateFmt.format(inst.dueDate),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Wrap(
                                    spacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      MoneyText(
                                        amountMinor: inst.amountMinor,
                                        currency: item.currency,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                      if (inst.paidMinor > 0 && !isPaid)
                                        Text(
                                          '${l10n.tr('paidAmount')}: ${MoneyFormatter.format(inst.paidMinor, item.currency)}',
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: WhatMashColors.incomeFor(
                                                  brightness,
                                                ),
                                              ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            if (!isPaid && item.remainingMinor > 0)
                              FilledButton.tonal(
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 40),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ),
                                ),
                                onPressed: () => _showPaymentSheet(
                                  context,
                                  ref,
                                  item,
                                  targetInstallment: inst,
                                ),
                                child: Text(l10n.isTurkish ? 'Öde' : 'دفع'),
                              )
                            else
                              Icon(
                                Icons.check_circle_rounded,
                                color: WhatMashColors.incomeFor(brightness),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ],

              // Payment History Audit Trail
              const SizedBox(height: 22),
              SectionHeader(title: l10n.tr('paymentHistory')),
              const SizedBox(height: 8),
              if (item.payments.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Center(
                      child: Text(
                        l10n.tr('noPaymentsYet'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                )
              else
                ...item.payments.map((payment) {
                  final kindColor = switch (payment.paymentKind) {
                    'cash_payment' => WhatMashColors.incomeFor(brightness),
                    'adjustment' => WhatMashColors.transferFor(brightness),
                    'settlement' => WhatMashColors.debtFor(brightness),
                    _ => theme.colorScheme.primary,
                  };
                  final kindLabel = switch (payment.paymentKind) {
                    'cash_payment' => l10n.tr('kindCashPayment'),
                    'adjustment' => l10n.tr('kindAdjustment'),
                    'settlement' => l10n.tr('kindSettlement'),
                    _ => payment.paymentKind,
                  };
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Card(
                      child: ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: kindColor.withValues(alpha: 0.14),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            payment.paymentKind == 'cash_payment'
                                ? Icons.payments_rounded
                                : Icons.history_edu_rounded,
                            color: kindColor,
                            size: 20,
                          ),
                        ),
                        title: Text(
                          kindLabel,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(dateFmt.format(payment.paymentDate)),
                            if (payment.notes != null &&
                                payment.notes!.trim().isNotEmpty)
                              Text(
                                payment.notes!,
                                style: theme.textTheme.bodySmall,
                              ),
                          ],
                        ),
                        trailing: MoneyText(
                          amountMinor: payment.amountMinor,
                          currency: CurrencyCode.fromCode(payment.currency),
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: kindColor,
                          ),
                        ),
                      ),
                    ),
                  );
                }),
            ],
          ),
        );
      },
    );
  }

  Future<void> _handleDelete(
    BuildContext context,
    WidgetRef ref,
    int id,
  ) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(context);
    if (!confirmed || !context.mounted) return;

    try {
      await ref.read(debtRepoProvider).deleteDebt(id);
      if (!context.mounted) return;
      context.pop();
    } on ProtectedEntityException {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('protectedEntityDelete'))));
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _showPaymentSheet(
    BuildContext context,
    WidgetRef ref,
    DebtSummary summary, {
    DebtInstallment? targetInstallment,
  }) async {
    final idempotencyKey =
        'pay_${summary.debt.id}_${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(999999)}';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _RecordPaymentSheet(
        summary: summary,
        targetInstallment: targetInstallment,
        idempotencyKey: idempotencyKey,
      ),
    );
  }

  Future<void> _showMultiInstallmentSheet(
    BuildContext context,
    WidgetRef ref,
    DebtSummary summary,
    List<DebtInstallment> unpaid,
  ) async {
    final idempotencyPrefix =
        'multi_${summary.debt.id}_${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(999999)}';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _MultiInstallmentSheet(
        summary: summary,
        unpaidInstallments: unpaid,
        idempotencyPrefix: idempotencyPrefix,
      ),
    );
  }

  Future<void> _showAdjustmentSheet(
    BuildContext context,
    WidgetRef ref,
    DebtSummary summary,
  ) async {
    final idempotencyKey =
        'adj_${summary.debt.id}_${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(999999)}';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ManualAdjustmentSheet(
        summary: summary,
        idempotencyKey: idempotencyKey,
      ),
    );
  }
}

class _RecordPaymentSheet extends ConsumerStatefulWidget {
  const _RecordPaymentSheet({
    required this.summary,
    required this.idempotencyKey,
    this.targetInstallment,
  });

  final DebtSummary summary;
  final DebtInstallment? targetInstallment;
  final String idempotencyKey;

  @override
  ConsumerState<_RecordPaymentSheet> createState() =>
      _RecordPaymentSheetState();
}

class _RecordPaymentSheetState extends ConsumerState<_RecordPaymentSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountController;
  final _notesController = TextEditingController();
  DateTime _paymentDate = DateTime.now();
  int? _accountId;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final defaultMinor = widget.targetInstallment != null
        ? (widget.targetInstallment!.amountMinor -
              widget.targetInstallment!.paidMinor)
        : widget.summary.remainingMinor;
    _amountController = TextEditingController(
      text: MoneyFormatter.formatForInput(defaultMinor),
    );
    _accountId = widget.summary.debt.linkedAccountId;
  }

  @override
  void dispose() {
    _amountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final accountsAsync = ref.watch(activeAccountsWithBalancesProvider);
    final isOwedByMe = widget.summary.debt.direction == 'owed_by_me';
    final dateFmt = DateFormat('yyyy-MM-dd');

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
                widget.targetInstallment != null
                    ? '${l10n.tr('payInstallment')} — ${l10n.trParams('installmentNumber', {'n': '${widget.targetInstallment!.installmentNumber}'})}'
                    : (isOwedByMe
                          ? l10n.tr('recordPayment')
                          : l10n.tr('recordCollection')),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _amountController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: l10n.tr('amount'),
                  prefixText: '${widget.summary.currency.symbol} ',
                  helperText:
                      '${l10n.tr('remainingBalance')}: ${MoneyFormatter.format(widget.summary.remainingMinor, widget.summary.currency)}',
                ),
                validator: (val) {
                  final minor = MoneyFormatter.parseToMinor(val ?? '');
                  if (minor == null || minor <= 0) {
                    return l10n.tr('invalidAmount');
                  }
                  if (minor > widget.summary.remainingMinor) {
                    return l10n.isTurkish
                        ? 'Kalan bakiyeyi aşamaz'
                        : 'المبلغ يتجاوز المتبقي';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              accountsAsync.when(
                loading: () => const LinearProgressIndicator(),
                error: (_, _) => Text(l10n.tr('error')),
                data: (accounts) {
                  final matching = accounts
                      .where((a) => a.currency == widget.summary.currency)
                      .toList();
                  if (matching.isEmpty) {
                    return Text(
                      l10n.tr('noAccountsYet'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: WhatMashColors.expenseFor(theme.brightness),
                      ),
                    );
                  }
                  final effectiveId =
                      matching.any((a) => a.account.id == _accountId)
                      ? _accountId
                      : matching.first.account.id;
                  if (_accountId != effectiveId) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) setState(() => _accountId = effectiveId);
                    });
                  }
                  return DropdownButtonFormField<int>(
                    initialValue: effectiveId,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: l10n.tr('account')),
                    items: matching
                        .map(
                          (a) => DropdownMenuItem<int>(
                            value: a.account.id,
                            child: Text(
                              '${a.bank.name} — ${a.account.name} (${MoneyFormatter.format(a.currentBalanceMinor, a.currency)})',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setState(() => _accountId = v),
                    validator: (v) =>
                        v == null ? l10n.tr('requiredField') : null,
                  );
                },
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _paymentDate,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null) setState(() => _paymentDate = picked);
                },
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: l10n.tr('date'),
                    suffixIcon: const Icon(
                      Icons.calendar_today_rounded,
                      size: 18,
                    ),
                  ),
                  child: Text(dateFmt.format(_paymentDate)),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _notesController,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                ),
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

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context);
    if (!_formKey.currentState!.validate()) return;
    if (_accountId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('noAccountsYet'))));
      return;
    }

    final minor = MoneyFormatter.parseToMinor(_amountController.text)!;
    setState(() => _submitting = true);
    try {
      await ref
          .read(debtRepoProvider)
          .recordPayment(
            debtId: widget.summary.debt.id,
            amountMinor: minor,
            paymentDate: _paymentDate,
            paymentKind: 'cash_payment',
            installmentId: widget.targetInstallment?.id,
            accountId: _accountId,
            idempotencyKey: widget.idempotencyKey,
            notes: _notesController.text.trim(),
          );
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } on DuplicateOperationException {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('duplicatePayment'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}

class _MultiInstallmentSheet extends ConsumerStatefulWidget {
  const _MultiInstallmentSheet({
    required this.summary,
    required this.unpaidInstallments,
    required this.idempotencyPrefix,
  });

  final DebtSummary summary;
  final List<DebtInstallment> unpaidInstallments;
  final String idempotencyPrefix;

  @override
  ConsumerState<_MultiInstallmentSheet> createState() =>
      _MultiInstallmentSheetState();
}

class _MultiInstallmentSheetState
    extends ConsumerState<_MultiInstallmentSheet> {
  final Set<int> _selectedIds = {};
  final _notesController = TextEditingController();
  DateTime _paymentDate = DateTime.now();
  int? _accountId;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _accountId = widget.summary.debt.linkedAccountId;
  }

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  int get _selectedTotalMinor {
    var total = 0;
    for (final inst in widget.unpaidInstallments) {
      if (_selectedIds.contains(inst.id)) {
        total += inst.amountMinor - inst.paidMinor;
      }
    }
    return total;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final accountsAsync = ref.watch(activeAccountsWithBalancesProvider);
    final dateFmt = DateFormat('yyyy-MM-dd');

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        16,
        0,
        16,
        MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.tr('selectInstallments'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: widget.unpaidInstallments.length,
                itemBuilder: (context, idx) {
                  final inst = widget.unpaidInstallments[idx];
                  final rem = inst.amountMinor - inst.paidMinor;
                  return CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _selectedIds.contains(inst.id),
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          _selectedIds.add(inst.id);
                        } else {
                          _selectedIds.remove(inst.id);
                        }
                      });
                    },
                    title: Text(
                      l10n.trParams('installmentNumber', {
                        'n': '${inst.installmentNumber}',
                      }),
                    ),
                    subtitle: Text(dateFmt.format(inst.dueDate)),
                    secondary: MoneyText(
                      amountMinor: rem,
                      currency: widget.summary.currency,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  );
                },
              ),
            ),
            const Divider(),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  l10n.tr('amount'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                MoneyText(
                  amountMinor: _selectedTotalMinor,
                  currency: widget.summary.currency,
                  showCode: true,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: theme.colorScheme.primary,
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
                    .where((a) => a.currency == widget.summary.currency)
                    .toList();
                if (matching.isEmpty) {
                  return Text(l10n.tr('noAccountsYet'));
                }
                final effectiveId =
                    matching.any((a) => a.account.id == _accountId)
                    ? _accountId
                    : matching.first.account.id;
                if (_accountId != effectiveId) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) setState(() => _accountId = effectiveId);
                  });
                }
                return DropdownButtonFormField<int>(
                  initialValue: effectiveId,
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
            InkWell(
              onTap: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: _paymentDate,
                  firstDate: DateTime(2000),
                  lastDate: DateTime(2100),
                );
                if (picked != null) setState(() => _paymentDate = picked);
              },
              child: InputDecorator(
                decoration: InputDecoration(
                  labelText: l10n.tr('date'),
                  suffixIcon: const Icon(
                    Icons.calendar_today_rounded,
                    size: 18,
                  ),
                ),
                child: Text(dateFmt.format(_paymentDate)),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _notesController,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: (_submitting || _selectedIds.isEmpty) ? null : _submit,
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
    );
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context);
    if (_selectedIds.isEmpty || _accountId == null) return;
    setState(() => _submitting = true);
    try {
      await ref
          .read(debtRepoProvider)
          .payMultipleInstallments(
            debtId: widget.summary.debt.id,
            installmentIds: _selectedIds.toList(),
            accountId: _accountId!,
            paymentDate: _paymentDate,
            notes: _notesController.text.trim(),
            idempotencyPrefix: widget.idempotencyPrefix,
          );
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } on DuplicateOperationException {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('duplicatePayment'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}

class _ManualAdjustmentSheet extends ConsumerStatefulWidget {
  const _ManualAdjustmentSheet({
    required this.summary,
    required this.idempotencyKey,
  });

  final DebtSummary summary;
  final String idempotencyKey;

  @override
  ConsumerState<_ManualAdjustmentSheet> createState() =>
      _ManualAdjustmentSheetState();
}

class _ManualAdjustmentSheetState
    extends ConsumerState<_ManualAdjustmentSheet> {
  final _formKey = GlobalKey<FormState>();
  final _amountController = TextEditingController();
  final _notesController = TextEditingController();
  String _kind = 'adjustment';
  DateTime _paymentDate = DateTime.now();
  bool _submitting = false;

  @override
  void dispose() {
    _amountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final dateFmt = DateFormat('yyyy-MM-dd');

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
                l10n.tr('manualAdjustment'),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: WhatMashColors.debtFor(
                    brightness,
                  ).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.history_edu_rounded,
                      color: WhatMashColors.debtFor(brightness),
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.isTurkish
                            ? 'Bu işlem hesap bakiyesini değiştirmez; borç denetim kaydına yazılır.'
                            : 'هذه العملية لا تغيّر رصيد الحساب البنكي وتُحفظ في سجل التدقيق الخاص بالدين.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'adjustment',
                    label: Text(l10n.isTurkish ? 'Düzeltme' : 'تعديل'),
                  ),
                  ButtonSegment(
                    value: 'settlement',
                    label: Text(l10n.isTurkish ? 'Kapatma' : 'تسوية'),
                  ),
                ],
                selected: {_kind},
                onSelectionChanged: (sel) {
                  setState(() {
                    _kind = sel.first;
                    if (_kind == 'settlement') {
                      _amountController.text = MoneyFormatter.formatForInput(
                        widget.summary.remainingMinor,
                      );
                    }
                  });
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _amountController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: l10n.tr('amount'),
                  prefixText: '${widget.summary.currency.symbol} ',
                ),
                validator: (val) {
                  final minor = MoneyFormatter.parseToMinor(val ?? '');
                  if (minor == null || minor <= 0) {
                    return l10n.tr('invalidAmount');
                  }
                  if (minor > widget.summary.remainingMinor) {
                    return l10n.isTurkish
                        ? 'Kalan bakiyeyi aşamaz'
                        : 'المبلغ يتجاوز المتبقي';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _paymentDate,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null) setState(() => _paymentDate = picked);
                },
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: l10n.tr('date'),
                    suffixIcon: const Icon(
                      Icons.calendar_today_rounded,
                      size: 18,
                    ),
                  ),
                  child: Text(dateFmt.format(_paymentDate)),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _notesController,
                maxLines: 2,
                decoration: InputDecoration(labelText: l10n.tr('notes')),
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return l10n.tr('requiredField');
                  }
                  return null;
                },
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

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context);
    if (!_formKey.currentState!.validate()) return;
    final minor = MoneyFormatter.parseToMinor(_amountController.text)!;
    setState(() => _submitting = true);
    try {
      await ref
          .read(debtRepoProvider)
          .recordPayment(
            debtId: widget.summary.debt.id,
            amountMinor: minor,
            paymentDate: _paymentDate,
            paymentKind: _kind,
            idempotencyKey: widget.idempotencyKey,
            notes: _notesController.text.trim(),
          );
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } on DuplicateOperationException {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('duplicatePayment'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}

class _MetricBlock extends StatelessWidget {
  const _MetricBlock({
    required this.label,
    required this.amountMinor,
    required this.currency,
    this.color,
  });

  final String label;
  final int amountMinor;
  final CurrencyCode currency;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.45,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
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
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: MoneyText(
              amountMinor: amountMinor,
              currency: currency,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoTag extends StatelessWidget {
  const _InfoTag({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 4),
        Text(
          text,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

Color _statusColor(String status, Brightness brightness) {
  return switch (status) {
    'paid' => WhatMashColors.incomeFor(brightness),
    'overdue' => WhatMashColors.expenseFor(brightness),
    'partially_paid' => WhatMashColors.transferFor(brightness),
    _ => WhatMashColors.debtFor(brightness),
  };
}

String _statusLabel(String status, AppLocalizations l10n) {
  return switch (status) {
    'active' => l10n.tr('statusActive'),
    'partially_paid' => l10n.tr('statusPartiallyPaid'),
    'paid' => l10n.tr('statusPaid'),
    'overdue' => l10n.tr('statusOverdue'),
    'pending' => l10n.tr('statusPending'),
    _ => status,
  };
}
