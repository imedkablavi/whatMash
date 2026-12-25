import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/export/review_exporter.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../../services/monthly_review_service.dart';
import '../../../services/report_service.dart';
import '../../widgets/common_widgets.dart';

class MonthlyReviewScreen extends ConsumerStatefulWidget {
  const MonthlyReviewScreen({super.key});

  @override
  ConsumerState<MonthlyReviewScreen> createState() =>
      _MonthlyReviewScreenState();
}

class _MonthlyReviewScreenState extends ConsumerState<MonthlyReviewScreen> {
  late int _year;
  late int _month;
  MonthlyReviewData? _data;
  bool _loading = true;
  bool _refreshing = false;
  String? _exportingFormat;
  String? _error;
  int _loadVersion = 0;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _year = now.year;
    _month = now.month;
    _loadReview(forceRegenerate: false);
  }

  Future<void> _loadReview({required bool forceRegenerate}) async {
    final version = ++_loadVersion;
    setState(() {
      if (_data == null || !forceRegenerate) {
        _loading = true;
      } else {
        _refreshing = true;
      }
      _error = null;
    });

    try {
      final service = ref.read(monthlyReviewServiceProvider);
      MonthlyReviewData? result;
      if (!forceRegenerate) {
        result = await service.getStoredSnapshot(_year, _month);
      }
      result ??= await service.generateReview(
        _year,
        _month,
        saveSnapshot: true,
      );
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _data = result;
        _loading = false;
        _refreshing = false;
      });
    } catch (e) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _error = e.toString();
        _loading = false;
        _refreshing = false;
      });
    }
  }

  void _shiftMonth(int delta) {
    final next = DateTime(_year, _month + delta, 1);
    setState(() {
      _year = next.year;
      _month = next.month;
      _data = null;
    });
    _loadReview(forceRegenerate: false);
  }

  Future<void> _export(String format) async {
    final data = _data;
    if (data == null || _exportingFormat != null) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _exportingFormat = format);
    try {
      await const ReviewExporter().saveAndShare(data: data, format: format);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('reviewExported'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _exportingFormat = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final monthDate = DateTime(_year, _month, 1);
    final monthLabel = intl.DateFormat.yMMMM(
      l10n.locale.languageCode,
    ).format(monthDate);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('monthlyReviewTitle')),
        actions: [
          IconButton(
            tooltip: l10n.tr('refreshReview'),
            icon: _refreshing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
            onPressed: (_loading || _refreshing)
                ? null
                : () => _loadReview(forceRegenerate: true),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadReview(forceRegenerate: true),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
              sliver: SliverList.list(
                children: [
                  _ReadOnlyBanner(text: l10n.tr('reviewReadOnlyNote')),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            onPressed: () => _shiftMonth(-1),
                            icon: Icon(
                              l10n.isArabic
                                  ? Icons.chevron_right_rounded
                                  : Icons.chevron_left_rounded,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              monthLabel,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => _shiftMonth(1),
                            icon: Icon(
                              l10n.isArabic
                                  ? Icons.chevron_left_rounded
                                  : Icons.chevron_right_rounded,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
            if (_loading)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyStateView(
                  icon: Icons.error_outline_rounded,
                  title: l10n.tr('error'),
                  subtitle: _error,
                  actionLabel: l10n.tr('refreshReview'),
                  onAction: () => _loadReview(forceRegenerate: true),
                ),
              )
            else if (_data != null)
              SliverPadding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 32),
                sliver: SliverList.list(
                  children: [
                    if (_data!.isOutdated) ...[
                      _OutdatedBanner(
                        text: l10n.tr('reviewOutdatedBanner'),
                        actionLabel: l10n.tr('refreshReview'),
                        busy: _refreshing,
                        onRefresh: () => _loadReview(forceRegenerate: true),
                      ),
                      const SizedBox(height: 12),
                    ],
                    _ExportRow(
                      exportingFormat: _exportingFormat,
                      onExport: _export,
                      l10n: l10n,
                    ),
                    const SizedBox(height: 16),
                    _IncomeExpenseSection(data: _data!, l10n: l10n),
                    const SizedBox(height: 12),
                    _SubscriptionsSection(data: _data!, l10n: l10n),
                    const SizedBox(height: 12),
                    _DebtsSection(data: _data!, l10n: l10n),
                    const SizedBox(height: 12),
                    _BudgetsSection(data: _data!, l10n: l10n),
                    const SizedBox(height: 12),
                    _SavingsSection(data: _data!, l10n: l10n),
                    const SizedBox(height: 12),
                    _CategoriesSection(data: _data!, l10n: l10n),
                    const SizedBox(height: 12),
                    _TodoSection(data: _data!, l10n: l10n, brightness: b),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ReadOnlyBanner extends StatelessWidget {
  const _ReadOnlyBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 12,
        vertical: 9,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(
            Icons.visibility_outlined,
            size: 18,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OutdatedBanner extends StatelessWidget {
  const _OutdatedBanner({
    required this.text,
    required this.actionLabel,
    required this.busy,
    required this.onRefresh,
  });

  final String text;
  final String actionLabel;
  final bool busy;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final amber = WhatMashColors.debtFor(theme.brightness);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: amber.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: amber.withValues(alpha: 0.55)),
      ),
      child: Row(
        children: [
          Icon(Icons.update_rounded, color: amber),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: busy ? null : onRefresh,
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }
}

class _ExportRow extends StatelessWidget {
  const _ExportRow({
    required this.exportingFormat,
    required this.onExport,
    required this.l10n,
  });

  final String? exportingFormat;
  final ValueChanged<String> onExport;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final busy = exportingFormat != null;
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: busy ? null : () => onExport('pdf'),
            icon: exportingFormat == 'pdf'
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.picture_as_pdf_outlined, size: 18),
            label: Text(
              l10n.tr('exportPdf'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: busy ? null : () => onExport('xlsx'),
            icon: exportingFormat == 'xlsx'
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.table_chart_outlined, size: 18),
            label: Text(
              l10n.tr('exportXlsx'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: busy ? null : () => onExport('csv'),
            icon: exportingFormat == 'csv'
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.description_outlined, size: 18),
            label: Text(
              l10n.tr('exportCsv'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
    );
  }
}

class _ReviewSectionCard extends StatelessWidget {
  const _ReviewSectionCard({
    required this.icon,
    required this.title,
    required this.child,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class _IncomeExpenseSection extends StatelessWidget {
  const _IncomeExpenseSection({required this.data, required this.l10n});

  final MonthlyReviewData data;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final b = theme.brightness;
    final incomeColor = WhatMashColors.incomeFor(b);
    final expenseColor = WhatMashColors.expenseFor(b);

    return _ReviewSectionCard(
      icon: Icons.account_balance_wallet_outlined,
      title: l10n.tr('reviewSectionIncomeExpense'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CurrencyTotalsPair(
            totals: data.summary.income,
            label: l10n.tr('income'),
            tryColor: incomeColor,
            usdColor: incomeColor,
            compact: true,
          ),
          const SizedBox(height: 10),
          CurrencyTotalsPair(
            totals: data.summary.expense,
            label: l10n.tr('expense'),
            tryColor: expenseColor,
            usdColor: expenseColor,
            compact: true,
          ),
          const SizedBox(height: 10),
          CurrencyTotalsPair(
            totals: data.summary.net,
            label: l10n.tr('netCashFlow'),
            showSign: true,
            compact: true,
          ),
          const Divider(height: 22),
          Text(
            l10n.tr('periodPreviousMonth'),
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          _DeltaRow(
            label: l10n.tr('income'),
            delta: data.incomeDelta,
            positiveIsGood: true,
          ),
          const SizedBox(height: 6),
          _DeltaRow(
            label: l10n.tr('expense'),
            delta: data.expenseDelta,
            positiveIsGood: false,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                '${l10n.tr('transactions')}: ${data.summary.transactionCount}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              Text(
                '${l10n.tr('transfers')}: ${data.summary.transferCount}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DeltaRow extends StatelessWidget {
  const _DeltaRow({
    required this.label,
    required this.delta,
    required this.positiveIsGood,
  });

  final String label;
  final CurrencyTotals delta;
  final bool positiveIsGood;

  Color _colorFor(int minor, Brightness b) {
    if (minor == 0) return WhatMashColors.transferFor(b);
    final good = positiveIsGood ? minor > 0 : minor < 0;
    return good ? WhatMashColors.incomeFor(b) : WhatMashColors.expenseFor(b);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final b = theme.brightness;
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        MoneyText(
          amountMinor: delta.tryMinor,
          currency: CurrencyCode.tryCurrency,
          showSign: true,
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: _colorFor(delta.tryMinor, b),
          ),
        ),
        const SizedBox(width: 12),
        MoneyText(
          amountMinor: delta.usdMinor,
          currency: CurrencyCode.usd,
          showSign: true,
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: _colorFor(delta.usdMinor, b),
          ),
        ),
      ],
    );
  }
}

class _SubscriptionsSection extends StatelessWidget {
  const _SubscriptionsSection({required this.data, required this.l10n});

  final MonthlyReviewData data;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return _ReviewSectionCard(
      icon: Icons.autorenew_rounded,
      title: l10n.tr('reviewSectionSubscriptions'),
      trailing: Chip(
        visualDensity: VisualDensity.compact,
        label: Text('${data.activeSubscriptionsCount}'),
      ),
      child: Column(
        children: [
          CurrencyTotalsPair(
            totals: data.subscriptionsPaid,
            label: l10n.tr('paidInPeriod'),
            compact: true,
          ),
          const SizedBox(height: 10),
          CurrencyTotalsPair(
            totals: data.subscriptionsMonthlyCommitment,
            label: l10n.tr('monthlyCommitment'),
            compact: true,
          ),
        ],
      ),
    );
  }
}

class _DebtsSection extends StatelessWidget {
  const _DebtsSection({required this.data, required this.l10n});

  final MonthlyReviewData data;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final b = theme.brightness;
    final d = data.debtReport;

    return _ReviewSectionCard(
      icon: Icons.handshake_outlined,
      title: l10n.tr('reviewSectionDebts'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CurrencyTotalsPair(
            totals: d.periodRepayments,
            label: l10n.tr('debtRepayment'),
            compact: true,
          ),
          const SizedBox(height: 10),
          CurrencyTotalsPair(
            totals: d.periodCollections,
            label: l10n.tr('debtCollection'),
            compact: true,
          ),
          const SizedBox(height: 10),
          CurrencyTotalsPair(
            totals: d.outstandingOwedByMe,
            label: l10n.tr('owedByMe'),
            tryColor: WhatMashColors.expenseFor(b),
            usdColor: WhatMashColors.expenseFor(b),
            compact: true,
          ),
          const SizedBox(height: 10),
          CurrencyTotalsPair(
            totals: d.outstandingOwedToMe,
            label: l10n.tr('owedToMe'),
            tryColor: WhatMashColors.incomeFor(b),
            usdColor: WhatMashColors.incomeFor(b),
            compact: true,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                '${l10n.tr('statusActive')}: ${d.activeDebtCount}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              Text(
                '${l10n.tr('statusOverdue')}: ${d.overdueDebtCount}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: d.overdueDebtCount > 0
                      ? WhatMashColors.expenseFor(b)
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
              Text(
                '${l10n.tr('statusPaid')}: ${d.paidDebtCount}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BudgetsSection extends StatelessWidget {
  const _BudgetsSection({required this.data, required this.l10n});

  final MonthlyReviewData data;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final b = theme.brightness;

    return _ReviewSectionCard(
      icon: Icons.pie_chart_outline_rounded,
      title: l10n.tr('reviewSectionBudgets'),
      child: data.budgetRows.isEmpty
          ? Text(
              l10n.tr('noBudgetsYet'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          : Column(
              children: [
                for (var i = 0; i < data.budgetRows.length; i++) ...[
                  if (i > 0) const Divider(height: 18),
                  _BudgetReviewItem(
                    row: data.budgetRows[i],
                    l10n: l10n,
                    brightness: b,
                  ),
                ],
              ],
            ),
    );
  }
}

class _BudgetReviewItem extends StatelessWidget {
  const _BudgetReviewItem({
    required this.row,
    required this.l10n,
    required this.brightness,
  });

  final BudgetReviewRow row;
  final AppLocalizations l10n;
  final Brightness brightness;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = (row.percentUsed / 100.0).clamp(0.0, 1.0);
    final color = row.isOverBudget
        ? WhatMashColors.expenseFor(brightness)
        : (row.percentUsed >= 80
              ? WhatMashColors.debtFor(brightness)
              : theme.colorScheme.primary);
    final catName = row.localizedCategoryName(l10n.locale.languageCode);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                catName.isNotEmpty ? '${row.name} · $catName' : row.name,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (row.isOverBudget) ...[
              Container(
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 6,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  l10n.tr('overBudget'),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
            Text(
              '${row.percentUsed.toStringAsFixed(0)}%',
              style: theme.textTheme.labelMedium?.copyWith(
                color: color,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 7,
            color: color,
            backgroundColor: color.withValues(alpha: 0.14),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            MoneyText(
              amountMinor: row.spentMinor,
              currency: row.currency,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              ' / ',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            MoneyText(
              amountMinor: row.effectiveLimitMinor,
              currency: row.currency,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const Spacer(),
            Text(
              '${l10n.tr('budgetRemaining')}: ',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            MoneyText(
              amountMinor: row.remainingMinor,
              currency: row.currency,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: row.remainingMinor < 0 ? color : null,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SavingsSection extends StatelessWidget {
  const _SavingsSection({required this.data, required this.l10n});

  final MonthlyReviewData data;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return _ReviewSectionCard(
      icon: Icons.savings_outlined,
      title: l10n.tr('reviewSectionSavings'),
      trailing: Chip(
        visualDensity: VisualDensity.compact,
        label: Text('${data.savingsCompletedCount}/${data.savingsGoalsCount}'),
      ),
      child: CurrencyTotalsPair(
        totals: data.savingsContributions,
        label: l10n.tr('savedAmount'),
        showSign: true,
        compact: true,
      ),
    );
  }
}

class _CategoriesSection extends StatelessWidget {
  const _CategoriesSection({required this.data, required this.l10n});

  final MonthlyReviewData data;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasTry = data.categoryBreakdownsTry.isNotEmpty;
    final hasUsd = data.categoryBreakdownsUsd.isNotEmpty;

    return _ReviewSectionCard(
      icon: Icons.category_outlined,
      title: l10n.tr('reviewSectionCategories'),
      child: (!hasTry && !hasUsd)
          ? Text(
              l10n.tr('noChartData'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasTry) ...[
                  Text(
                    'TRY',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final g in data.categoryBreakdownsTry) ...[
                    _CategoryBreakdownRow(item: g, l10n: l10n),
                    const SizedBox(height: 8),
                  ],
                ],
                if (hasTry && hasUsd) const Divider(height: 18),
                if (hasUsd) ...[
                  Text(
                    'USD',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final g in data.categoryBreakdownsUsd) ...[
                    _CategoryBreakdownRow(item: g, l10n: l10n),
                    const SizedBox(height: 8),
                  ],
                ],
              ],
            ),
    );
  }
}

class _CategoryBreakdownRow extends StatelessWidget {
  const _CategoryBreakdownRow({required this.item, required this.l10n});

  final GroupBreakdown item;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cat = item.category;
    final name = cat != null
        ? localizedCategoryName(cat, l10n)
        : (l10n.isArabic ? 'غير مصنف' : 'Kategorisiz');
    final color = cat != null
        ? WhatMashColors.parseHex(cat.colorHex)
        : theme.colorScheme.primary;
    final pct = (item.share * 100).toStringAsFixed(1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '$name (${item.transactionCount})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            MoneyText(
              amountMinor: item.totalMinor,
              currency: item.currency,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$pct%',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: item.share.clamp(0.0, 1.0),
            minHeight: 5,
            color: color,
            backgroundColor: color.withValues(alpha: 0.14),
          ),
        ),
      ],
    );
  }
}

class _TodoSection extends StatelessWidget {
  const _TodoSection({
    required this.data,
    required this.l10n,
    required this.brightness,
  });

  final MonthlyReviewData data;
  final AppLocalizations l10n;
  final Brightness brightness;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _ReviewSectionCard(
      icon: Icons.checklist_rounded,
      title: l10n.tr('reviewSectionTodo'),
      child: Row(
        children: [
          Expanded(
            child: _ReviewCountPill(
              label: l10n.isArabic ? 'الإجمالي' : 'Toplam',
              value: '${data.todoTotal}',
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _ReviewCountPill(
              label: l10n.tr('completedLabel'),
              value: '${data.todoCompleted}',
              color: WhatMashColors.incomeFor(brightness),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _ReviewCountPill(
              label: l10n.tr('overdueLabel'),
              value: '${data.todoOverdue}',
              color: WhatMashColors.expenseFor(brightness),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReviewCountPill extends StatelessWidget {
  const _ReviewCountPill({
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
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 8,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: theme.textTheme.titleMedium?.copyWith(
              color: color,
              fontWeight: FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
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
