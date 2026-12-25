import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../data/repositories/transaction_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class AccountDetailScreen extends ConsumerWidget {
  const AccountDetailScreen({super.key, required this.accountId});

  final int accountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;

    final snapshotsAsync = ref.watch(accountBalanceSnapshotsProvider);
    final feedAsync = ref.watch(activityFeedProvider);

    return snapshotsAsync.when(
      loading: () => Scaffold(
        appBar: AppBar(),
        body: const Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        appBar: AppBar(),
        body: Center(child: Text('${l10n.tr('error')}: $err')),
      ),
      data: (snapshots) {
        final snapshot = snapshots
            .where((a) => a.account.id == accountId)
            .firstOrNull;
        if (snapshot == null) {
          return Scaffold(
            appBar: AppBar(),
            body: EmptyStateView(
              icon: Icons.account_balance_wallet_outlined,
              title: l10n.tr('empty'),
            ),
          );
        }

        final acc = snapshot.account;
        final bank = snapshot.bank;
        final curr = snapshot.currency;
        final accent = WhatMashColors.parseHex(
          bank.colorHex,
          fallback: theme.colorScheme.primary,
        );
        final df = intl.DateFormat('dd/MM/yyyy');

        final typeLabel = switch (acc.accountType) {
          'savings' => l10n.tr('accSavings'),
          'wallet' => l10n.tr('accWallet'),
          'cash' => l10n.tr('accCash'),
          'credit_card' => l10n.tr('accCreditCard'),
          'other' => l10n.tr('accOther'),
          _ => l10n.tr('accCurrent'),
        };

        final openingSourceLabel = switch (snapshot.openingBalanceSource) {
          'bank_confirmed' => l10n.tr('sourceBankConfirmed'),
          'inferred_statement' => l10n.tr('sourceInferredStatement'),
          _ => l10n.tr('sourceManualEntry'),
        };

        final reconciliationDiff = snapshot.reconciliationDifferenceMinor;

        final allEntries = feedAsync.valueOrNull ?? const <ActivityEntry>[];
        final ledger = allEntries.where((e) {
          if (e.isTransfer) {
            return e.transfer!.sourceAccountId == accountId ||
                e.transfer!.destinationAccountId == accountId;
          }
          return e.transaction!.accountId == accountId;
        }).toList();

        return Scaffold(
          appBar: AppBar(
            title: Text(acc.name),
            actions: [
              IconButton(
                tooltip: l10n.tr('edit'),
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => context.push('/accounts/$accountId/edit'),
              ),
              PopupMenuButton<String>(
                onSelected: (action) async {
                  final bankRepo = ref.read(bankAccountRepoProvider);
                  if (action == 'toggle_active') {
                    await bankRepo.setAccountActive(accountId, !acc.isActive);
                  } else if (action == 'archive') {
                    await bankRepo.archiveAccount(accountId);
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.tr('accountArchived'))),
                    );
                  } else if (action == 'restore') {
                    await bankRepo.restoreAccount(accountId);
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
                  } else if (action == 'delete') {
                    final impact = await bankRepo.getAccountDeletionImpact(
                      accountId,
                    );
                    if (!context.mounted) return;
                    final decision = await _showDeletionImpactDialog(
                      context,
                      impact: impact,
                      currency: curr,
                    );
                    if (!context.mounted || decision == null) return;
                    if (decision == 'archive') {
                      await bankRepo.archiveAccount(accountId);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(l10n.tr('accountArchived'))),
                      );
                    } else if (decision == 'delete') {
                      try {
                        await bankRepo.deleteAccount(accountId);
                        if (context.mounted) context.pop();
                      } on ProtectedEntityException catch (e) {
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              e.code == 'account_has_opening_balance'
                                  ? l10n.tr('deleteBlockedOpeningBalance')
                                  : l10n.tr('protectedEntityDelete'),
                            ),
                          ),
                        );
                      }
                    }
                  }
                },
                itemBuilder: (_) => [
                  if (!acc.isArchived)
                    PopupMenuItem(
                      value: 'toggle_active',
                      child: Text(
                        acc.isActive
                            ? l10n.tr('deactivate')
                            : l10n.tr('activate'),
                      ),
                    ),
                  PopupMenuItem(
                    value: acc.isArchived ? 'restore' : 'archive',
                    child: Text(
                      acc.isArchived
                          ? l10n.tr('restoreAccount')
                          : l10n.tr('archiveAccount'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(
                      l10n.tr('delete'),
                      style: TextStyle(color: WhatMashColors.expenseFor(b)),
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 28),
            children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  gradient: LinearGradient(
                    begin: AlignmentDirectional.topStart,
                    end: AlignmentDirectional.bottomEnd,
                    colors: [accent, accent.withValues(alpha: 0.78)],
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          iconFromName(bank.iconName),
                          color: Colors.white,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            bank.name,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (acc.isArchived) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.25),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.archive_outlined,
                                  color: Colors.white,
                                  size: 13,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  l10n.tr('accountArchived'),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            curr.code,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.tr('currentBalance'),
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.82),
                        fontSize: 12.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: MoneyText(
                        amountMinor: snapshot.currentBalanceMinor,
                        currency: curr,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${l10n.tr('openingBalance')}: ',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.82),
                                fontSize: 12,
                              ),
                            ),
                            MoneyText(
                              amountMinor: snapshot.openingBalanceMinor,
                              currency: curr,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        if (snapshot.openingBalanceDate != null)
                          Text(
                            '(${df.format(snapshot.openingBalanceDate!)})',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.82),
                              fontSize: 11.5,
                            ),
                          ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            openingSourceLabel,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (snapshot.lastStatementBalanceMinor != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  '${l10n.tr('lastStatementBalance')}:',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.85),
                                    fontSize: 11.5,
                                  ),
                                ),
                                MoneyText(
                                  amountMinor:
                                      snapshot.lastStatementBalanceMinor!,
                                  currency: curr,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                if (snapshot.lastStatementBalanceDate != null)
                                  Text(
                                    '(${df.format(snapshot.lastStatementBalanceDate!)})',
                                    style: TextStyle(
                                      color: Colors.white.withValues(
                                        alpha: 0.78,
                                      ),
                                      fontSize: 11,
                                    ),
                                  ),
                              ],
                            ),
                            if (reconciliationDiff != null) ...[
                              const SizedBox(height: 6),
                              Container(
                                padding: const EdgeInsetsDirectional.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: reconciliationDiff == 0
                                      ? Colors.green.shade700.withValues(
                                          alpha: 0.88,
                                        )
                                      : Colors.amber.shade800.withValues(
                                          alpha: 0.92,
                                        ),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      reconciliationDiff == 0
                                          ? Icons.verified_rounded
                                          : Icons.warning_amber_rounded,
                                      size: 14,
                                      color: Colors.white,
                                    ),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        reconciliationDiff == 0
                                            ? l10n.tr('reconciledExact')
                                            : '${l10n.tr('reconciliationWarning')}: ',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (reconciliationDiff != 0)
                                      MoneyText(
                                        amountMinor: reconciliationDiff,
                                        currency: curr,
                                        showSign: true,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: QuickActionTile(
                      icon: Icons.south_west_rounded,
                      label: l10n.tr('addIncome'),
                      color: WhatMashColors.incomeFor(b),
                      onTap: () => context.push(
                        '/transactions/new?type=income&accountId=$accountId',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: QuickActionTile(
                      icon: Icons.north_east_rounded,
                      label: l10n.tr('addExpense'),
                      color: WhatMashColors.expenseFor(b),
                      onTap: () => context.push(
                        '/transactions/new?type=expense&accountId=$accountId',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: QuickActionTile(
                      icon: Icons.swap_horiz_rounded,
                      label: l10n.tr('transfer'),
                      color: WhatMashColors.transferFor(b),
                      onTap: () => context.push(
                        '/transactions/transfer?sourceAccountId=$accountId',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: QuickActionTile(
                      icon: Icons.edit_outlined,
                      label: l10n.tr('edit'),
                      color: theme.colorScheme.primary,
                      onTap: () => context.push('/accounts/$accountId/edit'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    children: [
                      _MetaRow(label: l10n.tr('accountType'), value: typeLabel),
                      const Divider(height: 16),
                      _MetaRow(
                        label: l10n.tr('status'),
                        value: acc.isArchived
                            ? l10n.tr('accountArchived')
                            : (acc.isActive
                                  ? l10n.tr('active')
                                  : l10n.tr('inactive')),
                      ),
                      const Divider(height: 16),
                      _MetaRow(
                        label: l10n.tr('openingBalanceSource'),
                        value: openingSourceLabel,
                      ),
                      if (snapshot.openingBalanceDate != null) ...[
                        const Divider(height: 16),
                        _MetaRow(
                          label: l10n.tr('openingBalanceDate'),
                          value: df.format(snapshot.openingBalanceDate!),
                        ),
                      ],
                      if (snapshot.lastStatementBalanceMinor != null) ...[
                        const Divider(height: 16),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                l10n.tr('lastStatementBalance'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                MoneyText(
                                  amountMinor:
                                      snapshot.lastStatementBalanceMinor!,
                                  currency: curr,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (snapshot.lastStatementBalanceDate != null)
                                  Text(
                                    df.format(
                                      snapshot.lastStatementBalanceDate!,
                                    ),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ],
                      const Divider(height: 16),
                      _MetaRow(
                        label: l10n.tr('createdDate'),
                        value: df.format(acc.createdAt),
                      ),
                      if (acc.description != null &&
                          acc.description!.trim().isNotEmpty) ...[
                        const Divider(height: 16),
                        _MetaRow(
                          label: l10n.tr('description'),
                          value: acc.description!,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 18),
              SectionHeader(title: l10n.tr('accountLedger')),
              const SizedBox(height: 8),
              if (ledger.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Center(
                      child: Text(
                        l10n.tr('empty'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                )
              else
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < ledger.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            indent: 64,
                            color: theme.colorScheme.outlineVariant.withValues(
                              alpha: 0.4,
                            ),
                          ),
                        _LedgerTile(entry: ledger[i], accountId: accountId),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

Future<String?> _showDeletionImpactDialog(
  BuildContext context, {
  required AccountDeletionImpact impact,
  required CurrencyCode currency,
}) {
  final l10n = AppLocalizations.of(context);
  final theme = Theme.of(context);
  final b = theme.brightness;
  final df = intl.DateFormat('dd/MM/yyyy');

  final rows = <(String, int)>[
    if (impact.transactions > 0) (l10n.tr('transactions'), impact.transactions),
    if (impact.transfers > 0) (l10n.tr('transfers'), impact.transfers),
    if (impact.debts > 0) (l10n.tr('debts'), impact.debts),
    if (impact.debtPayments > 0)
      (l10n.tr('paymentHistory'), impact.debtPayments),
    if (impact.recurringRules > 0)
      (l10n.tr('recurringCandidates'), impact.recurringRules),
    if (impact.subscriptions > 0)
      (l10n.tr('subscriptions'), impact.subscriptions),
    if (impact.budgets > 0) (l10n.tr('reviewSectionBudgets'), impact.budgets),
    if (impact.savingsGoals > 0)
      (l10n.tr('reviewSectionSavings'), impact.savingsGoals),
    if (impact.statementImportFiles > 0)
      (l10n.tr('statementImportTitle'), impact.statementImportFiles),
  ];

  final isBlocked = !impact.canDelete;

  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l10n.tr('deleteImpactTitle')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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
                  amountMinor: impact.openingBalanceMinor,
                  currency: currency,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            if (impact.openingBalanceDate != null) ...[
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
                    df.format(impact.openingBalanceDate!),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.tr('currentBalance'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                MoneyText(
                  amountMinor: impact.currentBalanceMinor,
                  currency: currency,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            const Divider(height: 18),
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.tr('linkedRecordsCount'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Text(
                  '${impact.totalRecords}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            if (rows.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final (label, count) in rows)
                Padding(
                  padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(label, style: theme.textTheme.bodySmall),
                      ),
                      Text(
                        '$count',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            if (isBlocked) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsetsDirectional.all(10),
                decoration: BoxDecoration(
                  color: WhatMashColors.debtFor(b).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: WhatMashColors.debtFor(b).withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 16,
                      color: WhatMashColors.debtFor(b),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            impact.hasDependencies
                                ? l10n.tr('deleteBlockedHasRecords')
                                : l10n.tr('deleteBlockedOpeningBalance'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            l10n.tr('archiveAccountHint'),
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
            ] else ...[
              const SizedBox(height: 12),
              Text(
                l10n.tr('deletionAllowedHint'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(l10n.tr('cancel')),
        ),
        if (isBlocked)
          FilledButton.icon(
            onPressed: () => Navigator.of(ctx).pop('archive'),
            icon: const Icon(Icons.archive_outlined, size: 18),
            label: Text(l10n.tr('archiveAccount')),
          )
        else
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: WhatMashColors.expenseFor(b),
            ),
            onPressed: () => Navigator.of(ctx).pop('delete'),
            child: Text(l10n.tr('delete')),
          ),
      ],
    ),
  );
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

class _LedgerTile extends StatelessWidget {
  const _LedgerTile({required this.entry, required this.accountId});

  final ActivityEntry entry;
  final int accountId;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final b = Theme.of(context).brightness;
    final df = intl.DateFormat('dd/MM/yyyy');

    if (entry.isTransfer) {
      final tr = entry.transfer!;
      final isOutgoing = tr.sourceAccountId == accountId;
      final amount = isOutgoing
          ? -tr.sourceAmountMinor
          : tr.destinationAmountMinor;
      final curr = CurrencyCode.fromCode(
        isOutgoing ? tr.sourceCurrency : tr.destinationCurrency,
      );
      final color = WhatMashColors.transferFor(b);
      final title = tr.description.isNotEmpty
          ? tr.description
          : (isOutgoing
                ? '→ ${entry.destinationAccountName}'
                : '← ${entry.sourceAccountName}');
      return ListTile(
        onTap: () => context.push('/transactions/transfer?transferId=${tr.id}'),
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.14),
          child: Icon(Icons.swap_horiz_rounded, color: color, size: 20),
        ),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text('${l10n.tr('transfer')} • ${df.format(tr.date)}'),
        trailing: MoneyText(
          amountMinor: amount,
          currency: curr,
          showSign: true,
          style: TextStyle(fontWeight: FontWeight.w800, color: color),
        ),
      );
    }

    final tx = entry.transaction!;
    final isVoided = tx.isVoided;
    final theme = Theme.of(context);
    final curr = CurrencyCode.fromCode(tx.currency);
    final (rawColor, icon, signedMinor) = switch (tx.type) {
      'income' => (
        WhatMashColors.incomeFor(b),
        Icons.south_west_rounded,
        tx.amountMinor,
      ),
      'expense' => (
        WhatMashColors.expenseFor(b),
        Icons.north_east_rounded,
        -tx.amountMinor,
      ),
      'debt_collection' => (
        WhatMashColors.incomeFor(b),
        Icons.payments_rounded,
        tx.amountMinor,
      ),
      _ => (
        WhatMashColors.debtFor(b),
        Icons.handshake_rounded,
        -tx.amountMinor,
      ),
    };
    final color = isVoided
        ? theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.65)
        : rawColor;

    final title = tx.description.isNotEmpty
        ? tx.description
        : (entry.category != null
              ? localizedCategoryName(entry.category!, l10n)
              : l10n.tr(
                  tx.type == 'debt_collection'
                      ? 'debtCollection'
                      : (tx.type == 'debt_repayment'
                            ? 'debtRepayment'
                            : tx.type),
                ));

    return ListTile(
      onTap: (tx.type == 'income' || tx.type == 'expense')
          ? () =>
                context.push('/transactions/new?type=${tx.type}&txId=${tx.id}')
          : null,
      leading: CircleAvatar(
        backgroundColor: color.withValues(alpha: isVoided ? 0.10 : 0.14),
        child: Icon(
          entry.category != null
              ? iconFromName(entry.category!.iconName)
              : icon,
          color: color,
          size: 20,
        ),
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          color: isVoided ? color : null,
          decoration: isVoided ? TextDecoration.lineThrough : null,
        ),
      ),
      subtitle: Wrap(
        spacing: 6,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            df.format(tx.date),
            style: isVoided ? TextStyle(color: color) : null,
          ),
          if (isVoided)
            Container(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 6,
                vertical: 1,
              ),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: Text(
                l10n.tr('voidedBadge'),
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
      trailing: MoneyText(
        amountMinor: signedMinor,
        currency: curr,
        showSign: true,
        style: TextStyle(
          fontWeight: FontWeight.w800,
          color: color,
          decoration: isVoided ? TextDecoration.lineThrough : null,
        ),
      ),
    );
  }
}
