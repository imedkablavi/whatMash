import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/repositories/transaction_repository.dart';
import '../../../providers/app_providers.dart';
import '../../../services/report_service.dart';
import '../../widgets/common_widgets.dart';

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _periodController;
  DashboardPeriod _period = DashboardPeriod.monthly;

  int? _bankId;
  int? _accountId;
  CurrencyCode? _filterCurrency;
  int? _categoryId;
  bool _showFilters = false;

  CurrencyCode _barCurrency = CurrencyCode.tryCurrency;
  CurrencyCode _pieCurrency = CurrencyCode.tryCurrency;

  _ReportsPayload? _payload;
  bool _loading = true;
  Object? _error;

  static const _periods = [
    DashboardPeriod.daily,
    DashboardPeriod.weekly,
    DashboardPeriod.monthly,
    DashboardPeriod.yearly,
  ];

  @override
  void initState() {
    super.initState();
    _periodController = TabController(length: 4, vsync: this, initialIndex: 2);
    _periodController.addListener(() {
      if (_periodController.indexIsChanging) return;
      final next = _periods[_periodController.index];
      if (next != _period) {
        setState(() => _period = next);
        _loadData();
      }
    });
    _loadData();
  }

  @override
  void dispose() {
    _periodController.dispose();
    super.dispose();
  }

  ({DateTime start, DateTime end}) _resolveRange() {
    return DashboardFilterState(period: _period).resolveRange();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = ref.read(reportServiceProvider);
      final range = _resolveRange();
      final filter = TransactionFilter(
        startDate: range.start,
        endDate: range.end,
        bankId: _bankId,
        accountId: _accountId,
        currency: _filterCurrency,
        categoryId: _categoryId,
      );

      final summary = await service.getPeriodSummary(
        start: range.start,
        end: range.end,
        filter: filter,
      );
      final trend = await service.getMonthlyTrend(
        months: 6,
        currency: _barCurrency,
      );
      final groups = await service.getGroupBreakdowns(
        start: range.start,
        end: range.end,
        currency: _pieCurrency,
        kind: 'expense',
        bankId: _bankId,
        accountId: _accountId,
      );
      final accountBreakdowns = await service.getAccountBreakdowns(
        start: range.start,
        end: range.end,
        bankId: _bankId,
        currency: _filterCurrency,
      );
      final filteredAccounts = _accountId == null
          ? accountBreakdowns
          : accountBreakdowns.where((a) => a.account.id == _accountId).toList();
      final debtReport = await service.getDebtReport(
        start: range.start,
        end: range.end,
        currency: _filterCurrency,
      );

      if (!mounted) return;
      setState(() {
        _payload = _ReportsPayload(
          start: range.start,
          end: range.end,
          summary: summary,
          trend: trend,
          groups: groups,
          accounts: filteredAccounts,
          debtReport: debtReport,
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool get _hasActiveFilters =>
      _bankId != null ||
      _accountId != null ||
      _filterCurrency != null ||
      _categoryId != null;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final banksAsync = ref.watch(banksProvider);
    final accountsAsync = ref.watch(accountsWithBalancesProvider);
    final categoriesAsync = ref.watch(allCategoriesProvider);
    final debtSummariesAsync = ref.watch(debtSummariesProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('reports')),
        actions: [
          IconButton(
            tooltip: l10n.tr('filters'),
            icon: Badge(
              isLabelVisible: _hasActiveFilters,
              child: Icon(
                _showFilters
                    ? Icons.filter_alt_rounded
                    : Icons.filter_alt_outlined,
              ),
            ),
            onPressed: () => setState(() => _showFilters = !_showFilters),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(50),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
            child: Container(
              height: 40,
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.55,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: TabBar(
                controller: _periodController,
                padding: const EdgeInsets.all(3),
                indicator: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(9),
                ),
                labelColor: theme.colorScheme.primary,
                unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
                tabs: [
                  Tab(text: l10n.tr('periodDaily')),
                  Tab(text: l10n.tr('periodWeekly')),
                  Tab(text: l10n.tr('periodMonthly')),
                  Tab(text: l10n.tr('periodYearly')),
                ],
              ),
            ),
          ),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _loadData,
        child: ListView(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 36),
          children: [
            if (_showFilters) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.tr('filters'),
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (_hasActiveFilters)
                            TextButton(
                              onPressed: () {
                                setState(() {
                                  _bankId = null;
                                  _accountId = null;
                                  _filterCurrency = null;
                                  _categoryId = null;
                                });
                                _loadData();
                              },
                              child: Text(l10n.tr('reset')),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      banksAsync.when(
                        loading: () => const SizedBox.shrink(),
                        error: (_, _) => const SizedBox.shrink(),
                        data: (banks) => DropdownButtonFormField<int?>(
                          initialValue: banks.any((b) => b.id == _bankId)
                              ? _bankId
                              : null,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: l10n.tr('bank'),
                          ),
                          items: [
                            DropdownMenuItem<int?>(
                              value: null,
                              child: Text(l10n.tr('all')),
                            ),
                            ...banks.map(
                              (b) => DropdownMenuItem<int?>(
                                value: b.id,
                                child: Text(b.name),
                              ),
                            ),
                          ],
                          onChanged: (v) {
                            setState(() {
                              _bankId = v;
                              _accountId = null;
                            });
                            _loadData();
                          },
                        ),
                      ),
                      const SizedBox(height: 10),
                      accountsAsync.when(
                        loading: () => const SizedBox.shrink(),
                        error: (_, _) => const SizedBox.shrink(),
                        data: (accounts) {
                          final filtered = _bankId == null
                              ? accounts
                              : accounts
                                    .where((a) => a.bank.id == _bankId)
                                    .toList();
                          return DropdownButtonFormField<int?>(
                            initialValue:
                                filtered.any((a) => a.account.id == _accountId)
                                ? _accountId
                                : null,
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: l10n.tr('account'),
                            ),
                            items: [
                              DropdownMenuItem<int?>(
                                value: null,
                                child: Text(l10n.tr('all')),
                              ),
                              ...filtered.map(
                                (a) => DropdownMenuItem<int?>(
                                  value: a.account.id,
                                  child: Text(
                                    '${a.bank.name} — ${a.account.name} (${a.currency.code})',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                            onChanged: (v) {
                              setState(() => _accountId = v);
                              _loadData();
                            },
                          );
                        },
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<CurrencyCode?>(
                              initialValue: _filterCurrency,
                              decoration: InputDecoration(
                                labelText: l10n.tr('currency'),
                              ),
                              items: [
                                DropdownMenuItem<CurrencyCode?>(
                                  value: null,
                                  child: Text(l10n.tr('all')),
                                ),
                                ...CurrencyCode.values.map(
                                  (c) => DropdownMenuItem<CurrencyCode?>(
                                    value: c,
                                    child: Text(c.code),
                                  ),
                                ),
                              ],
                              onChanged: (v) {
                                setState(() {
                                  _filterCurrency = v;
                                  if (v != null) {
                                    _barCurrency = v;
                                    _pieCurrency = v;
                                  }
                                });
                                _loadData();
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: categoriesAsync.when(
                              loading: () => const SizedBox.shrink(),
                              error: (_, _) => const SizedBox.shrink(),
                              data: (cats) => DropdownButtonFormField<int?>(
                                initialValue:
                                    cats.any((c) => c.id == _categoryId)
                                    ? _categoryId
                                    : null,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  labelText: l10n.tr('category'),
                                ),
                                items: [
                                  DropdownMenuItem<int?>(
                                    value: null,
                                    child: Text(l10n.tr('all')),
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
                                onChanged: (v) {
                                  setState(() => _categoryId = v);
                                  _loadData();
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
            ],

            if (_loading && _payload == null)
              const Padding(
                padding: EdgeInsets.all(48),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text('${l10n.tr('error')}: $_error'),
                ),
              )
            else if (_payload != null) ...[
              // Summary Card
              _SummarySection(payload: _payload!),
              const SizedBox(height: 16),

              // BarChart: Income vs Expense monthly trend
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.tr('incomeVsExpense'),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          _CurrencyToggleChip(
                            selected: _barCurrency,
                            onChanged: (c) {
                              setState(() => _barCurrency = c);
                              _loadData();
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          _LegendDot(
                            color: WhatMashColors.incomeFor(brightness),
                            label: l10n.tr('income'),
                          ),
                          const SizedBox(width: 14),
                          _LegendDot(
                            color: WhatMashColors.expenseFor(brightness),
                            label: l10n.tr('expense'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      _MonthlyTrendBarChart(
                        points: _payload!.trend,
                        currency: _barCurrency,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // PieChart: Spending by Group
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.tr('spendingByGroup'),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          _CurrencyToggleChip(
                            selected: _pieCurrency,
                            onChanged: (c) {
                              setState(() => _pieCurrency = c);
                              _loadData();
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      _SpendingPieChart(
                        groups: _payload!.groups,
                        currency: _pieCurrency,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Income per Account
              _AccountBreakdownCard(
                title: l10n.tr('incomeByAccount'),
                breakdowns: _payload!.accounts,
                isIncome: true,
              ),
              const SizedBox(height: 14),

              // Expenses per Account
              _AccountBreakdownCard(
                title: l10n.tr('expensesByAccount'),
                breakdowns: _payload!.accounts,
                isIncome: false,
              ),
              const SizedBox(height: 16),

              // Debt Report
              _DebtReportSection(
                report: _payload!.debtReport,
                start: _payload!.start,
                end: _payload!.end,
                filterCurrency: _filterCurrency,
                summariesAsync: debtSummariesAsync,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ReportsPayload {
  const _ReportsPayload({
    required this.start,
    required this.end,
    required this.summary,
    required this.trend,
    required this.groups,
    required this.accounts,
    required this.debtReport,
  });

  final DateTime start;
  final DateTime end;
  final PeriodSummary summary;
  final List<MonthlyTrendPoint> trend;
  final List<GroupBreakdown> groups;
  final List<AccountBreakdown> accounts;
  final DebtReport debtReport;
}

class _SummarySection extends StatelessWidget {
  const _SummarySection({required this.payload});

  final _ReportsPayload payload;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final dateFmt = DateFormat('yyyy-MM-dd');
    final s = payload.summary;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${dateFmt.format(payload.start)} — ${dateFmt.format(payload.end)}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  l10n.tr('noMixedCurrenciesHint'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.primary,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            CurrencyTotalsPair(
              totals: s.income,
              label: l10n.tr('income'),
              tryColor: WhatMashColors.incomeFor(brightness),
              usdColor: WhatMashColors.incomeFor(brightness),
              compact: true,
            ),
            const SizedBox(height: 10),
            CurrencyTotalsPair(
              totals: s.expense,
              label: l10n.tr('expense'),
              tryColor: WhatMashColors.expenseFor(brightness),
              usdColor: WhatMashColors.expenseFor(brightness),
              compact: true,
            ),
            const SizedBox(height: 10),
            CurrencyTotalsPair(
              totals: s.net,
              label: l10n.tr('netCashFlow'),
              tryColor: s.net.tryMinor >= 0
                  ? WhatMashColors.incomeFor(brightness)
                  : WhatMashColors.expenseFor(brightness),
              usdColor: s.net.usdMinor >= 0
                  ? WhatMashColors.incomeFor(brightness)
                  : WhatMashColors.expenseFor(brightness),
              showSign: true,
              compact: true,
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 10,
                vertical: 8,
              ),
              decoration: BoxDecoration(
                color: WhatMashColors.transferFor(
                  brightness,
                ).withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.swap_horiz_rounded,
                    size: 16,
                    color: WhatMashColors.transferFor(brightness),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${l10n.tr('transfers')}: ${s.transferCount} — ${l10n.tr('transferNotice')}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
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

class _CurrencyToggleChip extends StatelessWidget {
  const _CurrencyToggleChip({required this.selected, required this.onChanged});

  final CurrencyCode selected;
  final ValueChanged<CurrencyCode> onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<CurrencyCode>(
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
      ),
      segments: const [
        ButtonSegment(value: CurrencyCode.tryCurrency, label: Text('TRY')),
        ButtonSegment(value: CurrencyCode.usd, label: Text('USD')),
      ],
      selected: {selected},
      onSelectionChanged: (sel) => onChanged(sel.first),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: Theme.of(
            context,
          ).textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

class _MonthlyTrendBarChart extends StatelessWidget {
  const _MonthlyTrendBarChart({required this.points, required this.currency});

  final List<MonthlyTrendPoint> points;
  final CurrencyCode currency;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;

    final maxMinor = points.fold<int>(
      0,
      (prev, p) => math.max(prev, math.max(p.incomeMinor, p.expenseMinor)),
    );
    if (points.isEmpty || maxMinor == 0) {
      return SizedBox(
        height: 160,
        child: Center(
          child: Text(
            l10n.tr('noChartData'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final maxY = (maxMinor / 100.0) * 1.2;
    final incomeColor = WhatMashColors.incomeFor(brightness);
    final expenseColor = WhatMashColors.expenseFor(brightness);

    return Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        height: 220,
        child: BarChart(
          BarChartData(
            maxY: maxY,
            alignment: BarChartAlignment.spaceAround,
            barTouchData: BarTouchData(
              touchTooltipData: BarTouchTooltipData(
                getTooltipItem: (group, groupIndex, rod, rodIndex) {
                  final minor = (rod.toY * 100).round();
                  return BarTooltipItem(
                    MoneyFormatter.format(minor, currency),
                    const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 11,
                    ),
                  );
                },
              ),
            ),
            gridData: FlGridData(
              show: true,
              drawVerticalLine: false,
              getDrawingHorizontalLine: (_) => FlLine(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
                strokeWidth: 1,
              ),
            ),
            borderData: FlBorderData(show: false),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(
                sideTitles: SideTitles(showTitles: false),
              ),
              rightTitles: const AxisTitles(
                sideTitles: SideTitles(showTitles: false),
              ),
              leftTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 48,
                  getTitlesWidget: (value, meta) {
                    if (value == 0) return const SizedBox.shrink();
                    final label = value >= 1000
                        ? '${(value / 1000).toStringAsFixed(value >= 10000 ? 0 : 1)}k'
                        : value.toStringAsFixed(0);
                    return SideTitleWidget(
                      meta: meta,
                      child: Text(
                        label,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 10,
                        ),
                      ),
                    );
                  },
                ),
              ),
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 28,
                  getTitlesWidget: (value, meta) {
                    final idx = value.toInt();
                    if (idx < 0 || idx >= points.length) {
                      return const SizedBox.shrink();
                    }
                    final pt = points[idx];
                    final label = '${pt.month}/${pt.year % 100}';
                    return SideTitleWidget(
                      meta: meta,
                      child: Text(
                        label,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          fontSize: 10,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            barGroups: List.generate(points.length, (i) {
              final pt = points[i];
              return BarChartGroupData(
                x: i,
                barsSpace: 4,
                barRods: [
                  BarChartRodData(
                    toY: pt.incomeMinor / 100.0,
                    color: incomeColor,
                    width: 11,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(4),
                    ),
                  ),
                  BarChartRodData(
                    toY: pt.expenseMinor / 100.0,
                    color: expenseColor,
                    width: 11,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(4),
                    ),
                  ),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _SpendingPieChart extends StatelessWidget {
  const _SpendingPieChart({required this.groups, required this.currency});

  final List<GroupBreakdown> groups;
  final CurrencyCode currency;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    if (groups.isEmpty) {
      return SizedBox(
        height: 150,
        child: Center(
          child: Text(
            l10n.tr('noChartData'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final fallbackColors = [
      const Color(0xFF0F766E),
      const Color(0xFF0284C7),
      const Color(0xFF7C3AED),
      const Color(0xFFD97706),
      const Color(0xFFDC2626),
      const Color(0xFF4338CA),
      const Color(0xFF059669),
      const Color(0xFFDB2777),
      const Color(0xFF64748B),
    ];

    Color colorFor(GroupBreakdown g, int index) {
      if (g.category != null) {
        return WhatMashColors.parseHex(
          g.category!.colorHex,
          fallback: fallbackColors[index % fallbackColors.length],
        );
      }
      return fallbackColors[index % fallbackColors.length];
    }

    String labelFor(GroupBreakdown g) {
      if (g.category == null) return l10n.tr('none');
      return localizedCategoryName(g.category!, l10n);
    }

    return Column(
      children: [
        SizedBox(
          height: 190,
          child: PieChart(
            PieChartData(
              sectionsSpace: 2,
              centerSpaceRadius: 42,
              sections: List.generate(groups.length, (i) {
                final g = groups[i];
                final pct = (g.share * 100).round();
                return PieChartSectionData(
                  color: colorFor(g, i),
                  value: g.totalMinor.toDouble(),
                  title: pct >= 7 ? '$pct%' : '',
                  radius: 54,
                  titleStyle: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                );
              }),
            ),
          ),
        ),
        const SizedBox(height: 12),
        ...List.generate(groups.length, (i) {
          final g = groups[i];
          final c = colorFor(g, i);
          final pct = (g.share * 100).toStringAsFixed(1);
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(color: c, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    labelFor(g),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  '$pct%',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 10),
                MoneyText(
                  amountMinor: g.totalMinor,
                  currency: currency,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }
}

class _AccountBreakdownCard extends StatelessWidget {
  const _AccountBreakdownCard({
    required this.title,
    required this.breakdowns,
    required this.isIncome,
  });

  final String title;
  final List<AccountBreakdown> breakdowns;
  final bool isIncome;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final accent = isIncome
        ? WhatMashColors.incomeFor(brightness)
        : WhatMashColors.expenseFor(brightness);

    final relevant = breakdowns
        .where((b) => (isIncome ? b.incomeMinor : b.expenseMinor) > 0)
        .toList();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            if (relevant.isEmpty)
              Text(
                l10n.tr('empty'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              ...relevant.map((b) {
                final amount = isIncome ? b.incomeMinor : b.expenseMinor;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              b.account.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '${b.bank.name} • ${b.currency.code}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      MoneyText(
                        amountMinor: amount,
                        currency: b.currency,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: accent,
                        ),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}

class _DebtReportSection extends StatelessWidget {
  const _DebtReportSection({
    required this.report,
    required this.start,
    required this.end,
    required this.filterCurrency,
    required this.summariesAsync,
  });

  final DebtReport report;
  final DateTime start;
  final DateTime end;
  final CurrencyCode? filterCurrency;
  final AsyncValue<List<dynamic>> summariesAsync;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final dateFmt = DateFormat('yyyy-MM-dd');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.tr('debtReport'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            CurrencyTotalsPair(
              totals: report.outstandingOwedByMe,
              label:
                  '${l10n.tr('outstandingDebts')} — ${l10n.tr('debtsOwedByMe')}',
              tryColor: WhatMashColors.debtFor(brightness),
              usdColor: WhatMashColors.debtFor(brightness),
              compact: true,
            ),
            const SizedBox(height: 10),
            CurrencyTotalsPair(
              totals: report.outstandingOwedToMe,
              label:
                  '${l10n.tr('outstandingDebts')} — ${l10n.tr('moneyOwedToMe')}',
              tryColor: WhatMashColors.incomeFor(brightness),
              usdColor: WhatMashColors.incomeFor(brightness),
              compact: true,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Chip(
                  label: Text(
                    '${l10n.tr('statusActive')}: ${report.activeDebtCount}',
                  ),
                ),
                Chip(
                  label: Text(
                    '${l10n.tr('statusOverdue')}: ${report.overdueDebtCount}',
                  ),
                ),
                Chip(
                  label: Text(
                    '${l10n.tr('statusPaid')}: ${report.paidDebtCount}',
                  ),
                ),
              ],
            ),
            const Divider(height: 24),
            Text(
              l10n.tr('debtRepaymentHistory'),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            summariesAsync.when(
              loading: () => const LinearProgressIndicator(),
              error: (_, _) => const SizedBox.shrink(),
              data: (summaries) {
                final items = <_DebtPaymentHistoryItem>[];
                for (final s in summaries) {
                  if (filterCurrency != null && s.currency != filterCurrency) {
                    continue;
                  }
                  for (final p in s.payments) {
                    if (!p.paymentDate.isBefore(start) &&
                        !p.paymentDate.isAfter(end)) {
                      items.add(
                        _DebtPaymentHistoryItem(
                          counterparty: s.debt.counterparty as String,
                          direction: s.debt.direction as String,
                          date: p.paymentDate as DateTime,
                          amountMinor: p.amountMinor as int,
                          currency: CurrencyCode.fromCode(p.currency as String),
                          kind: p.paymentKind as String,
                        ),
                      );
                    }
                  }
                }
                items.sort((a, b) => b.date.compareTo(a.date));

                if (items.isEmpty) {
                  return Text(
                    l10n.tr('noPaymentsYet'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  );
                }

                return Column(
                  children: items.take(25).map((item) {
                    final isRepay = item.direction == 'owed_by_me';
                    final color = isRepay
                        ? WhatMashColors.debtFor(brightness)
                        : WhatMashColors.incomeFor(brightness);
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            isRepay
                                ? Icons.arrow_upward_rounded
                                : Icons.arrow_downward_rounded,
                            size: 16,
                            color: color,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.counterparty,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  '${isRepay ? l10n.tr('debtRepayment') : l10n.tr('debtCollection')} • ${dateFmt.format(item.date)}',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          MoneyText(
                            amountMinor: item.amountMinor,
                            currency: item.currency,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: color,
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _DebtPaymentHistoryItem {
  const _DebtPaymentHistoryItem({
    required this.counterparty,
    required this.direction,
    required this.date,
    required this.amountMinor,
    required this.currency,
    required this.kind,
  });

  final String counterparty;
  final String direction;
  final DateTime date;
  final int amountMinor;
  final CurrencyCode currency;
  final String kind;
}
