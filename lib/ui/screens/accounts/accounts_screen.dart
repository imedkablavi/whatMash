import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../providers/app_providers.dart';
import '../../../services/balance_service.dart';
import '../../widgets/common_widgets.dart';

class AccountsScreen extends ConsumerWidget {
  const AccountsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final banksAsync = ref.watch(banksWithAccountsProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('banksAndAccounts')),
        actions: [
          IconButton(
            tooltip: l10n.tr('statementImportTitle'),
            icon: const Icon(Icons.upload_file_rounded),
            onPressed: () => context.push('/statements'),
          ),
          IconButton(
            tooltip: l10n.tr('addBank'),
            icon: const Icon(Icons.add_business_outlined),
            onPressed: () => context.push('/accounts/bank/new'),
          ),
        ],
      ),
      body: banksAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('${l10n.tr('error')}: $err'),
          ),
        ),
        data: (banks) {
          if (banks.isEmpty) {
            return EmptyStateView(
              icon: Icons.account_balance_rounded,
              title: l10n.tr('banksAndAccounts'),
              subtitle: l10n.tr('noBanksHint'),
              actionLabel: l10n.tr('addBank'),
              onAction: () => context.push('/accounts/bank/new'),
            );
          }

          var overall = const CurrencyTotals();
          for (final b in banks) {
            for (final a in b.accounts) {
              if (!BalanceService.isEligibleForAvailableBalance(
                a.account,
                b.bank,
              )) {
                continue;
              }
              overall = overall.add(a.currency, a.currentBalanceMinor);
            }
          }

          return ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 96),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CurrencyTotalsPair(
                        label: l10n.tr('availableBalance'),
                        totals: overall,
                        tryColor: theme.colorScheme.primary,
                        usdColor: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.tr('noMixedCurrenciesHint'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => context.push('/accounts/bank/new'),
                      icon: const Icon(Icons.add_business_rounded, size: 18),
                      label: Text(l10n.tr('addBank')),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => context.push('/accounts/new'),
                      icon: const Icon(Icons.add_card_rounded, size: 18),
                      label: Text(l10n.tr('addAccount')),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              for (final bankItem in banks) ...[
                _BankGroupCard(item: bankItem),
                const SizedBox(height: 12),
              ],
            ],
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'accounts_fab',
        onPressed: () => _showAddOptions(context),
        icon: const Icon(Icons.add),
        label: Text(l10n.tr('add')),
      ),
    );
  }

  Future<void> _showAddOptions(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.add_business_rounded),
              title: Text(l10n.tr('addBank')),
              onTap: () {
                Navigator.of(ctx).pop();
                context.push('/accounts/bank/new');
              },
            ),
            ListTile(
              leading: const Icon(Icons.add_card_rounded),
              title: Text(l10n.tr('addAccount')),
              onTap: () {
                Navigator.of(ctx).pop();
                context.push('/accounts/new');
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

class _BankGroupCard extends StatelessWidget {
  const _BankGroupCard({required this.item});

  final BankWithAccounts item;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final bank = item.bank;
    final accent = WhatMashColors.parseHex(
      bank.colorHex,
      fallback: theme.colorScheme.primary,
    );

    final typeLabel = switch (bank.type) {
      'cash' => l10n.tr('typeCash'),
      'personal_wallet' => l10n.tr('typePersonalWallet'),
      'other' => l10n.tr('typeOther'),
      _ => l10n.tr('typeBank'),
    };

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 8, 12),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: bank.isActive ? 0.08 : 0.04),
              border: Border(
                bottom: BorderSide(
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: 0.45,
                  ),
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    iconFromName(bank.iconName),
                    color: accent,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              bank.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _StatusPill(
                            active: bank.isActive,
                            label: bank.isActive
                                ? l10n.tr('active')
                                : l10n.tr('inactive'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        typeLabel,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: l10n.tr('addAccount'),
                  icon: const Icon(Icons.add_circle_outline_rounded, size: 22),
                  onPressed: () =>
                      context.push('/accounts/new?bankId=${bank.id}'),
                ),
                IconButton(
                  tooltip: l10n.tr('editBank'),
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: () =>
                      context.push('/accounts/bank/${bank.id}/edit'),
                ),
              ],
            ),
          ),
          if (item.accounts.isNotEmpty) ...[
            if (item.activeAccounts.isNotEmpty || !bank.isActive)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 14, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CurrencyTotalsPair(totals: item.totals, compact: true),
                    if (!bank.isActive) ...[
                      const SizedBox(height: 4),
                      Text(
                        l10n.tr('excludedFromTotals'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            for (var i = 0; i < item.activeAccounts.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  indent: 58,
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: 0.4,
                  ),
                ),
              _AccountRow(accountItem: item.activeAccounts[i], accent: accent),
            ],
            if (item.inactiveOrArchivedAccounts.isNotEmpty) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 14, 6),
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.4,
                ),
                child: Text(
                  '${l10n.tr('inactiveAndArchivedSection')} (${item.inactiveOrArchivedAccounts.length})',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (
                var i = 0;
                i < item.inactiveOrArchivedAccounts.length;
                i++
              ) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: 58,
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.4,
                    ),
                  ),
                _AccountRow(
                  accountItem: item.inactiveOrArchivedAccounts[i],
                  accent: accent,
                ),
              ],
            ],
          ] else
            Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.tr('noAccountsYet'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () =>
                        context.push('/accounts/new?bankId=${bank.id}'),
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(l10n.tr('addAccount')),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _AccountRow extends StatelessWidget {
  const _AccountRow({required this.accountItem, required this.accent});

  final AccountWithBalance accountItem;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final acc = accountItem.account;
    final curr = accountItem.currency;

    final isCreditCard = acc.accountType == 'credit_card';
    final typeLabel = switch (acc.accountType) {
      'savings' => l10n.tr('accSavings'),
      'wallet' => l10n.tr('accWallet'),
      'cash' => l10n.tr('accCash'),
      'credit_card' => l10n.tr('accCreditCard'),
      'other' => l10n.tr('accOther'),
      _ => l10n.tr('accCurrent'),
    };
    final maskedSuffix =
        (acc.maskedAccountNumber != null &&
            acc.maskedAccountNumber!.trim().isNotEmpty)
        ? ' • ${acc.maskedAccountNumber!.trim()}'
        : '';

    final balanceColor = accountItem.currentBalanceMinor < 0
        ? WhatMashColors.expenseFor(theme.brightness)
        : (acc.isActive
              ? theme.colorScheme.onSurface
              : theme.colorScheme.onSurfaceVariant);

    return ListTile(
      onTap: () => context.push('/accounts/${acc.id}'),
      leading: CircleAvatar(
        backgroundColor: isCreditCard
            ? WhatMashColors.debtFor(theme.brightness).withValues(alpha: 0.14)
            : accent.withValues(alpha: 0.1),
        child: isCreditCard
            ? Icon(
                Icons.credit_card_rounded,
                color: WhatMashColors.debtFor(theme.brightness),
                size: 20,
              )
            : Text(
                curr.symbol,
                style: TextStyle(
                  color: accent,
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                ),
              ),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              acc.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: acc.isActive ? null : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (acc.isArchived) ...[
            const SizedBox(width: 6),
            _StatusPill(active: false, label: l10n.tr('archived')),
          ] else if (!acc.isActive) ...[
            const SizedBox(width: 6),
            _StatusPill(active: false, label: l10n.tr('inactive')),
          ],
        ],
      ),
      subtitle: Text('$typeLabel • ${curr.code}$maskedSuffix'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MoneyText(
            amountMinor: accountItem.currentBalanceMinor,
            currency: curr,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: balanceColor,
            ),
          ),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right_rounded, size: 18),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.active, required this.label});

  final bool active;
  final String label;

  @override
  Widget build(BuildContext context) {
    final b = Theme.of(context).brightness;
    final color = active
        ? WhatMashColors.incomeFor(b)
        : Theme.of(context).colorScheme.outline;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
