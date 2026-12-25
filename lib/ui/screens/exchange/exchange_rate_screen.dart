import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../../services/exchange_rate_service.dart';
import '../../widgets/common_widgets.dart';

class ExchangeRateScreen extends ConsumerStatefulWidget {
  const ExchangeRateScreen({super.key});

  @override
  ConsumerState<ExchangeRateScreen> createState() => _ExchangeRateScreenState();
}

class _ExchangeRateScreenState extends ConsumerState<ExchangeRateScreen> {
  final _converterAmountController = TextEditingController();
  final _manualRateController = TextEditingController();
  final _manualNotesController = TextEditingController();

  bool _tryToUsd = true;
  bool _isRefreshing = false;
  bool _isSavingManual = false;
  String? _refreshError;
  String? _manualError;
  DateTime _manualDate = DateTime.now();

  late Future<List<ExchangeRate>> _historyFuture;

  @override
  void initState() {
    super.initState();
    _converterAmountController.addListener(_onConverterChanged);
    _historyFuture = ref
        .read(exchangeRateServiceProvider)
        .getRateHistory(limit: 30);
  }

  @override
  void dispose() {
    _converterAmountController.removeListener(_onConverterChanged);
    _converterAmountController.dispose();
    _manualRateController.dispose();
    _manualNotesController.dispose();
    super.dispose();
  }

  void _onConverterChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _reloadHistory() {
    setState(() {
      _historyFuture = ref
          .read(exchangeRateServiceProvider)
          .getRateHistory(limit: 30);
    });
  }

  Future<void> _refreshFromTcmb() async {
    if (_isRefreshing) return;
    setState(() {
      _isRefreshing = true;
      _refreshError = null;
    });
    try {
      await ref.read(exchangeRateServiceProvider).fetchAndCacheTcmbRate();
      if (!mounted) return;
      _reloadHistory();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).tr('success'))),
      );
    } on ExchangeRateException catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _refreshError = '${l10n.tr('error')} (${e.code}): ${e.message}';
      });
    } catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _refreshError = '${l10n.tr('error')}: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  Future<void> _pickManualDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _manualDate.isAfter(now) ? now : _manualDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 2, 12, 31),
    );
    if (picked != null && mounted) {
      setState(() => _manualDate = picked);
    }
  }

  Future<void> _saveManualRate() async {
    if (_isSavingManual) return;
    final l10n = AppLocalizations.of(context);
    final raw = _manualRateController.text.trim();
    if (raw.isEmpty) {
      setState(() => _manualError = l10n.tr('requiredField'));
      return;
    }

    final int scaled;
    try {
      scaled = ExchangeRateService.parseRateToScaled10000(raw);
    } on FormatException {
      setState(() => _manualError = l10n.tr('invalidNumber'));
      return;
    }

    setState(() {
      _isSavingManual = true;
      _manualError = null;
    });
    try {
      await ref
          .read(exchangeRateServiceProvider)
          .setManualRate(
            rateScaled10000: scaled,
            publishedDate: _manualDate,
            notes: _manualNotesController.text.trim().isEmpty
                ? null
                : _manualNotesController.text.trim(),
          );
      if (!mounted) return;
      _manualRateController.clear();
      _manualNotesController.clear();
      _reloadHistory();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } catch (e) {
      if (!mounted) return;
      setState(() => _manualError = '${l10n.tr('error')}: $e');
    } finally {
      if (mounted) {
        setState(() => _isSavingManual = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final activeRateAsync = ref.watch(activeExchangeRateProvider);
    final activeRate = activeRateAsync.valueOrNull;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('exchangeRatesTitle'))),
      body: ListView(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 32),
        children: [
          _AccountingNoteBanner(text: l10n.tr('exchangeRateAccountingNote')),
          const SizedBox(height: 14),
          _ActiveRateCard(
            rateAsync: activeRateAsync,
            isRefreshing: _isRefreshing,
            refreshError: _refreshError,
            onRefresh: _refreshFromTcmb,
          ),
          const SizedBox(height: 16),
          _ConverterCard(
            activeRate: activeRate,
            amountController: _converterAmountController,
            tryToUsd: _tryToUsd,
            onDirectionChanged: (value) {
              setState(() => _tryToUsd = value);
            },
          ),
          const SizedBox(height: 16),
          _ManualRateOverrideCard(
            rateController: _manualRateController,
            notesController: _manualNotesController,
            selectedDate: _manualDate,
            errorText: _manualError,
            isSaving: _isSavingManual,
            onPickDate: _pickManualDate,
            onSave: _saveManualRate,
          ),
          const SizedBox(height: 20),
          Text(
            l10n.tr('rateHistoryTitle'),
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          _RateHistoryList(historyFuture: _historyFuture),
        ],
      ),
    );
  }
}

class _AccountingNoteBanner extends StatelessWidget {
  const _AccountingNoteBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark
            ? colorScheme.secondaryContainer.withValues(alpha: 0.4)
            : colorScheme.secondaryContainer.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colorScheme.secondary.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 20,
            color: colorScheme.onSecondaryContainer,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.onSecondaryContainer,
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActiveRateCard extends StatelessWidget {
  const _ActiveRateCard({
    required this.rateAsync,
    required this.isRefreshing,
    required this.refreshError,
    required this.onRefresh,
  });

  final AsyncValue<ExchangeRateView?> rateAsync;
  final bool isRefreshing;
  final String? refreshError;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final amber = WhatMashColors.debtFor(theme.brightness);
    final dateFmt = intl.DateFormat('yyyy-MM-dd');
    final dateTimeFmt = intl.DateFormat('yyyy-MM-dd HH:mm');

    final rate = rateAsync.valueOrNull;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (rateAsync.isLoading && rate == null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Text(l10n.tr('loading')),
                  ],
                ),
              )
            else if (rate == null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.currency_exchange_rounded,
                      color: colorScheme.onSurfaceVariant,
                      size: 28,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        l10n.tr('noExchangeRateYet'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _BadgePill(
                    label: rate.isManualOverride
                        ? l10n.tr('manualOverrideBadge')
                        : l10n.tr('cachedOfflineBadge'),
                    color: rate.isManualOverride
                        ? WhatMashColors.transferFor(theme.brightness)
                        : colorScheme.primary,
                    icon: rate.isManualOverride
                        ? Icons.edit_note_rounded
                        : Icons.offline_pin_outlined,
                  ),
                  if (rate.isStale)
                    _BadgePill(
                      label: l10n.tr('staleRateWarning'),
                      color: amber,
                      icon: Icons.warning_amber_rounded,
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  '1 USD = ${ExchangeRateService.formatScaledRate(rate.rateScaled10000)} TRY',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              if (rate.isStale) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: amber.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: amber.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.warning_amber_rounded, size: 18, color: amber),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.tr('staleRateWarning'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.brightness == Brightness.dark
                                ? amber
                                : const Color(0xFF92400E),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              const Divider(height: 1),
              const SizedBox(height: 12),
              _MetaRow(
                label: l10n.tr('rateSourceLabel'),
                value: rate.source == ExchangeRateService.sourceTcmb
                    ? 'TCMB'
                    : rate.source.toUpperCase(),
                ltr: true,
              ),
              const SizedBox(height: 6),
              _MetaRow(
                label: l10n.tr('rateTypeLabel'),
                value: rate.rateType,
                ltr: true,
              ),
              const SizedBox(height: 6),
              _MetaRow(
                label: l10n.tr('publishedDateLabel'),
                value: dateFmt.format(rate.publishedDate.toLocal()),
                ltr: true,
              ),
              const SizedBox(height: 6),
              _MetaRow(
                label: l10n.tr('fetchedAtLabel'),
                value: dateTimeFmt.format(rate.fetchedAt.toLocal()),
                ltr: true,
              ),
              if (rate.buyingRateScaled10000 != null ||
                  rate.sellingRateScaled10000 != null) ...[
                const SizedBox(height: 6),
                _MetaRow(
                  label: 'Buy / Sell',
                  value:
                      '${rate.buyingRateScaled10000 != null ? ExchangeRateService.formatScaledRate(rate.buyingRateScaled10000!) : '-'} / '
                      '${rate.sellingRateScaled10000 != null ? ExchangeRateService.formatScaledRate(rate.sellingRateScaled10000!) : '-'}',
                  ltr: true,
                ),
              ],
              if (rate.notes != null && rate.notes!.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                _MetaRow(label: l10n.tr('notes'), value: rate.notes!.trim()),
              ],
            ],
            if (refreshError != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: colorScheme.error.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.wifi_off_rounded,
                      size: 18,
                      color: colorScheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        refreshError!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onErrorContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: isRefreshing ? null : onRefresh,
              icon: isRefreshing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded),
              label: Text(l10n.tr('refreshTcmbRate')),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConverterCard extends StatelessWidget {
  const _ConverterCard({
    required this.activeRate,
    required this.amountController,
    required this.tryToUsd,
    required this.onDirectionChanged,
  });

  final ExchangeRateView? activeRate;
  final TextEditingController amountController;
  final bool tryToUsd;
  final ValueChanged<bool> onDirectionChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final rawInput = amountController.text.trim();
    final parsedMinor = rawInput.isEmpty
        ? null
        : MoneyFormatter.parseToMinor(rawInput, allowNegative: true);
    final inputCurrency = tryToUsd
        ? CurrencyCode.tryCurrency
        : CurrencyCode.usd;
    final outputCurrency = tryToUsd
        ? CurrencyCode.usd
        : CurrencyCode.tryCurrency;

    int? convertedMinor;
    if (activeRate != null && parsedMinor != null) {
      convertedMinor = tryToUsd
          ? ExchangeRateService.convertTryToUsdMinor(
              parsedMinor,
              activeRate!.rateScaled10000,
            )
          : ExchangeRateService.convertUsdToTryMinor(
              parsedMinor,
              activeRate!.rateScaled10000,
            );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.swap_horiz_rounded,
                  color: colorScheme.primary,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tr('converterTitle'),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<bool>(
                segments: const [
                  ButtonSegment<bool>(value: true, label: Text('TRY → USD')),
                  ButtonSegment<bool>(value: false, label: Text('USD → TRY')),
                ],
                selected: {tryToUsd},
                onSelectionChanged: (selection) {
                  if (selection.isNotEmpty) {
                    onDirectionChanged(selection.first);
                  }
                },
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: amountController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: '${l10n.tr('amount')} (${inputCurrency.code})',
                prefixIcon: Icon(
                  tryToUsd
                      ? Icons.currency_lira_rounded
                      : Icons.attach_money_rounded,
                ),
                suffixText: inputCurrency.code,
                errorText: rawInput.isNotEmpty && parsedMinor == null
                    ? l10n.tr('invalidAmount')
                    : null,
              ),
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                ),
              ),
              child: activeRate == null
                  ? Text(
                      l10n.tr('noExchangeRateYet'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          outputCurrency.code,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        MoneyText(
                          amountMinor: convertedMinor ?? 0,
                          currency: outputCurrency,
                          showCode: true,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: colorScheme.primary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(
                            '1 USD = ${ExchangeRateService.formatScaledRate(activeRate!.rateScaled10000)} TRY',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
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

class _ManualRateOverrideCard extends StatelessWidget {
  const _ManualRateOverrideCard({
    required this.rateController,
    required this.notesController,
    required this.selectedDate,
    required this.errorText,
    required this.isSaving,
    required this.onPickDate,
    required this.onSave,
  });

  final TextEditingController rateController;
  final TextEditingController notesController;
  final DateTime selectedDate;
  final String? errorText;
  final bool isSaving;
  final VoidCallback onPickDate;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dateFmt = intl.DateFormat('yyyy-MM-dd');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.edit_note_rounded,
                  color: colorScheme.primary,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tr('manualRateOverride'),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: rateController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: 'USD → TRY',
                hintText: '35.4250',
                errorText: errorText,
                suffixText: 'TRY',
              ),
            ),
            const SizedBox(height: 12),
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onPickDate,
              child: InputDecorator(
                decoration: InputDecoration(
                  labelText: l10n.tr('publishedDateLabel'),
                  prefixIcon: const Icon(Icons.calendar_today_outlined),
                ),
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    dateFmt.format(selectedDate),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: notesController,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: isSaving ? null : onSave,
              icon: isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: Text(l10n.tr('saveManualRate')),
            ),
          ],
        ),
      ),
    );
  }
}

class _RateHistoryList extends StatelessWidget {
  const _RateHistoryList({required this.historyFuture});

  final Future<List<ExchangeRate>> historyFuture;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dateFmt = intl.DateFormat('yyyy-MM-dd');
    final dateTimeFmt = intl.DateFormat('yyyy-MM-dd HH:mm');

    return FutureBuilder<List<ExchangeRate>>(
      future: historyFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '${l10n.tr('error')}: ${snapshot.error}',
                style: TextStyle(color: colorScheme.error),
              ),
            ),
          );
        }
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Text(l10n.tr('loading')),
                ],
              ),
            ),
          );
        }

        final rows = snapshot.data ?? const <ExchangeRate>[];
        if (rows.isEmpty) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Icon(
                    Icons.history_rounded,
                    size: 32,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.tr('empty'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        return Card(
          child: ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: rows.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final row = rows[index];
              final isManual = row.isManualOverride;
              final badgeColor = isManual
                  ? WhatMashColors.transferFor(theme.brightness)
                  : colorScheme.primary;

              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              '1 USD = ${ExchangeRateService.formatScaledRate(row.rateScaled10000)} TRY',
                              style: theme.textTheme.bodyLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (row.isActive)
                          Container(
                            margin: const EdgeInsetsDirectional.only(end: 6),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: WhatMashColors.incomeFor(
                                theme.brightness,
                              ).withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              l10n.tr('active'),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: WhatMashColors.incomeFor(
                                  theme.brightness,
                                ),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            isManual ? l10n.tr('manualOverrideBadge') : 'TCMB',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: badgeColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        Text(
                          '${l10n.tr('publishedDateLabel')}: ${dateFmt.format(row.publishedDate.toLocal())}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Text(
                          '${l10n.tr('fetchedAtLabel')}: ${dateTimeFmt.format(row.fetchedAt.toLocal())}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    if (row.notes != null && row.notes!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        row.notes!.trim(),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _BadgePill extends StatelessWidget {
  const _BadgePill({
    required this.label,
    required this.color,
    required this.icon,
  });

  final String label;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.label, required this.value, this.ltr = false});

  final String label;
  final String value;
  final bool ltr;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final valueWidget = Text(
      value,
      style: theme.textTheme.bodySmall?.copyWith(
        fontWeight: FontWeight.w700,
        color: colorScheme.onSurface,
        fontFeatures: ltr ? const [FontFeature.tabularFigures()] : null,
      ),
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: ltr
              ? Directionality(
                  textDirection: TextDirection.ltr,
                  child: valueWidget,
                )
              : valueWidget,
        ),
      ],
    );
  }
}
