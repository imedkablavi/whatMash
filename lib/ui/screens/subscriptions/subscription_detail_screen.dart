import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/subscription_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class SubscriptionDetailScreen extends ConsumerStatefulWidget {
  const SubscriptionDetailScreen({super.key, required this.subscriptionId});

  final int subscriptionId;

  @override
  ConsumerState<SubscriptionDetailScreen> createState() =>
      _SubscriptionDetailScreenState();
}

class _SubscriptionDetailScreenState
    extends ConsumerState<SubscriptionDetailScreen> {
  bool _isBusy = false;

  Future<void> _pause() async {
    await _runAction(() async {
      await ref
          .read(subscriptionRepoProvider)
          .pauseSubscription(widget.subscriptionId);
    });
  }

  Future<void> _resume() async {
    await _runAction(() async {
      await ref
          .read(subscriptionRepoProvider)
          .resumeSubscription(widget.subscriptionId);
    });
  }

  Future<void> _cancel() async {
    final l10n = AppLocalizations.of(context);
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: l10n.tr('cancellationDate'),
    );
    if (picked == null || !mounted) return;
    await _runAction(() async {
      await ref
          .read(subscriptionRepoProvider)
          .cancelSubscription(widget.subscriptionId, cancellationDate: picked);
    });
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(context);
    if (!confirmed || !mounted) return;

    setState(() => _isBusy = true);
    try {
      await ref
          .read(subscriptionRepoProvider)
          .deleteSubscription(widget.subscriptionId);
      if (!mounted) return;
      context.pop(true);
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
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _skipPeriod(SubscriptionBillingPeriod period) async {
    final l10n = AppLocalizations.of(context);
    setState(() => _isBusy = true);
    try {
      await ref.read(subscriptionRepoProvider).skipPeriod(period.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('occurrenceSkipped'))));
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
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _openMarkPaidSheet(
    SubscriptionWithMeta meta,
    SubscriptionBillingPeriod period,
  ) async {
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => _MarkPeriodPaidSheet(meta: meta, period: period),
    );
  }

  Future<void> _runAction(Future<void> Function() action) async {
    if (_isBusy) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _isBusy = true);
    try {
      await action();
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
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final repo = ref.watch(subscriptionRepoProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('subscriptionDetails')),
        actions: [
          IconButton(
            tooltip: l10n.tr('edit'),
            icon: const Icon(Icons.edit_outlined),
            onPressed: () =>
                context.push('/subscriptions/${widget.subscriptionId}/edit'),
          ),
        ],
      ),
      body: StreamBuilder<SubscriptionWithMeta?>(
        stream: repo.watchSubscriptionWithMeta(widget.subscriptionId),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting &&
              !snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('${l10n.tr('error')}: ${snapshot.error}'),
              ),
            );
          }
          final meta = snapshot.data;
          if (meta == null) {
            return EmptyStateView(
              icon: Icons.subscriptions_outlined,
              title: l10n.tr('empty'),
            );
          }

          final sub = meta.subscription;

          return ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 36),
            children: [
              _HeroCard(meta: meta),
              const SizedBox(height: 14),
              _LifecycleActionsCard(
                status: sub.status,
                isBusy: _isBusy,
                onPause: _pause,
                onResume: _resume,
                onCancel: _cancel,
                onEdit: () => context.push('/subscriptions/${sub.id}/edit'),
                onDelete: _delete,
              ),
              const SizedBox(height: 20),
              SectionHeader(title: l10n.tr('billingPeriods')),
              const SizedBox(height: 8),
              if (meta.periods.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Center(
                      child: Text(
                        l10n.tr('empty'),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                )
              else
                ...meta.periods.map(
                  (period) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _BillingPeriodCard(
                      period: period,
                      isBusy: _isBusy,
                      onMarkPaid: () => _openMarkPaidSheet(meta, period),
                      onSkip: () => _skipPeriod(period),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.meta});

  final SubscriptionWithMeta meta;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final sub = meta.subscription;
    final dateFmt = DateFormat('yyyy-MM-dd');
    final statusColor = _subStatusColor(sub.status, brightness, theme);
    final isAuto = sub.recordingMode == 'automatic';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    meta.category != null
                        ? iconFromName(meta.category!.iconName)
                        : Icons.subscriptions_rounded,
                    color: statusColor,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        sub.name,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          _BadgeChip(
                            label: _subStatusLabel(sub.status, l10n),
                            color: statusColor,
                          ),
                          _BadgeChip(
                            label: isAuto
                                ? l10n.tr('scheduledAutoEntryBadge')
                                : l10n.tr('modeConfirmation'),
                            color: isAuto
                                ? WhatMashColors.debtFor(brightness)
                                : theme.colorScheme.primary,
                            icon: isAuto
                                ? Icons.schedule_rounded
                                : Icons.touch_app_outlined,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.45,
                ),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.tr('originalBillingAmount'),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    children: [
                      MoneyText(
                        amountMinor: sub.amountMinor,
                        currency: meta.currency,
                        showCode: true,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        '/ ${_freqLabel(sub.billingFrequency, l10n)}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.tr('monthlyEquivalent'),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 2),
                            MoneyText(
                              amountMinor: meta.monthlyEquivalentMinor,
                              currency: meta.currency,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.tr('annualEquivalent'),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 2),
                            MoneyText(
                              amountMinor: meta.annualEquivalentMinor,
                              currency: meta.currency,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        Icons.calculate_outlined,
                        size: 14,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${l10n.tr('equivalentCalculation')}: ',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          meta.equivalentFormula,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            _InfoRow(
              icon: Icons.play_arrow_outlined,
              label: l10n.tr('startDate'),
              value: dateFmt.format(sub.startDate),
              isLtrValue: true,
            ),
            _InfoRow(
              icon: Icons.event_rounded,
              label: l10n.tr('nextBillingDate'),
              value: dateFmt.format(sub.nextBillingDate),
              isLtrValue: true,
            ),
            if (sub.cancellationDate != null)
              _InfoRow(
                icon: Icons.event_busy_rounded,
                label: l10n.tr('cancellationDate'),
                value: dateFmt.format(sub.cancellationDate!),
                isLtrValue: true,
              ),
            if (meta.account != null)
              _InfoRow(
                icon: Icons.account_balance_outlined,
                label: l10n.tr('linkedAccount'),
                value: meta.bank != null
                    ? '${meta.bank!.name} • ${meta.account!.name}'
                    : meta.account!.name,
              ),
            if (meta.category != null)
              _InfoRow(
                icon: iconFromName(meta.category!.iconName),
                label: l10n.tr('category'),
                value: localizedCategoryName(meta.category!, l10n),
              ),
            _InfoRow(
              icon: Icons.notifications_outlined,
              label: l10n.tr('reminderEnabled'),
              value: sub.reminderEnabled
                  ? l10n.trParams('daysBeforeDue', {
                      'days': '${sub.reminderDaysBefore}',
                    })
                  : l10n.tr('disabled'),
            ),
            if (sub.notes != null && sub.notes!.trim().isNotEmpty) ...[
              const Divider(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.notes_rounded,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      sub.notes!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.isLtrValue = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool isLtrValue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final valueWidget = Text(
      value,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(icon, size: 17, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: isLtrValue
                  ? Directionality(
                      textDirection: TextDirection.ltr,
                      child: valueWidget,
                    )
                  : valueWidget,
            ),
          ),
        ],
      ),
    );
  }
}

class _LifecycleActionsCard extends StatelessWidget {
  const _LifecycleActionsCard({
    required this.status,
    required this.isBusy,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onEdit,
    required this.onDelete,
  });

  final String status;
  final bool isBusy;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onCancel;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final brightness = Theme.of(context).brightness;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (status == 'active')
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 42)),
                onPressed: isBusy ? null : onPause,
                icon: const Icon(Icons.pause_rounded, size: 18),
                label: Text(l10n.tr('pauseRule')),
              ),
            if (status == 'paused' || status == 'cancelled')
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 42)),
                onPressed: isBusy ? null : onResume,
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: Text(l10n.tr('resumeRule')),
              ),
            if (status != 'cancelled')
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  foregroundColor: WhatMashColors.debtFor(brightness),
                ),
                onPressed: isBusy ? null : onCancel,
                icon: const Icon(Icons.cancel_outlined, size: 18),
                label: Text(l10n.tr('cancelSubscription')),
              ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42)),
              onPressed: isBusy ? null : onEdit,
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: Text(l10n.tr('edit')),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 42),
                foregroundColor: WhatMashColors.expenseFor(brightness),
              ),
              onPressed: isBusy ? null : onDelete,
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
              label: Text(l10n.tr('delete')),
            ),
          ],
        ),
      ),
    );
  }
}

class _BillingPeriodCard extends StatelessWidget {
  const _BillingPeriodCard({
    required this.period,
    required this.isBusy,
    required this.onMarkPaid,
    required this.onSkip,
  });

  final SubscriptionBillingPeriod period;
  final bool isBusy;
  final VoidCallback onMarkPaid;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final dateFmt = DateFormat('yyyy-MM-dd');
    final curr = CurrencyCode.fromCode(period.currency);
    final statusColor = _periodStatusColor(period.status, brightness, theme);
    final canAct = period.status == 'upcoming' || period.status == 'unpaid';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        '${dateFmt.format(period.periodStart)} – ${dateFmt.format(period.periodEnd)}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                MoneyText(
                  amountMinor: period.amountMinor,
                  currency: curr,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _BadgeChip(
                  label: _periodStatusLabel(period.status, l10n),
                  color: statusColor,
                ),
                if (period.isAutoEntry)
                  _BadgeChip(
                    label: l10n.tr('scheduledAutoEntryBadge'),
                    color: WhatMashColors.debtFor(brightness),
                    icon: Icons.schedule_rounded,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${l10n.tr('dueDate')}: ',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        dateFmt.format(period.dueDate),
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                if (period.paidAt != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${l10n.tr('paidInPeriod')}: ',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          dateFmt.format(period.paidAt!),
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: WhatMashColors.incomeFor(brightness),
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            if (period.notes != null && period.notes!.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                period.notes!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (canAct) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                      ),
                      onPressed: isBusy ? null : onMarkPaid,
                      icon: const Icon(Icons.check_circle_outline, size: 18),
                      label: Text(l10n.tr('markAsPaid')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 40),
                    ),
                    onPressed: isBusy ? null : onSkip,
                    child: Text(l10n.tr('skipOccurrence')),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MarkPeriodPaidSheet extends ConsumerStatefulWidget {
  const _MarkPeriodPaidSheet({required this.meta, required this.period});

  final SubscriptionWithMeta meta;
  final SubscriptionBillingPeriod period;

  @override
  ConsumerState<_MarkPeriodPaidSheet> createState() =>
      _MarkPeriodPaidSheetState();
}

class _MarkPeriodPaidSheetState extends ConsumerState<_MarkPeriodPaidSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountController;
  late final TextEditingController _notesController;
  int? _accountId;
  DateTime _paidAt = DateTime.now();
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _amountController = TextEditingController(
      text: MoneyFormatter.formatForInput(widget.period.amountMinor),
    );
    _notesController = TextEditingController(text: widget.period.notes ?? '');
    _accountId = widget.meta.subscription.accountId;
  }

  @override
  void dispose() {
    _amountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _paidAt,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() => _paidAt = picked);
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    final l10n = AppLocalizations.of(context);
    if (!_formKey.currentState!.validate()) return;
    if (_accountId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('selectAccount'))));
      return;
    }

    final amountMinor = MoneyFormatter.parseToMinor(_amountController.text);
    if (amountMinor == null || amountMinor <= 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('invalidAmount'))));
      return;
    }

    setState(() => _isSaving = true);
    try {
      await ref
          .read(subscriptionRepoProvider)
          .markPeriodPaid(
            widget.period.id,
            accountId: _accountId!,
            amountMinor: amountMinor,
            paidAt: _paidAt,
            notes: _notesController.text.trim(),
          );
      if (!mounted) return;
      Navigator.of(context).pop(true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('markPaidSuccess'))));
    } on DuplicateOperationException {
      if (!mounted) return;
      Navigator.of(context).pop(false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('duplicatePayment'))));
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
    final curr = CurrencyCode.fromCode(widget.period.currency);
    final accountsAsync = ref.watch(activeAccountsWithBalancesProvider);
    final dateFmt = DateFormat('yyyy-MM-dd');

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        16,
        0,
        16,
        MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.tr('markAsPaid'),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              accountsAsync.when(
                loading: () => const LinearProgressIndicator(),
                error: (e, _) => Text('${l10n.tr('error')}: $e'),
                data: (accounts) {
                  final matching = accounts
                      .where(
                        (a) =>
                            CurrencyCode.fromCode(a.account.currency) == curr,
                      )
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
                    key: ValueKey('pay_acc_$effectiveId'),
                    initialValue: effectiveId,
                    decoration: InputDecoration(
                      labelText: l10n.tr('account'),
                      prefixIcon: const Icon(Icons.account_balance_outlined),
                    ),
                    items: matching
                        .map(
                          (a) => DropdownMenuItem<int>(
                            value: a.account.id,
                            child: Text(
                              '${a.bank.name} • ${a.account.name} (${a.account.currency})',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (val) => setState(() => _accountId = val),
                  );
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _amountController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: l10n.tr('amount'),
                  suffixText: curr.code,
                  prefixIcon: const Icon(Icons.payments_outlined),
                ),
                validator: (v) {
                  final parsed = MoneyFormatter.parseToMinor(v ?? '');
                  if (parsed == null || parsed <= 0) {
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
                    prefixIcon: const Icon(Icons.calendar_today_outlined),
                  ),
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(dateFmt.format(_paidAt)),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _notesController,
                decoration: InputDecoration(
                  labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                  prefixIcon: const Icon(Icons.notes_rounded),
                ),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: _isSaving ? null : _submit,
                icon: _isSaving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_rounded),
                label: Text(l10n.tr('confirm')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BadgeChip extends StatelessWidget {
  const _BadgeChip({required this.label, required this.color, this.icon});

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
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

String _subStatusLabel(String status, AppLocalizations l10n) {
  return switch (status) {
    'active' => l10n.tr('subStatusActive'),
    'paused' => l10n.tr('subStatusPaused'),
    'cancelled' => l10n.tr('subStatusCancelled'),
    _ => status,
  };
}

Color _subStatusColor(String status, Brightness brightness, ThemeData theme) {
  return switch (status) {
    'active' => WhatMashColors.incomeFor(brightness),
    'paused' => WhatMashColors.debtFor(brightness),
    'cancelled' => WhatMashColors.expenseFor(brightness),
    _ => theme.colorScheme.onSurfaceVariant,
  };
}

String _periodStatusLabel(String status, AppLocalizations l10n) {
  return switch (status) {
    'upcoming' => l10n.tr('periodUpcoming'),
    'unpaid' => l10n.tr('periodUnpaid'),
    'paid' => l10n.tr('periodPaid'),
    'auto_posted' => l10n.tr('periodAutoPosted'),
    'skipped' => l10n.tr('periodSkipped'),
    _ => status,
  };
}

Color _periodStatusColor(
  String status,
  Brightness brightness,
  ThemeData theme,
) {
  return switch (status) {
    'paid' => WhatMashColors.incomeFor(brightness),
    'auto_posted' => WhatMashColors.transferFor(brightness),
    'unpaid' => WhatMashColors.expenseFor(brightness),
    'upcoming' => WhatMashColors.debtFor(brightness),
    'skipped' => theme.colorScheme.onSurfaceVariant,
    _ => theme.colorScheme.onSurfaceVariant,
  };
}

String _freqLabel(String frequency, AppLocalizations l10n) {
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
