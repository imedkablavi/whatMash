import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../../services/statements/statement_import_service.dart';
import '../../widgets/common_widgets.dart';

class StatementImportHubScreen extends ConsumerStatefulWidget {
  const StatementImportHubScreen({super.key});

  @override
  ConsumerState<StatementImportHubScreen> createState() =>
      _StatementImportHubScreenState();
}

class _StatementImportHubScreenState
    extends ConsumerState<StatementImportHubScreen> {
  List<UnmatchedTransferCandidate> _unmatched = const [];
  bool _loadingUnmatched = true;

  @override
  void initState() {
    super.initState();
    _loadUnmatched();
  }

  Future<void> _loadUnmatched() async {
    try {
      final list = await ref
          .read(statementImportServiceProvider)
          .getUnmatchedTransferCandidates();
      if (!mounted) return;
      setState(() {
        _unmatched = list;
        _loadingUnmatched = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingUnmatched = false);
    }
  }

  Future<void> _openLinkDestinationDialog(
    UnmatchedTransferCandidate candidate,
  ) async {
    final l10n = AppLocalizations.of(context);
    final accounts = await ref.read(bankAccountRepoProvider).getAccounts();
    final banks = await ref.read(bankAccountRepoProvider).getBanks();
    final bankById = {for (final b in banks) b.id: b};

    final sourceAccId = candidate.file.selectedAccountId;
    final sourceCurrency =
        candidate.file.selectedCurrency ?? candidate.row.currency;
    final eligible = accounts.where((a) {
      if (a.id == sourceAccId) return false;
      if (sourceCurrency != null && a.currency != sourceCurrency) return false;
      return true;
    }).toList();

    if (!mounted) return;
    if (eligible.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('sameAccountError'))));
      return;
    }

    int? selectedId;
    final chosen = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.tr('linkDestinationAccount')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                candidate.row.rawDescription,
                style: Theme.of(
                  ctx,
                ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              MoneyText(
                amountMinor:
                    (candidate.row.debitMinor ??
                    candidate.row.creditMinor ??
                    0),
                currency: CurrencyCode.fromCode(
                  sourceCurrency ?? CurrencyCode.tryCurrency.code,
                ),
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: WhatMashColors.transferFor(Theme.of(ctx).brightness),
                ),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<int>(
                initialValue: selectedId,
                decoration: InputDecoration(
                  labelText: l10n.tr('destinationAccount'),
                  prefixIcon: const Icon(Icons.account_balance_wallet_outlined),
                ),
                items: [
                  for (final acc in eligible)
                    DropdownMenuItem<int>(
                      value: acc.id,
                      child: Text(
                        _formatAccountOption(acc, bankById[acc.bankId], l10n),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) => setDialogState(() => selectedId = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(l10n.tr('cancel')),
            ),
            FilledButton(
              onPressed: selectedId == null
                  ? null
                  : () => Navigator.of(ctx).pop(selectedId),
              child: Text(l10n.tr('confirm')),
            ),
          ],
        ),
      ),
    );

    if (chosen == null || !mounted) return;
    try {
      await ref
          .read(statementImportServiceProvider)
          .linkUnmatchedTransfer(
            rowId: candidate.row.id,
            destinationAccountId: chosen,
          );
      await _loadUnmatched();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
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
    }
  }

  String _formatAccountOption(Account acc, Bank? bank, AppLocalizations l10n) {
    final bankPrefix = bank != null ? '${bank.name} • ' : '';
    final masked =
        (acc.maskedAccountNumber != null &&
            acc.maskedAccountNumber!.trim().isNotEmpty)
        ? ' (${acc.maskedAccountNumber!.trim()})'
        : '';
    final cardTag = acc.accountType == 'credit_card'
        ? ' [${l10n.tr('accCreditCard')}]'
        : '';
    return '$bankPrefix${acc.name}$masked • ${acc.currency}$cardTag';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final batchesAsync = ref.watch(statementBatchesProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('statementImportTitle')),
        actions: [
          IconButton(
            tooltip: l10n.tr('processDueNow'),
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadUnmatched,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await _loadUnmatched();
          ref.invalidate(statementBatchesProvider);
        },
        child: ListView(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 32),
          children: [
            _PrivacyBannerCard(message: l10n.tr('localProcessingBanner')),
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsetsDirectional.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsetsDirectional.all(10),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            Icons.upload_file_rounded,
                            color: theme.colorScheme.primary,
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.tr('statementImportTitle'),
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                l10n.tr('statementImportSubtitle'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: () async {
                        await context.push('/statements/import');
                        if (mounted) await _loadUnmatched();
                      },
                      icon: const Icon(Icons.add_rounded),
                      label: Text(l10n.tr('startStatementImport')),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.tr('supportedFormatsHint'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (!_loadingUnmatched && _unmatched.isNotEmpty) ...[
              const SizedBox(height: 16),
              _UnmatchedTransfersCard(
                candidates: _unmatched,
                onLink: _openLinkDestinationDialog,
              ),
            ],
            const SizedBox(height: 20),
            SectionHeader(title: l10n.tr('importHistory')),
            const SizedBox(height: 8),
            batchesAsync.when(
              loading: () => const Padding(
                padding: EdgeInsetsDirectional.all(32),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (err, _) => Card(
                child: Padding(
                  padding: const EdgeInsetsDirectional.all(16),
                  child: Text(
                    '${l10n.tr('error')}: $err',
                    style: TextStyle(color: WhatMashColors.expenseFor(b)),
                  ),
                ),
              ),
              data: (batches) {
                if (batches.isEmpty) {
                  return EmptyStateView(
                    icon: Icons.description_outlined,
                    title: l10n.tr('noImportBatchesYet'),
                    subtitle: l10n.tr('statementImportSubtitle'),
                    actionLabel: l10n.tr('startStatementImport'),
                    onAction: () async {
                      await context.push('/statements/import');
                      if (mounted) await _loadUnmatched();
                    },
                  );
                }

                return Column(
                  children: [
                    for (var i = 0; i < batches.length; i++) ...[
                      if (i > 0) const SizedBox(height: 10),
                      _BatchCard(
                        batch: batches[i],
                        onTap: () =>
                            context.push('/statements/batch/${batches[i].id}'),
                      ),
                    ],
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _PrivacyBannerCard extends StatelessWidget {
  const _PrivacyBannerCard({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final green = WhatMashColors.incomeFor(theme.brightness);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 14,
        vertical: 12,
      ),
      decoration: BoxDecoration(
        color: green.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: green.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.shield_outlined, color: green, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _UnmatchedTransfersCard extends StatelessWidget {
  const _UnmatchedTransfersCard({
    required this.candidates,
    required this.onLink,
  });

  final List<UnmatchedTransferCandidate> candidates;
  final void Function(UnmatchedTransferCandidate) onLink;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final amber = WhatMashColors.debtFor(theme.brightness);
    final df = intl.DateFormat('dd/MM/yyyy');

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            color: amber.withValues(alpha: 0.10),
            child: Row(
              children: [
                Icon(Icons.compare_arrows_rounded, color: amber, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${l10n.tr('unmatchedTransfers')} (${candidates.length})',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
          for (var i = 0; i < candidates.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
              ),
            Builder(
              builder: (context) {
                final c = candidates[i];
                final amount = c.row.debitMinor ?? c.row.creditMinor ?? 0;
                final curr = CurrencyCode.fromCode(
                  c.file.selectedCurrency ??
                      c.row.currency ??
                      CurrencyCode.tryCurrency.code,
                );
                final sourceName = [
                  if (c.sourceBank != null) c.sourceBank!.name,
                  if (c.sourceAccount != null) c.sourceAccount!.name,
                ].join(' • ');
                final dateText = c.row.transactionDate != null
                    ? df.format(c.row.transactionDate!)
                    : l10n.tr('uncertainBadge');
                return Padding(
                  padding: const EdgeInsetsDirectional.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  c.row.rawDescription.isEmpty
                                      ? l10n.tr('clsInternalTransfer')
                                      : c.row.rawDescription,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  [
                                    if (sourceName.isNotEmpty) sourceName,
                                    dateText,
                                  ].join(' • '),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          MoneyText(
                            amountMinor: amount,
                            currency: curr,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: WhatMashColors.transferFor(
                                theme.brightness,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (c.batchStatus == 'committed' ||
                          c.batchStatus == 'rolled_back' ||
                          c.batchStatus == 'cancelled') ...[
                        Text(
                          l10n.tr('legacyCommittedUnmatchedHint'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: WhatMashColors.debtFor(theme.brightness),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 38),
                            ),
                            onPressed: () => context.push(
                              '/statements/batch/${c.file.batchId}',
                            ),
                            icon: const Icon(
                              Icons.open_in_new_rounded,
                              size: 18,
                            ),
                            label: Text(
                              '${l10n.tr('details')} #${c.file.batchId}',
                            ),
                          ),
                        ),
                      ] else
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 38),
                            ),
                            onPressed: () => onLink(c),
                            icon: const Icon(Icons.link_rounded, size: 18),
                            label: Text(l10n.tr('linkDestinationAccount')),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _BatchCard extends StatelessWidget {
  const _BatchCard({required this.batch, required this.onTap});

  final StatementImportBatche batch;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final df = intl.DateFormat('dd/MM/yyyy HH:mm');

    final (statusColor, statusLabel) = switch (batch.status) {
      'committed' => (WhatMashColors.incomeFor(b), l10n.tr('occConfirmed')),
      'cancelled' || 'rolled_back' => (
        WhatMashColors.expenseFor(b),
        l10n.tr('subStatusCancelled'),
      ),
      _ => (WhatMashColors.debtFor(b), l10n.tr('statusPending')),
    };

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsetsDirectional.all(8),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      batch.status == 'committed'
                          ? Icons.check_circle_outline_rounded
                          : Icons.pending_actions_rounded,
                      color: statusColor,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '#${batch.id} • ${df.format(batch.createdAt)}',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        if (batch.notes != null &&
                            batch.notes!.trim().isNotEmpty)
                          Text(
                            batch.notes!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsetsDirectional.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      statusLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: statusColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _MiniStatChip(
                    icon: Icons.insert_drive_file_outlined,
                    label: '${batch.totalFiles}',
                  ),
                  _MiniStatChip(
                    icon: Icons.table_rows_outlined,
                    label: '${l10n.tr('extractedRows')}: ${batch.totalRows}',
                  ),
                  _MiniStatChip(
                    icon: Icons.check_rounded,
                    label: '${l10n.tr('approve')}: ${batch.committedRows}',
                    color: WhatMashColors.incomeFor(b),
                  ),
                  _MiniStatChip(
                    icon: Icons.skip_next_rounded,
                    label: '${l10n.tr('occSkipped')}: ${batch.skippedRows}',
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniStatChip extends StatelessWidget {
  const _MiniStatChip({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = color ?? theme.colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 8,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 4),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
