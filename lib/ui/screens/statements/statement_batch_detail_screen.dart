import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/statements/statement_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../../services/statements/statement_import_service.dart';
import '../../widgets/common_widgets.dart';

class StatementBatchDetailScreen extends ConsumerStatefulWidget {
  const StatementBatchDetailScreen({super.key, required this.batchId});

  final int batchId;

  @override
  ConsumerState<StatementBatchDetailScreen> createState() =>
      _StatementBatchDetailScreenState();
}

class _StatementBatchDetailScreenState
    extends ConsumerState<StatementBatchDetailScreen> {
  StatementImportBatchDetail? _detail;
  Object? _error;
  bool _loading = true;
  bool _actionBusy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await ref
          .read(statementImportServiceProvider)
          .getBatchDetail(widget.batchId);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _rollbackBatch() async {
    final l10n = AppLocalizations.of(context);
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => const _RollbackReasonDialog(),
    );
    if (reason == null || reason.trim().isEmpty || !mounted) return;

    setState(() => _actionBusy = true);
    try {
      await ref
          .read(statementImportServiceProvider)
          .rollbackCommittedBatch(widget.batchId, reason: reason);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('batchRolledBack'))));
      await _load();
    } on ProtectedEntityException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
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
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _applyInferredOpeningBalance(
    StatementImportFileDetail fileDetail,
  ) async {
    final l10n = AppLocalizations.of(context);
    final file = fileDetail.file;
    final amountMinor = file.reportedOpeningBalanceMinor;
    if (amountMinor == null || file.selectedAccountId == null) return;

    final curr = CurrencyCode.fromCode(
      file.selectedCurrency ??
          file.detectedCurrency ??
          CurrencyCode.tryCurrency.code,
    );
    final effectiveDate = file.inferredOpeningBalanceDate ?? file.periodStart;
    final df = intl.DateFormat('dd/MM/yyyy');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          title: Text(l10n.tr('inferredOpeningLabel')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (fileDetail.account != null) ...[
                Text(
                  fileDetail.account!.name,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.tr('openingBalance'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  MoneyText(
                    amountMinor: amountMinor,
                    currency: curr,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              if (effectiveDate != null) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.tr('openingBalanceDate'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Text(
                      df.format(effectiveDate),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.tr('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.tr('confirm')),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;

    setState(() => _actionBusy = true);
    try {
      await ref
          .read(statementImportServiceProvider)
          .applyInferredOpeningBalanceIfConfirmed(fileId: file.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
      await _load();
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
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;

    return Scaffold(
      appBar: AppBar(
        title: Text('${l10n.tr('details')} #${widget.batchId}'),
        actions: [
          IconButton(
            tooltip: l10n.tr('processDueNow'),
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsetsDirectional.all(24),
                child: Text(
                  '${l10n.tr('error')}: $_error',
                  style: TextStyle(color: WhatMashColors.expenseFor(b)),
                ),
              ),
            )
          : _buildBody(context, _detail!),
    );
  }

  Widget _buildBody(BuildContext context, StatementImportBatchDetail detail) {
    final l10n = AppLocalizations.of(context);
    final df = intl.DateFormat('dd/MM/yyyy HH:mm');
    final batch = detail.batch;

    final committedTxRows = detail.files
        .expand((f) => f.rows)
        .where((r) => r.committedTransactionId != null)
        .length;
    final committedTransferRows = detail.files
        .expand((f) => f.rows)
        .where((r) => r.committedTransferId != null)
        .map((r) => r.committedTransferId!)
        .toSet()
        .length;
    final excludedDupRows = detail.files
        .expand((f) => f.rows)
        .where(
          (r) =>
              r.duplicateDecision == 'exclude_verified_duplicate' ||
              r.duplicateDecision == 'keep_existing',
        )
        .length;

    // Group committed amounts strictly per currency (never mix TRY & USD).
    var committedIncomeTotals = const CurrencyTotals();
    var committedExpenseTotals = const CurrencyTotals();
    for (final fileDetail in detail.files) {
      final curr = CurrencyCode.tryParse(fileDetail.file.selectedCurrency);
      if (curr == null) continue;
      for (final r in fileDetail.rows) {
        if (r.committedTransactionId == null) continue;
        final c = r.creditMinor ?? 0;
        final d = r.debitMinor ?? 0;
        if (c > 0 && d == 0) {
          committedIncomeTotals = committedIncomeTotals.add(curr, c);
        } else if (d > 0 && c == 0) {
          committedExpenseTotals = committedExpenseTotals.add(curr, d);
        }
      }
    }

    // Chronological audit logs (oldest -> newest).
    final chronologicalLogs = [...detail.auditLogs]
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 36),
      children: [
        _BatchStatusCard(
          batch: batch,
          formattedDate: df.format(batch.createdAt),
        ),
        if (batch.status == 'committed') ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: WhatMashColors.expenseFor(
                Theme.of(context).brightness,
              ),
              side: BorderSide(
                color: WhatMashColors.expenseFor(
                  Theme.of(context).brightness,
                ).withValues(alpha: 0.6),
              ),
            ),
            onPressed: _actionBusy ? null : _rollbackBatch,
            icon: _actionBusy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.undo_rounded, size: 18),
            label: Text(l10n.tr('rollbackBatch')),
          ),
        ],
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsetsDirectional.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.tr('previewSummary'),
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _SummaryTile(
                      label: l10n.tr('extractedRows'),
                      value: '${batch.totalRows}',
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    _SummaryTile(
                      label: l10n.tr('occConfirmed'),
                      value: '$committedTxRows',
                      color: WhatMashColors.incomeFor(
                        Theme.of(context).brightness,
                      ),
                    ),
                    _SummaryTile(
                      label: l10n.tr('matchedTransfers'),
                      value: '$committedTransferRows',
                      color: WhatMashColors.transferFor(
                        Theme.of(context).brightness,
                      ),
                    ),
                    _SummaryTile(
                      label: l10n.tr('possibleDuplicates'),
                      value: '$excludedDupRows',
                      color: WhatMashColors.debtFor(
                        Theme.of(context).brightness,
                      ),
                    ),
                    _SummaryTile(
                      label: l10n.tr('occSkipped'),
                      value: '${batch.skippedRows}',
                      color: Theme.of(context).colorScheme.outline,
                    ),
                  ],
                ),
                if (committedIncomeTotals.tryMinor > 0 ||
                    committedIncomeTotals.usdMinor > 0) ...[
                  const SizedBox(height: 14),
                  CurrencyTotalsPair(
                    label: l10n.tr('income'),
                    totals: committedIncomeTotals,
                    tryColor: WhatMashColors.incomeFor(
                      Theme.of(context).brightness,
                    ),
                    usdColor: WhatMashColors.incomeFor(
                      Theme.of(context).brightness,
                    ),
                    compact: true,
                  ),
                ],
                if (committedExpenseTotals.tryMinor > 0 ||
                    committedExpenseTotals.usdMinor > 0) ...[
                  const SizedBox(height: 10),
                  CurrencyTotalsPair(
                    label: l10n.tr('expense'),
                    totals: committedExpenseTotals,
                    tryColor: WhatMashColors.expenseFor(
                      Theme.of(context).brightness,
                    ),
                    usdColor: WhatMashColors.expenseFor(
                      Theme.of(context).brightness,
                    ),
                    compact: true,
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        for (final fileDetail in detail.files) ...[
          _FileDetailCard(
            fileDetail: fileDetail,
            busy: _actionBusy,
            onApplyInferredOpeningBalance: () =>
                _applyInferredOpeningBalance(fileDetail),
          ),
          const SizedBox(height: 12),
        ],
        const SizedBox(height: 8),
        SectionHeader(title: l10n.tr('auditLogTitle')),
        const SizedBox(height: 8),
        if (chronologicalLogs.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsetsDirectional.all(16),
              child: Text(l10n.tr('empty')),
            ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 14,
                vertical: 10,
              ),
              child: Column(
                children: [
                  for (var i = 0; i < chronologicalLogs.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 34,
                        color: Theme.of(
                          context,
                        ).colorScheme.outlineVariant.withValues(alpha: 0.45),
                      ),
                    _AuditLogRow(log: chronologicalLogs[i]),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _BatchStatusCard extends StatelessWidget {
  const _BatchStatusCard({required this.batch, required this.formattedDate});

  final StatementImportBatche batch;
  final String formattedDate;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;

    final (statusColor, statusLabel, icon) = switch (batch.status) {
      'committed' => (
        WhatMashColors.incomeFor(b),
        l10n.tr('occConfirmed'),
        Icons.check_circle_rounded,
      ),
      'rolled_back' => (
        WhatMashColors.expenseFor(b),
        l10n.tr('batchRolledBack'),
        Icons.undo_rounded,
      ),
      'cancelled' => (
        WhatMashColors.expenseFor(b),
        l10n.tr('subStatusCancelled'),
        Icons.cancel_rounded,
      ),
      _ => (
        WhatMashColors.debtFor(b),
        l10n.tr('statusPending'),
        Icons.hourglass_top_rounded,
      ),
    };

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.all(16),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsetsDirectional.all(12),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(icon, color: statusColor, size: 26),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    statusLabel,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: statusColor,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$formattedDate • ${batch.totalFiles} / ${batch.totalRows} • ${l10n.tr('approve')}: ${batch.committedRows} • ${l10n.tr('occSkipped')}: ${batch.skippedRows}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryTile extends StatelessWidget {
  const _SummaryTile({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 100),
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 12,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w900,
              color: color,
            ),
          ),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _FileDetailCard extends StatelessWidget {
  const _FileDetailCard({
    required this.fileDetail,
    required this.busy,
    required this.onApplyInferredOpeningBalance,
  });

  final StatementImportFileDetail fileDetail;
  final bool busy;
  final VoidCallback onApplyInferredOpeningBalance;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final df = intl.DateFormat('dd/MM/yyyy');
    final file = fileDetail.file;
    final rec = fileDetail.reconciliation;
    final curr = CurrencyCode.fromCode(
      file.selectedCurrency ??
          file.detectedCurrency ??
          CurrencyCode.tryCurrency.code,
    );

    final hasRunningBalance = fileDetail.rows.any(
      (r) => r.runningBalanceMinor != null,
    );
    final hasInferredOpening =
        file.openingBalanceProvenance == 'inferred_from_oldest_row';
    final inferredOpeningDate =
        file.inferredOpeningBalanceDate ?? file.periodStart;

    final (idColor, idText) = switch (file.accountIdentityStatus) {
      'verified' => (WhatMashColors.incomeFor(b), l10n.tr('identityVerified')),
      'conflict' => (WhatMashColors.expenseFor(b), l10n.tr('identityConflict')),
      _ => (WhatMashColors.debtFor(b), l10n.tr('identityUnverified')),
    };

    final committedCount = fileDetail.rows
        .where(
          (r) =>
              r.committedTransactionId != null || r.committedTransferId != null,
        )
        .length;

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  fileDetail.account?.accountType == 'credit_card'
                      ? Icons.credit_card_rounded
                      : Icons.description_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    file.sectionLabel != null && file.sectionLabel!.isNotEmpty
                        ? '${file.fileName} (${file.sectionLabel})'
                        : file.fileName,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    file.fileFormat.toUpperCase(),
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              [
                if (fileDetail.bank != null) fileDetail.bank!.name,
                if (fileDetail.account != null) fileDetail.account!.name,
                if (fileDetail.account?.maskedAccountNumber != null)
                  fileDetail.account!.maskedAccountNumber!,
                curr.code,
                if (fileDetail.account?.accountType == 'credit_card')
                  l10n.tr('accCreditCard'),
              ].join(' • '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 10,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: idColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: idColor.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(
                    file.accountIdentityStatus == 'verified'
                        ? Icons.verified_user_outlined
                        : (file.accountIdentityStatus == 'conflict'
                              ? Icons.error_outline_rounded
                              : Icons.warning_amber_rounded),
                    size: 16,
                    color: idColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      idText,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: idColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (file.chainMismatchCount > 0 || hasRunningBalance) ...[
              const SizedBox(height: 8),
              Builder(
                builder: (_) {
                  final hasMismatch = file.chainMismatchCount > 0;
                  final chainColor = hasMismatch
                      ? WhatMashColors.debtFor(b)
                      : WhatMashColors.incomeFor(b);
                  return Container(
                    padding: const EdgeInsetsDirectional.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: chainColor.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: chainColor.withValues(alpha: 0.30),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          hasMismatch
                              ? Icons.warning_amber_rounded
                              : Icons.check_circle_outline_rounded,
                          size: 16,
                          color: chainColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            hasMismatch
                                ? '${l10n.tr('chainMismatchesLabel')}: ${file.chainMismatchCount}'
                                : l10n.tr('chainValidLabel'),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: chainColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
            if (hasInferredOpening) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsetsDirectional.all(10),
                decoration: BoxDecoration(
                  color: WhatMashColors.debtFor(b).withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: WhatMashColors.debtFor(b).withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          size: 16,
                          color: WhatMashColors.debtFor(b),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            l10n.tr('inferredOpeningLabel'),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: WhatMashColors.debtFor(b),
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (file.reportedOpeningBalanceMinor != null) ...[
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          MoneyText(
                            amountMinor: file.reportedOpeningBalanceMinor!,
                            currency: curr,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (inferredOpeningDate != null)
                            Text(
                              '(${df.format(inferredOpeningDate)})',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (file.selectedAccountId != null &&
                        file.reportedOpeningBalanceMinor != null) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: busy ? null : onApplyInferredOpeningBalance,
                        icon: const Icon(
                          Icons.check_circle_outline_rounded,
                          size: 16,
                        ),
                        label: Text(l10n.tr('approve')),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            if (rec != null) ...[
              const Divider(height: 24),
              _ReconciliationReadout(rec: rec, currency: curr),
            ],
            const SizedBox(height: 10),
            Text(
              '${l10n.tr('extractedRows')}: ${fileDetail.rows.length} • ${l10n.tr('occConfirmed')}: $committedCount',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (fileDetail.rows.isNotEmpty) ...[
              const SizedBox(height: 8),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  l10n.tr('details'),
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                children: [
                  for (final row in fileDetail.rows.take(50))
                    _CompactCommittedRow(row: row, currency: curr),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ReconciliationReadout extends StatelessWidget {
  const _ReconciliationReadout({required this.rec, required this.currency});

  final StatementReconciliationResult rec;
  final CurrencyCode currency;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;

    final (statusColor, statusLabel) = switch (rec.status) {
      'reconciled' => (
        WhatMashColors.incomeFor(b),
        l10n.tr('reconciledStatus'),
      ),
      'discrepancy' => (
        WhatMashColors.expenseFor(b),
        l10n.tr('discrepancyStatus'),
      ),
      'exceptional_override' => (
        WhatMashColors.debtFor(b),
        l10n.tr('exceptionalOverride'),
      ),
      _ => (theme.colorScheme.outline, l10n.tr('unavailableStatus')),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.tr('reconciliationTitle'),
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 8,
                vertical: 3,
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
        const SizedBox(height: 8),
        if (rec.reportedOpeningMinor != null)
          _MoneyLine(
            label: l10n.tr('reportedOpening'),
            amountMinor: rec.reportedOpeningMinor!,
            currency: currency,
          ),
        _MoneyLine(
          label: l10n.tr('income'),
          amountMinor: rec.totalCreditsMinor,
          currency: currency,
          valueColor: WhatMashColors.incomeFor(b),
          showSign: true,
        ),
        _MoneyLine(
          label: l10n.tr('expense'),
          amountMinor: -rec.totalDebitsMinor,
          currency: currency,
          valueColor: WhatMashColors.expenseFor(b),
          showSign: true,
        ),
        if (rec.expectedClosingMinor != null)
          _MoneyLine(
            label: l10n.tr('expectedClosing'),
            amountMinor: rec.expectedClosingMinor!,
            currency: currency,
          ),
        if (rec.reportedClosingMinor != null)
          _MoneyLine(
            label: l10n.tr('reportedClosing'),
            amountMinor: rec.reportedClosingMinor!,
            currency: currency,
          ),
        if (rec.differenceMinor != null)
          _MoneyLine(
            label: l10n.tr('differenceLabel'),
            amountMinor: rec.differenceMinor!,
            currency: currency,
            valueColor: rec.differenceMinor == 0
                ? WhatMashColors.incomeFor(b)
                : WhatMashColors.expenseFor(b),
            showSign: true,
          ),
        if (rec.exceptionalOverrideReason != null &&
            rec.exceptionalOverrideReason!.trim().isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsetsDirectional.all(10),
            decoration: BoxDecoration(
              color: WhatMashColors.debtFor(b).withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '${l10n.tr('exceptionalOverrideReason')}: ${rec.exceptionalOverrideReason}',
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _MoneyLine extends StatelessWidget {
  const _MoneyLine({
    required this.label,
    required this.amountMinor,
    required this.currency,
    this.valueColor,
    this.showSign = false,
  });

  final String label;
  final int amountMinor;
  final CurrencyCode currency;
  final Color? valueColor;
  final bool showSign;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          MoneyText(
            amountMinor: amountMinor,
            currency: currency,
            showSign: showSign,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: valueColor ?? theme.colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactCommittedRow extends StatelessWidget {
  const _CompactCommittedRow({required this.row, required this.currency});

  final StatementImportRow row;
  final CurrencyCode currency;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final df = intl.DateFormat('dd/MM/yyyy');
    final isCredit = (row.creditMinor ?? 0) > 0 && (row.debitMinor ?? 0) == 0;
    final signed = isCredit ? (row.creditMinor ?? 0) : -(row.debitMinor ?? 0);
    final effectiveCls = StatementClassification.fromWire(
      row.userClassification ?? row.suggestedClassification,
    );

    final badgeColor =
        row.committedTransactionId != null || row.committedTransferId != null
        ? WhatMashColors.incomeFor(b)
        : theme.colorScheme.outline;

    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(
            row.committedTransferId != null
                ? Icons.swap_horiz_rounded
                : (row.committedTransactionId != null
                      ? Icons.check_circle_outline_rounded
                      : Icons.remove_circle_outline_rounded),
            size: 16,
            color: badgeColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.rawDescription.isEmpty
                      ? effectiveCls.wireValue
                      : row.rawDescription,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${row.transactionDate != null ? df.format(row.transactionDate!) : l10n.tr('uncertainBadge')} • ${row.approvalStatus}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          MoneyText(
            amountMinor: signed,
            currency: currency,
            showSign: true,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: isCredit
                  ? WhatMashColors.incomeFor(b)
                  : WhatMashColors.expenseFor(b),
            ),
          ),
        ],
      ),
    );
  }
}

class _AuditLogRow extends StatelessWidget {
  const _AuditLogRow({required this.log});

  final StatementImportAuditLog log;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final df = intl.DateFormat('dd/MM/yyyy HH:mm:ss');

    String detailsSummary = '';
    try {
      final decoded = jsonDecode(log.detailsJson);
      if (decoded is Map && decoded.isNotEmpty) {
        detailsSummary = decoded.entries
            .where((e) => e.value != null)
            .map((e) => '${e.key}: ${e.value}')
            .join(' • ');
      }
    } catch (_) {}

    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 3),
            child: Icon(
              Icons.history_rounded,
              size: 18,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        log.eventType,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    Text(
                      df.format(log.createdAt),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                if (detailsSummary.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    detailsSummary,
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
    );
  }
}

class _RollbackReasonDialog extends StatefulWidget {
  const _RollbackReasonDialog();

  @override
  State<_RollbackReasonDialog> createState() => _RollbackReasonDialogState();
}

class _RollbackReasonDialogState extends State<_RollbackReasonDialog> {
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
      title: Text(l10n.tr('rollbackBatch')),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _reasonCtrl,
          autofocus: true,
          maxLines: 3,
          decoration: InputDecoration(
            labelText: l10n.tr('rollbackReason'),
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
            backgroundColor: WhatMashColors.expenseFor(b),
          ),
          onPressed: _submit,
          child: Text(l10n.tr('confirm')),
        ),
      ],
    );
  }
}
