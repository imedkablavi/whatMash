import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../../services/insights_service.dart';
import '../../widgets/common_widgets.dart';

class InsightsScreen extends ConsumerStatefulWidget {
  const InsightsScreen({super.key});

  @override
  ConsumerState<InsightsScreen> createState() => _InsightsScreenState();
}

class _InsightsScreenState extends ConsumerState<InsightsScreen> {
  CurrencyCode? _currencyFilter;
  bool _loading = true;
  String? _error;
  List<FinancialInsight> _insights = const [];
  int _loadVersion = 0;

  @override
  void initState() {
    super.initState();
    _loadInsights();
  }

  Future<void> _loadInsights() async {
    final version = ++_loadVersion;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final results = await ref
          .read(insightsServiceProvider)
          .generateInsights(currency: _currencyFilter);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _insights = results;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _selectCurrency(CurrencyCode? currency) {
    if (_currencyFilter == currency) return;
    setState(() => _currencyFilter = currency);
    _loadInsights();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('insightsTitle')),
        actions: [
          IconButton(
            tooltip: l10n.isArabic ? 'تحديث' : 'Yenile',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _loadInsights,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadInsights,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
              sliver: SliverList.list(
                children: [
                  _PrivacyBanner(text: l10n.tr('insightsPrivacyNote')),
                  const SizedBox(height: 12),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          label: Text(l10n.tr('all')),
                          selected: _currencyFilter == null,
                          onSelected: (_) => _selectCurrency(null),
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: Text('${CurrencyCode.tryCurrency.symbol} TRY'),
                          selected: _currencyFilter == CurrencyCode.tryCurrency,
                          onSelected: (_) =>
                              _selectCurrency(CurrencyCode.tryCurrency),
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: Text('${CurrencyCode.usd.symbol} USD'),
                          selected: _currencyFilter == CurrencyCode.usd,
                          onSelected: (_) => _selectCurrency(CurrencyCode.usd),
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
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
                  actionLabel: l10n.isArabic ? 'إعادة المحاولة' : 'Tekrar Dene',
                  onAction: _loadInsights,
                ),
              )
            else if (_insights.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyStateView(
                  icon: Icons.insights_rounded,
                  title: l10n.tr('insightsTitle'),
                  subtitle: l10n.tr('noInsightsYet'),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 28),
                sliver: SliverList.separated(
                  itemCount: _insights.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, index) => _InsightCard(
                    insight: _insights[index],
                    l10n: l10n,
                    theme: theme,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PrivacyBanner extends StatelessWidget {
  const _PrivacyBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 12,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.2),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.shield_outlined,
            size: 20,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 10),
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

class _InsightCard extends StatelessWidget {
  const _InsightCard({
    required this.insight,
    required this.l10n,
    required this.theme,
  });

  final FinancialInsight insight;
  final AppLocalizations l10n;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final b = theme.brightness;
    final df = intl.DateFormat('yyyy-MM-dd');

    final (severityIcon, severityColor) = switch (insight.severity) {
      InsightSeverity.info => (
        Icons.info_outline_rounded,
        theme.colorScheme.primary,
      ),
      InsightSeverity.positive => (
        Icons.trending_up_rounded,
        WhatMashColors.incomeFor(b),
      ),
      InsightSeverity.warning => (
        Icons.warning_amber_rounded,
        WhatMashColors.debtFor(b),
      ),
      InsightSeverity.alert => (
        Icons.error_outline_rounded,
        WhatMashColors.expenseFor(b),
      ),
    };

    final (confidenceLabel, confidenceColor) = switch (insight.confidence) {
      InsightConfidence.high => (
        l10n.tr('confidenceHigh'),
        WhatMashColors.incomeFor(b),
      ),
      InsightConfidence.medium => (
        l10n.tr('confidenceMedium'),
        WhatMashColors.transferFor(b),
      ),
      InsightConfidence.low => (
        l10n.tr('confidenceLow'),
        WhatMashColors.debtFor(b),
      ),
      InsightConfidence.insufficientData => (
        l10n.tr('confidenceInsufficient'),
        theme.colorScheme.onSurfaceVariant,
      ),
    };

    final title = l10n.isArabic ? insight.titleAr : insight.titleTr;
    final summary = l10n.isArabic ? insight.summaryAr : insight.summaryTr;
    final coverage = l10n.isArabic
        ? insight.coverageNoteAr
        : insight.coverageNoteTr;

    final periodText =
        '${df.format(insight.periodStart)} → ${df.format(insight.periodEnd)}';
    final baselineText =
        insight.baselineStart != null && insight.baselineEnd != null
        ? '${df.format(insight.baselineStart!)} → ${df.format(insight.baselineEnd!)}'
        : null;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 14, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: severityColor.withValues(alpha: 0.14),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(severityIcon, color: severityColor, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (insight.currency != null)
                                _InsightBadge(
                                  label: insight.currency!.code,
                                  color: theme.colorScheme.primary,
                                ),
                              _InsightBadge(
                                label: confidenceLabel,
                                color: confidenceColor,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  summary,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.88),
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          ExpansionTile(
            shape: const Border(),
            collapsedShape: const Border(),
            tilePadding: const EdgeInsetsDirectional.symmetric(horizontal: 14),
            childrenPadding: const EdgeInsetsDirectional.fromSTEB(
              14,
              0,
              14,
              14,
            ),
            title: Text(
              l10n.tr('calculationDetail'),
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
            children: [
              Container(
                width: double.infinity,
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
                      l10n.tr('calculationDetail'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: SelectableText(
                        insight.calculationDetail,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _MetaRow(
                      label: l10n.tr('dateRange'),
                      value: periodText,
                      ltrValue: true,
                    ),
                    if (baselineText != null) ...[
                      const SizedBox(height: 6),
                      _MetaRow(
                        label: l10n.isArabic ? 'فترة الأساس' : 'Baz Dönem',
                        value: baselineText,
                        ltrValue: true,
                      ),
                    ],
                    const SizedBox(height: 6),
                    _MetaRow(
                      label: l10n.tr('supportingRecords'),
                      value:
                          '${insight.supportingTransactionIds.length}'
                          '${insight.supportingEntityIds.isNotEmpty ? ' (+${insight.supportingEntityIds.length})' : ''}',
                      ltrValue: true,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.tr('dataCoverage'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      coverage,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InsightBadge extends StatelessWidget {
  const _InsightBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 8,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({
    required this.label,
    required this.value,
    this.ltrValue = false,
  });

  final String label;
  final String value;
  final bool ltrValue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final valueText = Text(
      value,
      style: theme.textTheme.bodySmall?.copyWith(
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 2,
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 3,
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: ltrValue
                ? Directionality(
                    textDirection: TextDirection.ltr,
                    child: valueText,
                  )
                : valueText,
          ),
        ),
      ],
    );
  }
}
