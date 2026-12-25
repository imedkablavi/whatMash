import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/bank_account_repository.dart';
import '../../../data/repositories/transaction_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class TransactionsScreen extends ConsumerStatefulWidget {
  const TransactionsScreen({super.key});

  @override
  ConsumerState<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends ConsumerState<TransactionsScreen> {
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  String _typeFilter = 'all'; // all, income, expense, transfer, debt
  DateTime? _startDate;
  DateTime? _endDate;
  int? _bankId;
  int? _accountId;
  CurrencyCode? _currency;
  int? _categoryId;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool get _hasAdvancedFilter =>
      _startDate != null ||
      _endDate != null ||
      _bankId != null ||
      _accountId != null ||
      _currency != null ||
      _categoryId != null;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    final feedAsync = ref.watch(activityFeedProvider);
    final accounts =
        ref.watch(accountsWithBalancesProvider).valueOrNull ?? const [];
    final banks = ref.watch(banksProvider).valueOrNull ?? const <Bank>[];
    final categories =
        ref.watch(allCategoriesProvider).valueOrNull ?? const <Category>[];

    final accountMap = {for (final a in accounts) a.account.id: a};

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('transactions')),
        actions: [
          IconButton(
            tooltip: l10n.tr('statementImportTitle'),
            icon: const Icon(Icons.upload_file_rounded),
            onPressed: () => context.push('/statements'),
          ),
          IconButton(
            tooltip: l10n.tr('filters'),
            icon: _hasAdvancedFilter
                ? Badge(smallSize: 8, child: const Icon(Icons.tune_rounded))
                : const Icon(Icons.tune_rounded),
            onPressed: () => _openFilterSheet(
              context,
              banks: banks,
              accounts: accounts,
              categories: categories,
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 16, 8),
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: l10n.tr('search'),
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _searchQuery = '');
                        },
                      )
                    : null,
              ),
              onChanged: (v) => setState(() => _searchQuery = v.trim()),
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 16),
              children: [
                _buildTypeChip('all', l10n.tr('all')),
                const SizedBox(width: 8),
                _buildTypeChip('income', l10n.tr('income')),
                const SizedBox(width: 8),
                _buildTypeChip('expense', l10n.tr('expense')),
                const SizedBox(width: 8),
                _buildTypeChip('transfer', l10n.tr('transfer')),
                const SizedBox(width: 8),
                _buildTypeChip('debt', l10n.tr('debts')),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: feedAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) =>
                  Center(child: Text('${l10n.tr('error')}: $err')),
              data: (entries) {
                final filtered = entries
                    .where((e) => _matchesFilters(e, accountMap))
                    .toList();

                if (filtered.isEmpty) {
                  return EmptyStateView(
                    icon: Icons.receipt_long_outlined,
                    title: l10n.tr('empty'),
                    subtitle: l10n.tr('noRecentTransactions'),
                    actionLabel: l10n.tr('addExpense'),
                    onAction: () =>
                        context.push('/transactions/new?type=expense'),
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 16, 96),
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final entry = filtered[index];
                    return _ActivityCard(
                      entry: entry,
                      onEdit: () => _onEdit(entry),
                      onDelete: () => _onDelete(entry),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'transactions_fab',
        onPressed: () => _showAddSheet(context),
        icon: const Icon(Icons.add),
        label: Text(l10n.tr('add')),
        backgroundColor: theme.colorScheme.primaryContainer,
        foregroundColor: theme.colorScheme.onPrimaryContainer,
      ),
    );
  }

  Widget _buildTypeChip(String value, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _typeFilter == value,
      onSelected: (_) => setState(() => _typeFilter = value),
    );
  }

  bool _matchesFilters(
    ActivityEntry entry,
    Map<int, AccountWithBalance> accountMap,
  ) {
    if (_startDate != null && entry.date.isBefore(_startDate!)) return false;
    if (_endDate != null) {
      final endInclusive = DateTime(
        _endDate!.year,
        _endDate!.month,
        _endDate!.day,
        23,
        59,
        59,
        999,
      );
      if (entry.date.isAfter(endInclusive)) return false;
    }

    if (_typeFilter == 'income' && entry.entryType != 'income') return false;
    if (_typeFilter == 'expense' && entry.entryType != 'expense') return false;
    if (_typeFilter == 'transfer' && !entry.isTransfer) return false;
    if (_typeFilter == 'debt' &&
        entry.entryType != 'debt_repayment' &&
        entry.entryType != 'debt_collection') {
      return false;
    }

    final q = _searchQuery.toLowerCase();
    if (entry.isTransfer) {
      if (_categoryId != null) return false;
      final tr = entry.transfer!;
      if (_accountId != null &&
          tr.sourceAccountId != _accountId &&
          tr.destinationAccountId != _accountId) {
        return false;
      }
      if (_bankId != null) {
        final sb = accountMap[tr.sourceAccountId]?.bank.id;
        final db = accountMap[tr.destinationAccountId]?.bank.id;
        if (sb != _bankId && db != _bankId) return false;
      }
      if (_currency != null &&
          tr.sourceCurrency != _currency!.code &&
          tr.destinationCurrency != _currency!.code) {
        return false;
      }
      if (q.isNotEmpty) {
        final text = [
          tr.description,
          tr.notes ?? '',
          tr.reference ?? '',
          entry.sourceAccountName ?? '',
          entry.destinationAccountName ?? '',
          entry.sourceBankName ?? '',
          entry.destinationBankName ?? '',
        ].join(' ').toLowerCase();
        if (!text.contains(q)) return false;
      }
      return true;
    }

    final tx = entry.transaction!;
    if (_accountId != null && tx.accountId != _accountId) return false;
    if (_bankId != null && accountMap[tx.accountId]?.bank.id != _bankId) {
      return false;
    }
    if (_currency != null && tx.currency != _currency!.code) return false;
    if (_categoryId != null && tx.categoryId != _categoryId) return false;
    if (q.isNotEmpty) {
      final text = [
        tx.description,
        tx.notes ?? '',
        tx.reference ?? '',
        entry.accountName ?? '',
        entry.bankName ?? '',
        entry.category?.nameAr ?? '',
        entry.category?.nameTr ?? '',
        entry.category?.customName ?? '',
      ].join(' ').toLowerCase();
      if (!text.contains(q)) return false;
    }
    return true;
  }

  void _onEdit(ActivityEntry entry) {
    final l10n = AppLocalizations.of(context);
    if (entry.isTransfer) {
      context.push('/transactions/transfer?transferId=${entry.transfer!.id}');
      return;
    }
    final tx = entry.transaction!;
    if (tx.type == 'income' || tx.type == 'expense') {
      context.push('/transactions/new?type=${tx.type}&txId=${tx.id}');
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(l10n.tr('protectedEntityDelete')),
        action: SnackBarAction(
          label: l10n.tr('navDebts'),
          onPressed: () => context.go('/debts'),
        ),
      ),
    );
  }

  Future<void> _onDelete(ActivityEntry entry) async {
    final l10n = AppLocalizations.of(context);
    if (!entry.isTransfer &&
        (entry.transaction!.type == 'debt_repayment' ||
            entry.transaction!.type == 'debt_collection')) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('protectedEntityDelete'))));
      return;
    }

    final confirmed = await showConfirmDeleteDialog(context);
    if (!confirmed || !mounted) return;

    try {
      final repo = ref.read(transactionRepoProvider);
      if (entry.isTransfer) {
        await repo.deleteTransfer(entry.transfer!.id);
      } else {
        await repo.deleteTransaction(entry.transaction!.id);
      }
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
    }
  }

  Future<void> _showAddSheet(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final b = Theme.of(context).brightness;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: CircleAvatar(
                backgroundColor: WhatMashColors.incomeFor(
                  b,
                ).withValues(alpha: 0.14),
                child: Icon(
                  Icons.south_west_rounded,
                  color: WhatMashColors.incomeFor(b),
                ),
              ),
              title: Text(l10n.tr('addIncome')),
              onTap: () {
                Navigator.of(ctx).pop();
                context.push('/transactions/new?type=income');
              },
            ),
            ListTile(
              leading: CircleAvatar(
                backgroundColor: WhatMashColors.expenseFor(
                  b,
                ).withValues(alpha: 0.14),
                child: Icon(
                  Icons.north_east_rounded,
                  color: WhatMashColors.expenseFor(b),
                ),
              ),
              title: Text(l10n.tr('addExpense')),
              onTap: () {
                Navigator.of(ctx).pop();
                context.push('/transactions/new?type=expense');
              },
            ),
            ListTile(
              leading: CircleAvatar(
                backgroundColor: WhatMashColors.transferFor(
                  b,
                ).withValues(alpha: 0.14),
                child: Icon(
                  Icons.swap_horiz_rounded,
                  color: WhatMashColors.transferFor(b),
                ),
              ),
              title: Text(l10n.tr('transferMoney')),
              subtitle: Text(l10n.tr('transferNotice')),
              onTap: () {
                Navigator.of(ctx).pop();
                context.push('/transactions/transfer');
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _openFilterSheet(
    BuildContext context, {
    required List<Bank> banks,
    required List<AccountWithBalance> accounts,
    required List<Category> categories,
  }) async {
    final l10n = AppLocalizations.of(context);
    DateTime? start = _startDate;
    DateTime? end = _endDate;
    int? bankId = _bankId;
    int? accountId = _accountId;
    CurrencyCode? currency = _currency;
    int? categoryId = _categoryId;
    final df = intl.DateFormat('dd/MM/yyyy');

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final filteredAccounts = bankId == null
              ? accounts
              : accounts.where((a) => a.bank.id == bankId).toList();
          return SafeArea(
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                20,
                0,
                20,
                20 + MediaQuery.of(ctx).viewInsets.bottom,
              ),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.tr('filters'),
                            style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            setModalState(() {
                              start = null;
                              end = null;
                              bankId = null;
                              accountId = null;
                              currency = null;
                              categoryId = null;
                            });
                          },
                          child: Text(l10n.tr('reset')),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final now = DateTime.now();
                        final picked = await showDateRangePicker(
                          context: ctx,
                          firstDate: DateTime(2015),
                          lastDate: DateTime(now.year + 5),
                          initialDateRange: (start != null && end != null)
                              ? DateTimeRange(start: start!, end: end!)
                              : null,
                        );
                        if (picked != null) {
                          setModalState(() {
                            start = picked.start;
                            end = picked.end;
                          });
                        }
                      },
                      icon: const Icon(Icons.date_range_rounded),
                      label: Text(
                        (start != null && end != null)
                            ? '${df.format(start!)} - ${df.format(end!)}'
                            : l10n.tr('dateRange'),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      children: [
                        ChoiceChip(
                          label: Text(l10n.tr('all')),
                          selected: currency == null,
                          onSelected: (_) =>
                              setModalState(() => currency = null),
                        ),
                        ChoiceChip(
                          label: const Text('TRY (₺)'),
                          selected: currency == CurrencyCode.tryCurrency,
                          onSelected: (_) => setModalState(
                            () => currency = CurrencyCode.tryCurrency,
                          ),
                        ),
                        ChoiceChip(
                          label: const Text(r'USD ($)'),
                          selected: currency == CurrencyCode.usd,
                          onSelected: (_) =>
                              setModalState(() => currency = CurrencyCode.usd),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    DropdownButtonFormField<int?>(
                      key: ValueKey('t_bank_$bankId'),
                      initialValue: bankId,
                      decoration: InputDecoration(labelText: l10n.tr('bank')),
                      items: [
                        DropdownMenuItem<int?>(
                          value: null,
                          child: Text(l10n.tr('all')),
                        ),
                        for (final b in banks)
                          DropdownMenuItem<int?>(
                            value: b.id,
                            child: Text(b.name),
                          ),
                      ],
                      onChanged: (v) => setModalState(() {
                        bankId = v;
                        accountId = null;
                      }),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int?>(
                      key: ValueKey('t_acc_${bankId}_$accountId'),
                      initialValue:
                          filteredAccounts.any((a) => a.account.id == accountId)
                          ? accountId
                          : null,
                      decoration: InputDecoration(
                        labelText: l10n.tr('account'),
                      ),
                      items: [
                        DropdownMenuItem<int?>(
                          value: null,
                          child: Text(l10n.tr('all')),
                        ),
                        for (final a in filteredAccounts)
                          DropdownMenuItem<int?>(
                            value: a.account.id,
                            child: Text(
                              '${a.account.name} (${a.account.currency})',
                            ),
                          ),
                      ],
                      onChanged: (v) => setModalState(() => accountId = v),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int?>(
                      key: ValueKey('t_cat_$categoryId'),
                      initialValue: categoryId,
                      decoration: InputDecoration(
                        labelText: l10n.tr('category'),
                      ),
                      items: [
                        DropdownMenuItem<int?>(
                          value: null,
                          child: Text(l10n.tr('all')),
                        ),
                        for (final c in categories)
                          DropdownMenuItem<int?>(
                            value: c.id,
                            child: Text(localizedCategoryName(c, l10n)),
                          ),
                      ],
                      onChanged: (v) => setModalState(() => categoryId = v),
                    ),
                    const SizedBox(height: 18),
                    FilledButton(
                      onPressed: () {
                        setState(() {
                          _startDate = start;
                          _endDate = end;
                          _bankId = bankId;
                          _accountId = accountId;
                          _currency = currency;
                          _categoryId = categoryId;
                        });
                        Navigator.of(ctx).pop();
                      },
                      child: Text(l10n.tr('confirm')),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ActivityCard extends StatelessWidget {
  const _ActivityCard({
    required this.entry,
    required this.onEdit,
    required this.onDelete,
  });

  final ActivityEntry entry;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final df = intl.DateFormat('dd/MM/yyyy');

    if (entry.isTransfer) {
      final tr = entry.transfer!;
      final color = WhatMashColors.transferFor(b);
      final srcCurr = CurrencyCode.fromCode(tr.sourceCurrency);
      final dstCurr = CurrencyCode.fromCode(tr.destinationCurrency);
      final isCross = srcCurr != dstCurr;

      return Card(
        child: ListTile(
          onTap: onEdit,
          leading: CircleAvatar(
            backgroundColor: color.withValues(alpha: 0.14),
            child: Icon(Icons.swap_horiz_rounded, color: color, size: 22),
          ),
          title: Text(
            tr.description.isNotEmpty
                ? tr.description
                : '${entry.sourceAccountName} → ${entry.destinationAccountName}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            '${entry.sourceAccountName} → ${entry.destinationAccountName} • ${df.format(tr.date)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  MoneyText(
                    amountMinor: tr.sourceAmountMinor,
                    currency: srcCurr,
                    style: TextStyle(fontWeight: FontWeight.w800, color: color),
                  ),
                  if (isCross)
                    MoneyText(
                      amountMinor: tr.destinationAmountMinor,
                      currency: dstCurr,
                      style: theme.textTheme.labelSmall?.copyWith(color: color),
                    ),
                ],
              ),
              PopupMenuButton<String>(
                iconSize: 20,
                onSelected: (v) {
                  if (v == 'edit') onEdit();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'edit', child: Text(l10n.tr('edit'))),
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
        ),
      );
    }

    final tx = entry.transaction!;
    final curr = CurrencyCode.fromCode(tx.currency);
    final isDebtTx =
        tx.type == 'debt_repayment' || tx.type == 'debt_collection';

    final (color, icon, signedMinor, typeLabel) = switch (tx.type) {
      'income' => (
        WhatMashColors.incomeFor(b),
        Icons.south_west_rounded,
        tx.amountMinor,
        l10n.tr('income'),
      ),
      'expense' => (
        WhatMashColors.expenseFor(b),
        Icons.north_east_rounded,
        -tx.amountMinor,
        l10n.tr('expense'),
      ),
      'debt_collection' => (
        WhatMashColors.incomeFor(b),
        Icons.payments_rounded,
        tx.amountMinor,
        l10n.tr('debtCollection'),
      ),
      _ => (
        WhatMashColors.debtFor(b),
        Icons.handshake_rounded,
        -tx.amountMinor,
        l10n.tr('debtRepayment'),
      ),
    };

    final title = tx.description.isNotEmpty
        ? tx.description
        : (entry.category != null
              ? localizedCategoryName(entry.category!, l10n)
              : typeLabel);

    return Card(
      child: ListTile(
        onTap: onEdit,
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.14),
          child: Icon(
            entry.category != null
                ? iconFromName(entry.category!.iconName)
                : icon,
            color: color,
            size: 21,
          ),
        ),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          '${entry.accountName ?? ''} • ${df.format(tx.date)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            MoneyText(
              amountMinor: signedMinor,
              currency: curr,
              showSign: true,
              style: TextStyle(fontWeight: FontWeight.w800, color: color),
            ),
            if (!isDebtTx)
              PopupMenuButton<String>(
                iconSize: 20,
                onSelected: (v) {
                  if (v == 'edit') onEdit();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'edit', child: Text(l10n.tr('edit'))),
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(
                      l10n.tr('delete'),
                      style: TextStyle(color: WhatMashColors.expenseFor(b)),
                    ),
                  ),
                ],
              )
            else
              IconButton(
                tooltip: l10n.tr('navDebts'),
                icon: const Icon(Icons.lock_outline_rounded, size: 18),
                onPressed: onEdit,
              ),
          ],
        ),
      ),
    );
  }
}
