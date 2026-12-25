import 'dart:math' as math;

import '../core/currency.dart';
import '../data/database/app_database.dart';

enum InsightSeverity { info, positive, warning, alert }

enum InsightConfidence { high, medium, low, insufficientData }

class FinancialInsight {
  const FinancialInsight({
    required this.id,
    required this.kind,
    required this.severity,
    required this.currency,
    required this.titleAr,
    required this.titleTr,
    required this.summaryAr,
    required this.summaryTr,
    required this.calculationDetail,
    required this.periodStart,
    required this.periodEnd,
    this.baselineStart,
    this.baselineEnd,
    required this.confidence,
    required this.coverageNoteAr,
    required this.coverageNoteTr,
    this.supportingTransactionIds = const [],
    this.supportingEntityIds = const [],
  });

  final String id;
  final String kind;
  final InsightSeverity severity;
  final CurrencyCode? currency;
  final String titleAr;
  final String titleTr;
  final String summaryAr;
  final String summaryTr;
  final String calculationDetail;
  final DateTime periodStart;
  final DateTime periodEnd;
  final DateTime? baselineStart;
  final DateTime? baselineEnd;
  final InsightConfidence confidence;
  final String coverageNoteAr;
  final String coverageNoteTr;
  final List<int> supportingTransactionIds;
  final List<int> supportingEntityIds;
}

/// 100% offline, deterministic financial insights engine.
///
/// Design invariants:
/// - Strictly per-currency (`TRY` and `USD` are NEVER combined).
/// - Split-aware: category aggregations respect `transaction_allocations`.
/// - Transfers, `debt_repayment`, and `debt_collection` are excluded from
///   ordinary income and expense analytics.
/// - Every insight cites exact supporting record IDs, formulas, date ranges,
///   baselines, and confidence/data coverage notes.
/// - Subscription insights are strictly factual and NEVER claim a subscription
///   is unused based solely on payment history.
class InsightsService {
  InsightsService(this._db);

  final AppDatabase _db;

  Future<List<FinancialInsight>> generateInsights({
    DateTime? referenceDate,
    CurrencyCode? currency,
  }) async {
    final ref = referenceDate ?? DateTime.now();
    final periodStart = DateTime(ref.year, ref.month, 1);
    final periodEnd = DateTime(ref.year, ref.month + 1, 0, 23, 59, 59, 999);
    final baselineStart = DateTime(ref.year, ref.month - 1, 1);
    final baselineEnd = DateTime(ref.year, ref.month, 0, 23, 59, 59, 999);
    final today = DateTime(ref.year, ref.month, ref.day);
    final upcomingEnd = DateTime(
      ref.year,
      ref.month,
      ref.day + 14,
      23,
      59,
      59,
      999,
    );
    final daysInMonth = DateTime(ref.year, ref.month + 1, 0).day;
    final isPartialMonth = ref.day < daysInMonth;

    final currencies = currency != null ? [currency] : CurrencyCode.values;

    // Load required tables once for a consistent, deterministic snapshot.
    final allTransactions = await _db.select(_db.transactions).get();
    final allAllocations = await _db.select(_db.transactionAllocations).get();
    final allCategories = await _db.select(_db.categories).get();
    final allBudgets = await _db.select(_db.budgets).get();
    final allBudgetPeriods = await _db.select(_db.budgetPeriods).get();
    final allSubscriptions = await _db.select(_db.subscriptions).get();
    final allSubPeriods = await _db
        .select(_db.subscriptionBillingPeriods)
        .get();
    final allRecurringIncome = await _db.select(_db.recurringIncomeRules).get();
    final allRecurringExpenses = await _db
        .select(_db.recurringExpenseRules)
        .get();
    final allDebts = await _db.select(_db.debts).get();
    final allDebtInstallments = await _db.select(_db.debtInstallments).get();
    final allDebtPayments = await _db.select(_db.debtPayments).get();
    final allSavingsGoals = await _db.select(_db.savingsGoals).get();
    final allSavingsContribs = await _db.select(_db.savingsContributions).get();

    final categoryMap = {for (final c in allCategories) c.id: c};
    final allocationsByTx = <int, List<TransactionAllocation>>{};
    for (final alloc in allAllocations) {
      allocationsByTx.putIfAbsent(alloc.transactionId, () => []).add(alloc);
    }

    final insights = <FinancialInsight>[];
    final anyDataInDb =
        allTransactions.isNotEmpty ||
        allBudgets.isNotEmpty ||
        allSubscriptions.isNotEmpty ||
        allDebts.isNotEmpty ||
        allSavingsGoals.isNotEmpty;

    for (final curr in currencies) {
      final currTxs =
          allTransactions.where((t) => t.currency == curr.code).toList()
            ..sort(_compareTransactionsChronologically);

      final ordinaryCurrExpenses = currTxs
          .where(
            (t) =>
                t.type == 'expense' && _inRange(t.date, periodStart, periodEnd),
          )
          .toList();
      final ordinaryPrevExpenses = currTxs
          .where(
            (t) =>
                t.type == 'expense' &&
                _inRange(t.date, baselineStart, baselineEnd),
          )
          .toList();
      final ordinaryCurrIncome = currTxs
          .where(
            (t) =>
                t.type == 'income' && _inRange(t.date, periodStart, periodEnd),
          )
          .toList();
      final ordinaryPrevIncome = currTxs
          .where(
            (t) =>
                t.type == 'income' &&
                _inRange(t.date, baselineStart, baselineEnd),
          )
          .toList();

      final currBudgets = allBudgets
          .where((b) => b.isActive && b.currency == curr.code)
          .toList();
      final currSubs = allSubscriptions
          .where((s) => s.currency == curr.code)
          .toList();
      final currRecIncome = allRecurringIncome
          .where((r) => r.currency == curr.code && r.status == 'active')
          .toList();
      final currRecExpenses = allRecurringExpenses
          .where((r) => r.currency == curr.code && r.status == 'active')
          .toList();
      final currDebts = allDebts.where((d) => d.currency == curr.code).toList();
      final currGoals = allSavingsGoals
          .where((g) => g.currency == curr.code)
          .toList();

      final hasAnyCurrData =
          currTxs.isNotEmpty ||
          currBudgets.isNotEmpty ||
          currSubs.isNotEmpty ||
          currRecIncome.isNotEmpty ||
          currRecExpenses.isNotEmpty ||
          currDebts.isNotEmpty ||
          currGoals.isNotEmpty;

      // 1. Month-over-month expense change (>= 15%)
      _detectMomExpenseChange(
        insights: insights,
        curr: curr,
        currExpenses: ordinaryCurrExpenses,
        prevExpenses: ordinaryPrevExpenses,
        periodStart: periodStart,
        periodEnd: periodEnd,
        baselineStart: baselineStart,
        baselineEnd: baselineEnd,
        refDay: ref.day,
        daysInMonth: daysInMonth,
        isPartialMonth: isPartialMonth,
      );

      // 2a. Month-over-month income change (>= 15%)
      _detectMomIncomeChange(
        insights: insights,
        curr: curr,
        currIncome: ordinaryCurrIncome,
        prevIncome: ordinaryPrevIncome,
        periodStart: periodStart,
        periodEnd: periodEnd,
        baselineStart: baselineStart,
        baselineEnd: baselineEnd,
        refDay: ref.day,
        daysInMonth: daysInMonth,
        isPartialMonth: isPartialMonth,
      );

      // 2b. Regular salary / recurring income pattern detection
      _detectRecurringIncomePatterns(
        insights: insights,
        curr: curr,
        allCurrTxs: currTxs,
        activeRules: currRecIncome,
        periodStart: periodStart,
        periodEnd: periodEnd,
        categoryMap: categoryMap,
      );

      // 3. Top spending categories (split-aware)
      _detectTopSpendingCategories(
        insights: insights,
        curr: curr,
        currExpenses: ordinaryCurrExpenses,
        allocationsByTx: allocationsByTx,
        categoryMap: categoryMap,
        periodStart: periodStart,
        periodEnd: periodEnd,
      );

      // 4. Subscription commitment trend & active count (strictly factual)
      _detectSubscriptionCommitments(
        insights: insights,
        curr: curr,
        currSubs: currSubs,
        allSubPeriods: allSubPeriods,
        periodStart: periodStart,
        periodEnd: periodEnd,
        baselineStart: baselineStart,
        baselineEnd: baselineEnd,
      );

      // 5. Unusual transaction outlier detector
      _detectExpenseOutliers(
        insights: insights,
        curr: curr,
        allCurrTxs: currTxs,
        currExpenses: ordinaryCurrExpenses,
        periodStart: periodStart,
        periodEnd: periodEnd,
      );

      // 6. Budget warning / overrun insights
      _detectBudgetInsights(
        insights: insights,
        curr: curr,
        year: ref.year,
        month: ref.month,
        budgets: currBudgets,
        budgetPeriods: allBudgetPeriods,
        currExpenses: ordinaryCurrExpenses,
        allocationsByTx: allocationsByTx,
        periodStart: periodStart,
        periodEnd: periodEnd,
      );

      // 7. Upcoming obligations (next 14 days)
      _detectUpcomingObligations(
        insights: insights,
        curr: curr,
        today: today,
        upcomingEnd: upcomingEnd,
        currDebts: currDebts,
        allInstallments: allDebtInstallments,
        currRecExpenses: currRecExpenses,
        currSubs: currSubs,
      );

      // 8a. Debt balance overview & period changes
      _detectDebtOverview(
        insights: insights,
        curr: curr,
        currDebts: currDebts,
        allPayments: allDebtPayments,
        allCurrTxs: currTxs,
        periodStart: periodStart,
        periodEnd: periodEnd,
      );

      // 8b. Savings goal progress
      _detectSavingsProgress(
        insights: insights,
        curr: curr,
        currGoals: currGoals,
        allContribs: allSavingsContribs,
        periodStart: periodStart,
        periodEnd: periodEnd,
      );

      // 9. Insufficient-history / sparse-data qualification
      final shouldEmitSparse =
          hasAnyCurrData ||
          currency != null ||
          (!anyDataInDb && curr == CurrencyCode.tryCurrency);
      if (shouldEmitSparse) {
        _detectSparseData(
          insights: insights,
          curr: curr,
          currOrdinaryCount:
              ordinaryCurrExpenses.length + ordinaryCurrIncome.length,
          prevOrdinaryCount:
              ordinaryPrevExpenses.length + ordinaryPrevIncome.length,
          periodStart: periodStart,
          periodEnd: periodEnd,
          baselineStart: baselineStart,
          baselineEnd: baselineEnd,
        );
      }
    }

    insights.sort((a, b) {
      final sevCmp = _severityRank(
        a.severity,
      ).compareTo(_severityRank(b.severity));
      if (sevCmp != 0) return sevCmp;
      final currRankA = _currencyRank(a.currency);
      final currRankB = _currencyRank(b.currency);
      if (currRankA != currRankB) return currRankA.compareTo(currRankB);
      return a.id.compareTo(b.id);
    });

    return insights;
  }

  // ---------------------------------------------------------------------------
  // 1. Month-over-Month Expense Change
  // ---------------------------------------------------------------------------

  void _detectMomExpenseChange({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required List<Transaction> currExpenses,
    required List<Transaction> prevExpenses,
    required DateTime periodStart,
    required DateTime periodEnd,
    required DateTime baselineStart,
    required DateTime baselineEnd,
    required int refDay,
    required int daysInMonth,
    required bool isPartialMonth,
  }) {
    final prevTotal = _sumAmounts(prevExpenses);
    final currTotal = _sumAmounts(currExpenses);
    if (prevTotal <= 0 || prevExpenses.isEmpty || currExpenses.isEmpty) {
      return;
    }

    final deltaMinor = currTotal - prevTotal;
    final pct = (deltaMinor / prevTotal) * 100.0;
    if (pct.abs() < 15.0) return;

    final isIncrease = deltaMinor > 0;
    final absPctStr = pct.abs().toStringAsFixed(1);
    final severity = isIncrease
        ? (pct >= 35.0 ? InsightSeverity.alert : InsightSeverity.warning)
        : InsightSeverity.positive;
    final confidence = _pairConfidence(
      currExpenses.length,
      prevExpenses.length,
    );
    final currFmt = MoneyFormatter.format(currTotal, curr);
    final prevFmt = MoneyFormatter.format(prevTotal, curr);
    final deltaFmt = MoneyFormatter.format(deltaMinor.abs(), curr);

    final partialAr = isPartialMonth
        ? ' ملاحظة: الشهر الحالي لا يزال قيد التقدم (اليوم $refDay من $daysInMonth).'
        : '';
    final partialTr = isPartialMonth
        ? ' Not: Mevcut ay henüz tamamlanmadı ($daysInMonth günün $refDay. günü).'
        : '';

    final ids = _sortedUniqueIds([...currExpenses, ...prevExpenses]);

    insights.add(
      FinancialInsight(
        id: 'expense_mom_change_${curr.code}_${periodStart.year}_${periodStart.month}',
        kind: 'expense_mom_change',
        severity: severity,
        currency: curr,
        titleAr: isIncrease
            ? 'ارتفاع المصروفات (${curr.code}) بنسبة $absPctStr%'
            : 'انخفاض المصروفات (${curr.code}) بنسبة $absPctStr%',
        titleTr: isIncrease
            ? 'Harcamalarda %$absPctStr artış (${curr.code})'
            : 'Harcamalarda %$absPctStr düşüş (${curr.code})',
        summaryAr:
            'بلغت المصروفات العادية $currFmt مقابل $prevFmt في الشهر السابق (فرق $deltaFmt). تُستثنى التحويلات وسداد الديون.',
        summaryTr:
            'Olağan harcamalar geçen ayki $prevFmt tutarına karşı $currFmt oldu (fark $deltaFmt). Transferler ve borç ödemeleri hariçtir.',
        calculationDetail:
            '((currMinor=$currTotal - prevMinor=$prevTotal) / prevMinor=$prevTotal) * 100 = ${pct.toStringAsFixed(2)}%; currTxCount=${currExpenses.length}, prevTxCount=${prevExpenses.length}; period=${_isoDate(periodStart)}..${_isoDate(periodEnd)}; baseline=${_isoDate(baselineStart)}..${_isoDate(baselineEnd)}',
        periodStart: periodStart,
        periodEnd: periodEnd,
        baselineStart: baselineStart,
        baselineEnd: baselineEnd,
        confidence: confidence,
        coverageNoteAr:
            'مبني على ${currExpenses.length} معاملة مصروف في الفترة الحالية و${prevExpenses.length} في فترة الأساس.$partialAr',
        coverageNoteTr:
            'Mevcut dönemde ${currExpenses.length} ve baz dönemde ${prevExpenses.length} harcama işlemine dayanır.$partialTr',
        supportingTransactionIds: ids,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 2a. Month-over-Month Income Change
  // ---------------------------------------------------------------------------

  void _detectMomIncomeChange({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required List<Transaction> currIncome,
    required List<Transaction> prevIncome,
    required DateTime periodStart,
    required DateTime periodEnd,
    required DateTime baselineStart,
    required DateTime baselineEnd,
    required int refDay,
    required int daysInMonth,
    required bool isPartialMonth,
  }) {
    final prevTotal = _sumAmounts(prevIncome);
    final currTotal = _sumAmounts(currIncome);
    if (prevTotal <= 0 || prevIncome.isEmpty || currIncome.isEmpty) {
      return;
    }

    final deltaMinor = currTotal - prevTotal;
    final pct = (deltaMinor / prevTotal) * 100.0;
    if (pct.abs() < 15.0) return;

    final isIncrease = deltaMinor > 0;
    final absPctStr = pct.abs().toStringAsFixed(1);
    final severity = isIncrease
        ? InsightSeverity.positive
        : InsightSeverity.warning;
    final confidence = _pairConfidence(currIncome.length, prevIncome.length);
    final currFmt = MoneyFormatter.format(currTotal, curr);
    final prevFmt = MoneyFormatter.format(prevTotal, curr);
    final deltaFmt = MoneyFormatter.format(deltaMinor.abs(), curr);

    final partialAr = isPartialMonth
        ? ' ملاحظة: الشهر الحالي لا يزال قيد التقدم (اليوم $refDay من $daysInMonth).'
        : '';
    final partialTr = isPartialMonth
        ? ' Not: Mevcut ay henüz tamamlanmadı ($daysInMonth günün $refDay. günü).'
        : '';

    final ids = _sortedUniqueIds([...currIncome, ...prevIncome]);

    insights.add(
      FinancialInsight(
        id: 'income_mom_change_${curr.code}_${periodStart.year}_${periodStart.month}',
        kind: 'income_mom_change',
        severity: severity,
        currency: curr,
        titleAr: isIncrease
            ? 'زيادة الدخل (${curr.code}) بنسبة $absPctStr%'
            : 'انخفاض الدخل (${curr.code}) بنسبة $absPctStr%',
        titleTr: isIncrease
            ? 'Gelirde %$absPctStr artış (${curr.code})'
            : 'Gelirde %$absPctStr düşüş (${curr.code})',
        summaryAr:
            'بلغ الدخل العادي $currFmt مقابل $prevFmt في الشهر السابق (فرق $deltaFmt). تُستثنى التحويلات وتحصيل الديون.',
        summaryTr:
            'Olağan gelir geçen ayki $prevFmt tutarına karşı $currFmt oldu (fark $deltaFmt). Transferler ve borç tahsilatları hariçtir.',
        calculationDetail:
            '((currMinor=$currTotal - prevMinor=$prevTotal) / prevMinor=$prevTotal) * 100 = ${pct.toStringAsFixed(2)}%; currTxCount=${currIncome.length}, prevTxCount=${prevIncome.length}; period=${_isoDate(periodStart)}..${_isoDate(periodEnd)}; baseline=${_isoDate(baselineStart)}..${_isoDate(baselineEnd)}',
        periodStart: periodStart,
        periodEnd: periodEnd,
        baselineStart: baselineStart,
        baselineEnd: baselineEnd,
        confidence: confidence,
        coverageNoteAr:
            'مبني على ${currIncome.length} معاملة دخل في الفترة الحالية و${prevIncome.length} في فترة الأساس.$partialAr',
        coverageNoteTr:
            'Mevcut dönemde ${currIncome.length} ve baz dönemde ${prevIncome.length} gelir işlemine dayanır.$partialTr',
        supportingTransactionIds: ids,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 2b. Regular Salary / Recurring Income Pattern Detection
  // ---------------------------------------------------------------------------

  void _detectRecurringIncomePatterns({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required List<Transaction> allCurrTxs,
    required List<RecurringIncomeRule> activeRules,
    required DateTime periodStart,
    required DateTime periodEnd,
    required Map<int, Category> categoryMap,
  }) {
    final lookbackStart = DateTime(periodStart.year, periodStart.month - 5, 1);
    final recentIncome = allCurrTxs
        .where(
          (t) =>
              t.type == 'income' && _inRange(t.date, lookbackStart, periodEnd),
        )
        .toList();

    // Group by normalized description (preferred) or category key.
    final groups = <String, List<Transaction>>{};
    for (final tx in recentIncome) {
      final normDesc = _normalizeKey(tx.description);
      final key = normDesc.isNotEmpty
          ? 'desc:$normDesc'
          : (tx.categoryId != null ? 'cat:${tx.categoryId}' : '');
      if (key.isEmpty) continue;
      groups.putIfAbsent(key, () => []).add(tx);
    }

    final candidates =
        <
          ({
            String labelAr,
            String labelTr,
            String key,
            int medianMinor,
            int distinctMonths,
            List<Transaction> txs,
          })
        >[];

    for (final entry in groups.entries) {
      final txs = entry.value;
      final months = txs.map((t) => '${t.date.year}-${t.date.month}').toSet();
      if (months.length < 2) continue;

      final amounts = txs.map((t) => t.amountMinor).toList()..sort();
      final median = _median(amounts);
      if (median <= 0) continue;

      final maxDeviation = amounts
          .map((a) => (a - median).abs() / median)
          .reduce(math.max);
      if (maxDeviation > 0.15) continue;

      String labelAr;
      String labelTr;
      if (entry.key.startsWith('desc:')) {
        final sample = txs.last.description.trim();
        labelAr = sample;
        labelTr = sample;
      } else {
        final catId = int.parse(entry.key.substring(4));
        final cat = categoryMap[catId];
        labelAr = cat?.customName ?? cat?.nameAr ?? 'دخل';
        labelTr = cat?.customName ?? cat?.nameTr ?? 'Gelir';
      }

      candidates.add((
        labelAr: labelAr,
        labelTr: labelTr,
        key: entry.key,
        medianMinor: median.round(),
        distinctMonths: months.length,
        txs: txs,
      ));
    }

    candidates.sort((a, b) {
      final mCmp = b.distinctMonths.compareTo(a.distinctMonths);
      if (mCmp != 0) return mCmp;
      return b.medianMinor.compareTo(a.medianMinor);
    });

    if (candidates.isNotEmpty) {
      final top = candidates.first;
      final medianFmt = MoneyFormatter.format(top.medianMinor, curr);
      final ids = _sortedUniqueIds(top.txs);
      final ruleIds = activeRules.map((r) => r.id).toList()..sort();
      final confidence = top.distinctMonths >= 3
          ? InsightConfidence.high
          : InsightConfidence.medium;

      insights.add(
        FinancialInsight(
          id: 'recurring_income_pattern_${curr.code}_${periodStart.year}_${periodStart.month}',
          kind: 'recurring_income_pattern',
          severity: InsightSeverity.positive,
          currency: curr,
          titleAr: 'نمط دخل منتظم (${curr.code}): ${top.labelAr}',
          titleTr: 'Düzenli gelir kalıbı (${curr.code}): ${top.labelTr}',
          summaryAr:
              'رُصد دخل متكرر "${top.labelAr}" في ${top.distinctMonths} أشهر منفصلة بمتوسط وسيط $medianFmt شهرياً.',
          summaryTr:
              '"${top.labelTr}" geliri ${top.distinctMonths} farklı ayda yaklaşık $medianFmt medyan tutarla düzenli olarak görüldü.',
          calculationDetail:
              'groupKey=${top.key}; distinctMonths=${top.distinctMonths}; txCount=${top.txs.length}; medianMinor=${top.medianMinor}; maxDeviationPct<=15%; window=${_isoDate(lookbackStart)}..${_isoDate(periodEnd)}',
          periodStart: periodStart,
          periodEnd: periodEnd,
          baselineStart: lookbackStart,
          baselineEnd: periodEnd,
          confidence: confidence,
          coverageNoteAr:
              'يعتمد على تطابق الوصف أو التصنيف خلال آخر 6 أشهر بتفاوت أقل من 15%. قواعد الدخل المتكرر النشطة: ${activeRules.length}.',
          coverageNoteTr:
              'Son 6 ayda %15 sapma sınırıyla açıklama/kategori eşleşmesine dayanır. Aktif düzenli gelir kuralı: ${activeRules.length}.',
          supportingTransactionIds: ids,
          supportingEntityIds: ruleIds,
        ),
      );
      return;
    }

    if (activeRules.isNotEmpty) {
      var monthlyMinor = 0;
      for (final rule in activeRules) {
        monthlyMinor += _recurringToMonthlyMinor(
          rule.amountMinor,
          rule.frequency,
          rule.customIntervalDays,
        );
      }
      final monthlyFmt = MoneyFormatter.format(monthlyMinor, curr);
      final ruleIds = activeRules.map((r) => r.id).toList()..sort();

      insights.add(
        FinancialInsight(
          id: 'recurring_income_rules_${curr.code}_${periodStart.year}_${periodStart.month}',
          kind: 'recurring_income_pattern',
          severity: InsightSeverity.info,
          currency: curr,
          titleAr: 'دخل متكرر مجدول (${curr.code})',
          titleTr: 'Planlı düzenli gelir (${curr.code})',
          summaryAr:
              'لديك ${activeRules.length} قاعدة دخل متكرر نشطة بمكافئ شهري تقديري $monthlyFmt.',
          summaryTr:
              'Tahmini aylık karşılığı $monthlyFmt olan ${activeRules.length} aktif düzenli gelir kuralınız var.',
          calculationDetail:
              'activeRules=${activeRules.length}; monthlyEquivalentMinor=$monthlyMinor; ruleIds=$ruleIds',
          periodStart: periodStart,
          periodEnd: periodEnd,
          confidence: InsightConfidence.medium,
          coverageNoteAr:
              'مبني على قواعد الدخل المتكرر النشطة المسجلة في التطبيق.',
          coverageNoteTr:
              'Uygulamada kayıtlı aktif düzenli gelir kurallarına dayanır.',
          supportingEntityIds: ruleIds,
        ),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 3. Top Spending Categories (Split-aware)
  // ---------------------------------------------------------------------------

  void _detectTopSpendingCategories({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required List<Transaction> currExpenses,
    required Map<int, List<TransactionAllocation>> allocationsByTx,
    required Map<int, Category> categoryMap,
    required DateTime periodStart,
    required DateTime periodEnd,
  }) {
    if (currExpenses.isEmpty) return;

    final totalMinor = _sumAmounts(currExpenses);
    if (totalMinor <= 0) return;

    final catTotals = <int?, int>{};
    final catTxIds = <int?, Set<int>>{};
    var splitTxCount = 0;

    for (final tx in currExpenses) {
      final splits = allocationsByTx[tx.id];
      if (splits != null && splits.isNotEmpty) {
        splitTxCount++;
        var allocatedSum = 0;
        for (final alloc in splits) {
          if (alloc.currency != curr.code) continue;
          catTotals[alloc.categoryId] =
              (catTotals[alloc.categoryId] ?? 0) + alloc.amountMinor;
          catTxIds.putIfAbsent(alloc.categoryId, () => {}).add(tx.id);
          allocatedSum += alloc.amountMinor;
        }
        final remainder = tx.amountMinor - allocatedSum;
        if (remainder > 0) {
          catTotals[tx.categoryId] =
              (catTotals[tx.categoryId] ?? 0) + remainder;
          catTxIds.putIfAbsent(tx.categoryId, () => {}).add(tx.id);
        }
      } else {
        catTotals[tx.categoryId] =
            (catTotals[tx.categoryId] ?? 0) + tx.amountMinor;
        catTxIds.putIfAbsent(tx.categoryId, () => {}).add(tx.id);
      }
    }

    final sorted = catTotals.entries.toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        if (cmp != 0) return cmp;
        return (a.key ?? -1).compareTo(b.key ?? -1);
      });

    final top = sorted.take(3).toList();
    if (top.isEmpty) return;

    final partsAr = <String>[];
    final partsTr = <String>[];
    final formulaParts = <String>[];
    final citedTxIds = <int>{};
    final citedCatIds = <int>[];

    for (final entry in top) {
      final cat = entry.key != null ? categoryMap[entry.key!] : null;
      final nameAr = cat?.customName ?? cat?.nameAr ?? 'غير مصنف';
      final nameTr = cat?.customName ?? cat?.nameTr ?? 'Kategorisiz';
      final share = (entry.value / totalMinor) * 100.0;
      final amtFmt = MoneyFormatter.format(entry.value, curr);
      partsAr.add('$nameAr: $amtFmt (${share.toStringAsFixed(1)}%)');
      partsTr.add('$nameTr: $amtFmt (%${share.toStringAsFixed(1)})');
      formulaParts.add(
        'cat=${entry.key ?? 'null'}:${entry.value}/$totalMinor (${share.toStringAsFixed(2)}%)',
      );
      if (entry.key != null) citedCatIds.add(entry.key!);
      citedTxIds.addAll(catTxIds[entry.key] ?? const {});
    }

    final sortedTxIds = citedTxIds.toList()..sort();
    citedCatIds.sort();
    final confidence = currExpenses.length >= 5
        ? InsightConfidence.high
        : (currExpenses.length >= 3
              ? InsightConfidence.medium
              : InsightConfidence.low);

    insights.add(
      FinancialInsight(
        id: 'top_spending_categories_${curr.code}_${periodStart.year}_${periodStart.month}',
        kind: 'top_spending_categories',
        severity: InsightSeverity.info,
        currency: curr,
        titleAr: 'أعلى فئات الإنفاق (${curr.code})',
        titleTr: 'En yüksek harcama kategorileri (${curr.code})',
        summaryAr: partsAr.join(' • '),
        summaryTr: partsTr.join(' • '),
        calculationDetail:
            'totalExpenseMinor=$totalMinor; txCount=${currExpenses.length}; splitTxCount=$splitTxCount; ${formulaParts.join(', ')}',
        periodStart: periodStart,
        periodEnd: periodEnd,
        confidence: confidence,
        coverageNoteAr: splitTxCount > 0
            ? 'يأخذ التقسيمات الفرعية للمعاملات بعين الاعتبار ($splitTxCount معاملة مقسمة). يستثني التحويلات والديون.'
            : 'مبني على ${currExpenses.length} معاملة مصروف عادية. يستثني التحويلات والديون.',
        coverageNoteTr: splitTxCount > 0
            ? 'Bölünmüş işlem dağılımlarını dikkate alır ($splitTxCount bölünmüş işlem). Transfer ve borçlar hariçtir.'
            : '${currExpenses.length} olağan harcama işlemine dayanır. Transfer ve borçlar hariçtir.',
        supportingTransactionIds: sortedTxIds,
        supportingEntityIds: citedCatIds,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 4. Subscription Commitment Trend & Active Count (Strictly Factual)
  // ---------------------------------------------------------------------------

  void _detectSubscriptionCommitments({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required List<Subscription> currSubs,
    required List<SubscriptionBillingPeriod> allSubPeriods,
    required DateTime periodStart,
    required DateTime periodEnd,
    required DateTime baselineStart,
    required DateTime baselineEnd,
  }) {
    final activeSubs = currSubs.where((s) => s.status == 'active').toList();
    if (activeSubs.isEmpty) return;

    var monthlyEquivalentMinor = 0;
    for (final sub in activeSubs) {
      monthlyEquivalentMinor += _subscriptionToMonthlyMinor(
        sub.amountMinor,
        sub.billingFrequency,
        sub.customIntervalDays,
      );
    }
    final annualEquivalentMinor = monthlyEquivalentMinor * 12;

    final paidStatuses = {'paid', 'auto_posted'};
    final currPaidPeriods = allSubPeriods
        .where(
          (p) =>
              p.currency == curr.code &&
              paidStatuses.contains(p.status) &&
              _inRange(p.paidAt ?? p.dueDate, periodStart, periodEnd),
        )
        .toList();
    final prevPaidPeriods = allSubPeriods
        .where(
          (p) =>
              p.currency == curr.code &&
              paidStatuses.contains(p.status) &&
              _inRange(p.paidAt ?? p.dueDate, baselineStart, baselineEnd),
        )
        .toList();

    final currPaidMinor = currPaidPeriods.fold<int>(
      0,
      (s, p) => s + p.amountMinor,
    );
    final prevPaidMinor = prevPaidPeriods.fold<int>(
      0,
      (s, p) => s + p.amountMinor,
    );

    var severity = InsightSeverity.info;
    String trendAr = '';
    String trendTr = '';
    String trendFormula = 'no_baseline_paid_periods';

    if (prevPaidMinor > 0 && currPaidMinor > 0) {
      final deltaPct =
          ((currPaidMinor - prevPaidMinor) / prevPaidMinor) * 100.0;
      trendFormula =
          'currPaidMinor=$currPaidMinor; prevPaidMinor=$prevPaidMinor; deltaPct=${deltaPct.toStringAsFixed(2)}%';
      if (deltaPct >= 15.0) {
        severity = InsightSeverity.warning;
        trendAr =
            ' المدفوع هذا الشهر: ${MoneyFormatter.format(currPaidMinor, curr)} مقابل ${MoneyFormatter.format(prevPaidMinor, curr)} الشهر السابق (+${deltaPct.toStringAsFixed(1)}%).';
        trendTr =
            ' Bu ay ödenen: ${MoneyFormatter.format(currPaidMinor, curr)}, geçen ay ${MoneyFormatter.format(prevPaidMinor, curr)} (+%${deltaPct.toStringAsFixed(1)}).';
      } else if (deltaPct <= -15.0) {
        trendAr =
            ' المدفوع هذا الشهر: ${MoneyFormatter.format(currPaidMinor, curr)} مقابل ${MoneyFormatter.format(prevPaidMinor, curr)} الشهر السابق (${deltaPct.toStringAsFixed(1)}%).';
        trendTr =
            ' Bu ay ödenen: ${MoneyFormatter.format(currPaidMinor, curr)}, geçen ay ${MoneyFormatter.format(prevPaidMinor, curr)} (%${deltaPct.toStringAsFixed(1)}).';
      } else {
        trendAr =
            ' المدفوع هذا الشهر: ${MoneyFormatter.format(currPaidMinor, curr)} (مقارب للشهر السابق ${MoneyFormatter.format(prevPaidMinor, curr)}).';
        trendTr =
            ' Bu ay ödenen: ${MoneyFormatter.format(currPaidMinor, curr)} (geçen aya yakın: ${MoneyFormatter.format(prevPaidMinor, curr)}).';
      }
    } else if (currPaidMinor > 0) {
      trendFormula = 'currPaidMinor=$currPaidMinor; prevPaidMinor=0';
      trendAr =
          ' المدفوع المسجل هذا الشهر: ${MoneyFormatter.format(currPaidMinor, curr)}.';
      trendTr =
          ' Bu ay kaydedilen ödeme: ${MoneyFormatter.format(currPaidMinor, curr)}.';
    }

    final monthlyFmt = MoneyFormatter.format(monthlyEquivalentMinor, curr);
    final annualFmt = MoneyFormatter.format(annualEquivalentMinor, curr);
    final subIds = activeSubs.map((s) => s.id).toList()..sort();
    final txIds = [
      ...currPaidPeriods.map((p) => p.transactionId),
      ...prevPaidPeriods.map((p) => p.transactionId),
    ].whereType<int>().toSet().toList()..sort();

    insights.add(
      FinancialInsight(
        id: 'subscription_commitments_${curr.code}_${periodStart.year}_${periodStart.month}',
        kind: 'subscription_commitments',
        severity: severity,
        currency: curr,
        titleAr:
            'التزامات الاشتراكات النشطة (${curr.code}): ${activeSubs.length}',
        titleTr:
            'Aktif abonelik yükümlülükleri (${curr.code}): ${activeSubs.length}',
        summaryAr:
            'لديك ${activeSubs.length} اشتراك نشط بمكافئ شهري تقديري $monthlyFmt ($annualFmt سنوياً).$trendAr',
        summaryTr:
            '${activeSubs.length} aktif aboneliğin tahmini aylık karşılığı $monthlyFmt (yıllık $annualFmt).$trendTr',
        calculationDetail:
            'activeCount=${activeSubs.length}; monthlyEquivalentMinor=$monthlyEquivalentMinor; annualEquivalentMinor=$annualEquivalentMinor; $trendFormula',
        periodStart: periodStart,
        periodEnd: periodEnd,
        baselineStart: prevPaidPeriods.isNotEmpty ? baselineStart : null,
        baselineEnd: prevPaidPeriods.isNotEmpty ? baselineEnd : null,
        confidence: activeSubs.length >= 2
            ? InsightConfidence.high
            : InsightConfidence.medium,
        coverageNoteAr:
            'يعرض هذا المؤشر بيانات الاشتراكات النشطة وسجل الدفعات فقط، ولا يقيس مستوى الاستخدام الفعلي للخدمة.',
        coverageNoteTr:
            'Bu öngörü yalnızca aktif abonelik kayıtlarına ve ödeme geçmişine dayanır; fiili kullanım düzeyini ölçmez.',
        supportingTransactionIds: txIds,
        supportingEntityIds: subIds,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 5. Unusual Transaction Outlier Detector
  // ---------------------------------------------------------------------------

  void _detectExpenseOutliers({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required List<Transaction> allCurrTxs,
    required List<Transaction> currExpenses,
    required DateTime periodStart,
    required DateTime periodEnd,
  }) {
    if (currExpenses.isEmpty) return;

    final allExpenses = allCurrTxs.where((t) => t.type == 'expense').toList();
    final lookbackStart = DateTime(periodStart.year, periodStart.month - 6, 1);

    final priorBeforeMonth = allExpenses
        .where(
          (t) =>
              t.date.isBefore(periodStart) && !t.date.isBefore(lookbackStart),
        )
        .toList();

    final outliers =
        <
          ({
            Transaction tx,
            int priorCount,
            double mean,
            double stdDev,
            double median,
            double threshold,
            DateTime baseStart,
            DateTime baseEnd,
          })
        >[];

    for (final tx in currExpenses) {
      final prior = priorBeforeMonth.length >= 5
          ? priorBeforeMonth
          : allExpenses
                .where(
                  (p) =>
                      p.id != tx.id &&
                      (p.date.isBefore(tx.date) ||
                          (p.date.isAtSameMomentAs(tx.date) && p.id < tx.id)),
                )
                .toList();
      if (prior.length < 5) continue;

      final values = prior.map((p) => p.amountMinor).toList()..sort();
      final mean = values.reduce((a, b) => a + b) / values.length;
      final variance =
          values.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) /
          values.length;
      final stdDev = math.sqrt(variance);
      final median = _median(values);
      final threshold = mean + (2.0 * stdDev);

      if (tx.amountMinor > threshold && tx.amountMinor >= 1.5 * median) {
        outliers.add((
          tx: tx,
          priorCount: prior.length,
          mean: mean,
          stdDev: stdDev,
          median: median,
          threshold: threshold,
          baseStart: prior.first.date,
          baseEnd: prior.last.date,
        ));
      }
    }

    outliers.sort((a, b) => b.tx.amountMinor.compareTo(a.tx.amountMinor));

    for (final out in outliers.take(3)) {
      final amtFmt = MoneyFormatter.format(out.tx.amountMinor, curr);
      final medianFmt = MoneyFormatter.format(out.median.round(), curr);
      final label = out.tx.description.trim().isNotEmpty
          ? out.tx.description.trim()
          : '#${out.tx.id}';
      final severity = out.tx.amountMinor >= 3.0 * out.median
          ? InsightSeverity.alert
          : InsightSeverity.warning;
      final confidence = out.priorCount >= 12
          ? InsightConfidence.high
          : InsightConfidence.medium;

      insights.add(
        FinancialInsight(
          id: 'expense_outlier_${curr.code}_tx_${out.tx.id}',
          kind: 'expense_outlier',
          severity: severity,
          currency: curr,
          titleAr: 'مصروف غير معتاد (${curr.code}): $amtFmt',
          titleTr: 'Olağan dışı harcama (${curr.code}): $amtFmt',
          summaryAr:
              'المعاملة "$label" بقيمة $amtFmt تتجاوز المعتاد (الوسيط السابق $medianFmt) استناداً إلى ${out.priorCount} معاملة سابقة.',
          summaryTr:
              '"$label" işlemi ($amtFmt), önceki ${out.priorCount} işleme göre olağan aralığın üzerinde (önceki medyan $medianFmt).',
          calculationDetail:
              'txId=${out.tx.id}; amountMinor=${out.tx.amountMinor}; n=${out.priorCount}; mean=${out.mean.toStringAsFixed(2)}; stdDev=${out.stdDev.toStringAsFixed(2)}; threshold(mean+2*stdDev)=${out.threshold.toStringAsFixed(2)}; median=${out.median.toStringAsFixed(2)}; 1.5*median=${(1.5 * out.median).toStringAsFixed(2)}',
          periodStart: periodStart,
          periodEnd: periodEnd,
          baselineStart: out.baseStart,
          baselineEnd: out.baseEnd,
          confidence: confidence,
          coverageNoteAr:
              'مقارن مع ${out.priorCount} مصروف سابق بنفس العملة (${_isoDate(out.baseStart)} إلى ${_isoDate(out.baseEnd)}).',
          coverageNoteTr:
              'Aynı para birimindeki ${out.priorCount} önceki harcamayla karşılaştırıldı (${_isoDate(out.baseStart)} - ${_isoDate(out.baseEnd)}).',
          supportingTransactionIds: [out.tx.id],
        ),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 6. Budget Warning / Overrun Insights
  // ---------------------------------------------------------------------------

  void _detectBudgetInsights({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required int year,
    required int month,
    required List<Budget> budgets,
    required List<BudgetPeriod> budgetPeriods,
    required List<Transaction> currExpenses,
    required Map<int, List<TransactionAllocation>> allocationsByTx,
    required DateTime periodStart,
    required DateTime periodEnd,
  }) {
    if (budgets.isEmpty) return;

    final periodByBudget = <int, BudgetPeriod>{};
    for (final bp in budgetPeriods) {
      if (bp.year == year && bp.month == month) {
        periodByBudget[bp.budgetId] = bp;
      }
    }

    for (final budget in budgets) {
      final bp = periodByBudget[budget.id];
      final effectiveLimitMinor = bp?.effectiveLimitMinor ?? budget.limitMinor;
      if (effectiveLimitMinor <= 0) continue;

      var spentMinor = 0;
      final matchedTxIds = <int>{};

      for (final tx in currExpenses) {
        if (budget.accountId != null && tx.accountId != budget.accountId) {
          continue;
        }
        if (budget.categoryId == null) {
          spentMinor += tx.amountMinor;
          matchedTxIds.add(tx.id);
          continue;
        }

        final splits = allocationsByTx[tx.id];
        if (splits != null && splits.isNotEmpty) {
          var splitMatched = false;
          var allocatedSum = 0;
          for (final alloc in splits) {
            if (alloc.currency != curr.code) continue;
            allocatedSum += alloc.amountMinor;
            if (alloc.categoryId == budget.categoryId) {
              spentMinor += alloc.amountMinor;
              splitMatched = true;
            }
          }
          final remainder = tx.amountMinor - allocatedSum;
          if (remainder > 0 && tx.categoryId == budget.categoryId) {
            spentMinor += remainder;
            splitMatched = true;
          }
          if (splitMatched) matchedTxIds.add(tx.id);
        } else if (tx.categoryId == budget.categoryId) {
          spentMinor += tx.amountMinor;
          matchedTxIds.add(tx.id);
        }
      }

      final pct = (spentMinor / effectiveLimitMinor) * 100.0;
      final isOver = spentMinor > effectiveLimitMinor;
      if (!isOver && pct < budget.warningThresholdPercent) continue;

      final spentFmt = MoneyFormatter.format(spentMinor, curr);
      final limitFmt = MoneyFormatter.format(effectiveLimitMinor, curr);
      final pctStr = pct.toStringAsFixed(1);
      final sortedTxIds = matchedTxIds.toList()..sort();

      insights.add(
        FinancialInsight(
          id: '${isOver ? 'budget_overrun' : 'budget_warning'}_${curr.code}_budget_${budget.id}_${year}_$month',
          kind: isOver ? 'budget_overrun' : 'budget_warning',
          severity: isOver ? InsightSeverity.alert : InsightSeverity.warning,
          currency: curr,
          titleAr: isOver
              ? 'تجاوز الميزانية (${budget.name}): $pctStr%'
              : 'اقتراب من حد الميزانية (${budget.name}): $pctStr%',
          titleTr: isOver
              ? 'Bütçe aşıldı (${budget.name}): %$pctStr'
              : 'Bütçe sınırına yaklaşıldı (${budget.name}): %$pctStr',
          summaryAr: isOver
              ? 'تم إنفاق $spentFmt من أصل حد فعلي $limitFmt (تجاوز بمقدار ${MoneyFormatter.format(spentMinor - effectiveLimitMinor, curr)}).'
              : 'تم إنفاق $spentFmt من أصل حد فعلي $limitFmt (المتبقي ${MoneyFormatter.format(math.max(0, effectiveLimitMinor - spentMinor), curr)}).',
          summaryTr: isOver
              ? 'Etkin limit $limitFmt iken $spentFmt harcandı (aşım: ${MoneyFormatter.format(spentMinor - effectiveLimitMinor, curr)}).'
              : 'Etkin limit $limitFmt iken $spentFmt harcandı (kalan: ${MoneyFormatter.format(math.max(0, effectiveLimitMinor - spentMinor), curr)}).',
          calculationDetail:
              'budgetId=${budget.id}; spentMinor=$spentMinor; effectiveLimitMinor=$effectiveLimitMinor; baseLimitMinor=${budget.limitMinor}; rolloverMinor=${bp?.rolloverMinor ?? 0}; usagePct=${pct.toStringAsFixed(2)}%; thresholdPct=${budget.warningThresholdPercent}%',
          periodStart: periodStart,
          periodEnd: periodEnd,
          confidence: InsightConfidence.high,
          coverageNoteAr:
              'يشمل المصروفات العادية المؤكدة والتقسيمات الفرعية المطابقة للميزانية فقط (${sortedTxIds.length} معاملة).',
          coverageNoteTr:
              'Yalnızca bütçeyle eşleşen onaylı olağan harcamaları ve bölünmüş dağılımları içerir (${sortedTxIds.length} işlem).',
          supportingTransactionIds: sortedTxIds,
          supportingEntityIds: [budget.id],
        ),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 7. Upcoming Obligations (Next 14 Days)
  // ---------------------------------------------------------------------------

  void _detectUpcomingObligations({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required DateTime today,
    required DateTime upcomingEnd,
    required List<Debt> currDebts,
    required List<DebtInstallment> allInstallments,
    required List<RecurringExpenseRule> currRecExpenses,
    required List<Subscription> currSubs,
  }) {
    final owedByMeDebtIds = currDebts
        .where((d) => d.direction == 'owed_by_me' && d.status != 'paid')
        .map((d) => d.id)
        .toSet();

    final upcomingInstallments = allInstallments
        .where(
          (i) =>
              owedByMeDebtIds.contains(i.debtId) &&
              i.status != 'paid' &&
              (i.amountMinor - i.paidMinor) > 0 &&
              _inRange(i.dueDate, today, upcomingEnd),
        )
        .toList();

    final overdueInstallmentCount = allInstallments
        .where(
          (i) =>
              owedByMeDebtIds.contains(i.debtId) &&
              i.status != 'paid' &&
              (i.amountMinor - i.paidMinor) > 0 &&
              i.dueDate.isBefore(today),
        )
        .length;

    final upcomingRecExpenses = currRecExpenses
        .where((r) => _inRange(r.nextScheduledDate, today, upcomingEnd))
        .toList();

    final upcomingSubs = currSubs
        .where(
          (s) =>
              s.status == 'active' &&
              _inRange(s.nextBillingDate, today, upcomingEnd),
        )
        .toList();

    final installMinor = upcomingInstallments.fold<int>(
      0,
      (s, i) => s + (i.amountMinor - i.paidMinor),
    );
    final recMinor = upcomingRecExpenses.fold<int>(
      0,
      (s, r) => s + r.amountMinor,
    );
    final subMinor = upcomingSubs.fold<int>(0, (s, x) => s + x.amountMinor);
    final totalMinor = installMinor + recMinor + subMinor;
    final totalCount =
        upcomingInstallments.length +
        upcomingRecExpenses.length +
        upcomingSubs.length;

    if (totalCount == 0 && overdueInstallmentCount == 0) return;

    final totalFmt = MoneyFormatter.format(totalMinor, curr);
    final installIds = upcomingInstallments.map((i) => i.id).toList()..sort();
    final recIds = upcomingRecExpenses.map((r) => r.id).toList()..sort();
    final subIds = upcomingSubs.map((s) => s.id).toList()..sort();
    final entityIds = <int>{...installIds, ...recIds, ...subIds}.toList()
      ..sort();

    final overdueAr = overdueInstallmentCount > 0
        ? ' كما يوجد $overdueInstallmentCount قسط دين متأخر.'
        : '';
    final overdueTr = overdueInstallmentCount > 0
        ? ' Ayrıca $overdueInstallmentCount gecikmiş borç taksiti bulunmaktadır.'
        : '';

    insights.add(
      FinancialInsight(
        id: 'upcoming_obligations_${curr.code}_${today.year}_${today.month}_${today.day}',
        kind: 'upcoming_obligations',
        severity: overdueInstallmentCount > 0
            ? InsightSeverity.alert
            : InsightSeverity.warning,
        currency: curr,
        titleAr: 'التزامات قادمة خلال 14 يوماً (${curr.code}): $totalFmt',
        titleTr:
            '14 gün içinde yaklaşan yükümlülükler (${curr.code}): $totalFmt',
        summaryAr:
            'الإجمالي المستحق $totalFmt موزّع على ${upcomingInstallments.length} قسط دين، ${upcomingRecExpenses.length} مصروف متكرر، و${upcomingSubs.length} اشتراك.$overdueAr',
        summaryTr:
            'Toplam $totalFmt: ${upcomingInstallments.length} borç taksiti, ${upcomingRecExpenses.length} düzenli gider ve ${upcomingSubs.length} abonelik yenilemesi.$overdueTr',
        calculationDetail:
            'window=${_isoDate(today)}..${_isoDate(upcomingEnd)}; debtInstallmentsMinor=$installMinor (ids=$installIds); recurringExpenseMinor=$recMinor (ids=$recIds); subscriptionsMinor=$subMinor (ids=$subIds); totalMinor=$totalMinor; overdueInstallmentCount=$overdueInstallmentCount',
        periodStart: today,
        periodEnd: upcomingEnd,
        confidence: InsightConfidence.high,
        coverageNoteAr:
            'مبني على أقساط الديون غير المسددة ومواعيد الاستحقاق المسجلة في قواعد المصروفات المتكررة والاشتراكات النشطة.',
        coverageNoteTr:
            'Ödenmemiş borç taksitleri ile aktif düzenli gider ve abonelik kurallarında kayıtlı vade tarihlerine dayanır.',
        supportingEntityIds: entityIds,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 8a. Debt Balance Overview & Period Activity
  // ---------------------------------------------------------------------------

  void _detectDebtOverview({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required List<Debt> currDebts,
    required List<DebtPayment> allPayments,
    required List<Transaction> allCurrTxs,
    required DateTime periodStart,
    required DateTime periodEnd,
  }) {
    final openDebts = currDebts.where((d) => d.status != 'paid').toList();
    final periodDebtTxs = allCurrTxs
        .where(
          (t) =>
              (t.type == 'debt_repayment' || t.type == 'debt_collection') &&
              _inRange(t.date, periodStart, periodEnd),
        )
        .toList();

    if (openDebts.isEmpty && periodDebtTxs.isEmpty) return;

    final paidByDebt = <int, int>{};
    for (final p in allPayments) {
      if (p.currency != curr.code) continue;
      paidByDebt[p.debtId] = (paidByDebt[p.debtId] ?? 0) + p.amountMinor;
    }

    var owedByMeMinor = 0;
    var owedToMeMinor = 0;
    var overdueCount = 0;
    for (final d in openDebts) {
      final paid = paidByDebt[d.id] ?? 0;
      final remaining = math.max(0, d.principalMinor - paid);
      if (d.direction == 'owed_by_me') {
        owedByMeMinor += remaining;
      } else {
        owedToMeMinor += remaining;
      }
      if (d.status == 'overdue') overdueCount++;
    }

    var periodRepaidMinor = 0;
    var periodCollectedMinor = 0;
    for (final tx in periodDebtTxs) {
      if (tx.type == 'debt_repayment') {
        periodRepaidMinor += tx.amountMinor;
      } else if (tx.type == 'debt_collection') {
        periodCollectedMinor += tx.amountMinor;
      }
    }

    final debtIds = openDebts.map((d) => d.id).toList()..sort();
    final txIds = _sortedUniqueIds(periodDebtTxs);

    final owedByMeFmt = MoneyFormatter.format(owedByMeMinor, curr);
    final owedToMeFmt = MoneyFormatter.format(owedToMeMinor, curr);
    final repaidFmt = MoneyFormatter.format(periodRepaidMinor, curr);
    final collectedFmt = MoneyFormatter.format(periodCollectedMinor, curr);

    insights.add(
      FinancialInsight(
        id: 'debt_overview_${curr.code}_${periodStart.year}_${periodStart.month}',
        kind: 'debt_overview',
        severity: overdueCount > 0
            ? InsightSeverity.warning
            : InsightSeverity.info,
        currency: curr,
        titleAr: 'ملخص أرصدة الديون (${curr.code})',
        titleTr: 'Borç bakiye özeti (${curr.code})',
        summaryAr:
            'الديون عليك: $owedByMeFmt • الديون لك: $owedToMeFmt. حركة الشهر: سداد $repaidFmt، تحصيل $collectedFmt.',
        summaryTr:
            'Ödenecek borçlar: $owedByMeFmt • Alacaklar: $owedToMeFmt. Bu ay: $repaidFmt ödeme, $collectedFmt tahsilat.',
        calculationDetail:
            'openDebtCount=${openDebts.length}; overdueCount=$overdueCount; owedByMeRemainingMinor=$owedByMeMinor; owedToMeRemainingMinor=$owedToMeMinor; periodRepaidMinor=$periodRepaidMinor; periodCollectedMinor=$periodCollectedMinor',
        periodStart: periodStart,
        periodEnd: periodEnd,
        confidence: InsightConfidence.high,
        coverageNoteAr:
            'مبني على أصل الديون وسجل الدفعات المربوط (${openDebts.length} دين مفتوح). تُفصل حركة الديون عن الدخل والمصروفات العادية.',
        coverageNoteTr:
            'Borç anaparaları ve bağlı ödeme kayıtlarına dayanır (${openDebts.length} açık borç). Borç hareketleri olağan gelir/giderden ayrılır.',
        supportingTransactionIds: txIds,
        supportingEntityIds: debtIds,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 8b. Savings Goal Progress
  // ---------------------------------------------------------------------------

  void _detectSavingsProgress({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required List<SavingsGoal> currGoals,
    required List<SavingsContribution> allContribs,
    required DateTime periodStart,
    required DateTime periodEnd,
  }) {
    final trackedGoals = currGoals
        .where((g) => g.status == 'active' || g.status == 'completed')
        .toList();
    if (trackedGoals.isEmpty) return;

    final trackedIds = trackedGoals.map((g) => g.id).toSet();
    final savedByGoal = <int, int>{};
    var periodNetMinor = 0;

    for (final c in allContribs) {
      if (!trackedIds.contains(c.goalId)) continue;
      final signed = c.kind == 'withdrawal' ? -c.amountMinor : c.amountMinor;
      savedByGoal[c.goalId] = (savedByGoal[c.goalId] ?? 0) + signed;
      if (_inRange(c.contributionDate, periodStart, periodEnd)) {
        periodNetMinor += signed;
      }
    }

    var totalSavedMinor = 0;
    var totalTargetMinor = 0;
    var completedCount = 0;
    for (final g in trackedGoals) {
      totalSavedMinor += savedByGoal[g.id] ?? 0;
      totalTargetMinor += g.targetAmountMinor;
      if (g.status == 'completed') completedCount++;
    }

    final pct = totalTargetMinor > 0
        ? ((totalSavedMinor / totalTargetMinor) * 100.0).clamp(0.0, 100.0)
        : 0.0;
    final savedFmt = MoneyFormatter.format(totalSavedMinor, curr);
    final targetFmt = MoneyFormatter.format(totalTargetMinor, curr);
    final periodNetFmt = MoneyFormatter.format(
      periodNetMinor,
      curr,
      showSign: true,
    );
    final goalIds = trackedGoals.map((g) => g.id).toList()..sort();

    insights.add(
      FinancialInsight(
        id: 'savings_goal_progress_${curr.code}_${periodStart.year}_${periodStart.month}',
        kind: 'savings_goal_progress',
        severity: (completedCount > 0 || periodNetMinor > 0)
            ? InsightSeverity.positive
            : InsightSeverity.info,
        currency: curr,
        titleAr:
            'تقدم أهداف الادخار (${curr.code}): ${pct.toStringAsFixed(1)}%',
        titleTr:
            'Birikim hedefleri ilerlemesi (${curr.code}): %${pct.toStringAsFixed(1)}',
        summaryAr:
            'المدخر $savedFmt من أصل $targetFmt (${trackedGoals.length} هدف، $completedCount مكتمل). صافي مساهمات الشهر: $periodNetFmt.',
        summaryTr:
            'Toplam hedef $targetFmt içinde $savedFmt birikti (${trackedGoals.length} hedef, $completedCount tamamlandı). Aylık net katkı: $periodNetFmt.',
        calculationDetail:
            'goalCount=${trackedGoals.length}; completedCount=$completedCount; totalSavedMinor=$totalSavedMinor; totalTargetMinor=$totalTargetMinor; progressPct=${pct.toStringAsFixed(2)}%; periodNetContributionMinor=$periodNetMinor',
        periodStart: periodStart,
        periodEnd: periodEnd,
        confidence: InsightConfidence.high,
        coverageNoteAr:
            'مساهمات الادخار تُسجّل كتخصيصات افتراضية أو تحويلات داخلية ولا تُحتسب ضمن المصروفات.',
        coverageNoteTr:
            'Birikim katkıları sanal ayrım veya iç transfer olarak kaydedilir; harcama olarak sayılmaz.',
        supportingEntityIds: goalIds,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 9. Insufficient-History / Sparse-Data Qualification
  // ---------------------------------------------------------------------------

  void _detectSparseData({
    required List<FinancialInsight> insights,
    required CurrencyCode curr,
    required int currOrdinaryCount,
    required int prevOrdinaryCount,
    required DateTime periodStart,
    required DateTime periodEnd,
    required DateTime baselineStart,
    required DateTime baselineEnd,
  }) {
    final fewCurrent = currOrdinaryCount < 3;
    final missingBaseline = prevOrdinaryCount == 0;
    if (!fewCurrent && !missingBaseline) return;

    final reasonsAr = <String>[];
    final reasonsTr = <String>[];
    if (fewCurrent) {
      reasonsAr.add(
        'عدد المعاملات العادية هذا الشهر قليل ($currOrdinaryCount معاملات؛ يُفضل 3 على الأقل)',
      );
      reasonsTr.add(
        'bu ayki olağan işlem sayısı düşük ($currOrdinaryCount işlem; en az 3 önerilir)',
      );
    }
    if (missingBaseline) {
      reasonsAr.add('لا توجد بيانات للشهر السابق للمقارنة الشهرية');
      reasonsTr.add(
        'aylık karşılaştırma için önceki aya ait baz veri bulunmuyor',
      );
    }

    insights.add(
      FinancialInsight(
        id: 'insufficient_history_${curr.code}_${periodStart.year}_${periodStart.month}',
        kind: 'insufficient_history',
        severity: InsightSeverity.info,
        currency: curr,
        titleAr: 'بيانات غير كافية لبعض التحليلات (${curr.code})',
        titleTr: 'Bazı analizler için yetersiz veri (${curr.code})',
        summaryAr:
            'بعض المقارنات غير متاحة أو ذات موثوقية محدودة لأن ${reasonsAr.join('، و')}.',
        summaryTr:
            'Bazı karşılaştırmalar kullanılamıyor veya düşük güvenilirlikte; çünkü ${reasonsTr.join(' ve ')}.',
        calculationDetail:
            'currOrdinaryTxCount=$currOrdinaryCount; prevOrdinaryTxCount=$prevOrdinaryCount; period=${_isoDate(periodStart)}..${_isoDate(periodEnd)}; baseline=${_isoDate(baselineStart)}..${_isoDate(baselineEnd)}',
        periodStart: periodStart,
        periodEnd: periodEnd,
        baselineStart: baselineStart,
        baselineEnd: baselineEnd,
        confidence: InsightConfidence.insufficientData,
        coverageNoteAr:
            'ستتحسن دقة المؤشرات تلقائياً كلما أُضيفت معاملات أكثر عبر أشهر متتالية.',
        coverageNoteTr:
            'Ardışık aylarda daha fazla işlem kaydedildikçe öngörülerin güvenilirliği otomatik olarak artar.',
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  bool _inRange(DateTime date, DateTime start, DateTime end) {
    return !date.isBefore(start) && !date.isAfter(end);
  }

  int _sumAmounts(List<Transaction> txs) {
    var sum = 0;
    for (final tx in txs) {
      sum += tx.amountMinor;
    }
    return sum;
  }

  List<int> _sortedUniqueIds(List<Transaction> txs) {
    return txs.map((t) => t.id).toSet().toList()..sort();
  }

  int _compareTransactionsChronologically(Transaction a, Transaction b) {
    final cmp = a.date.compareTo(b.date);
    if (cmp != 0) return cmp;
    return a.id.compareTo(b.id);
  }

  InsightConfidence _pairConfidence(int currCount, int prevCount) {
    if (currCount >= 5 && prevCount >= 5) return InsightConfidence.high;
    if (currCount >= 3 && prevCount >= 3) return InsightConfidence.medium;
    return InsightConfidence.low;
  }

  double _median(List<int> sorted) {
    final n = sorted.length;
    if (n == 0) return 0.0;
    final mid = n ~/ 2;
    if (n.isOdd) return sorted[mid].toDouble();
    return (sorted[mid - 1] + sorted[mid]) / 2.0;
  }

  int _recurringToMonthlyMinor(
    int amountMinor,
    String frequency,
    int? customIntervalDays,
  ) {
    switch (frequency) {
      case 'weekly':
        return (amountMinor * 52 / 12).round();
      case 'biweekly':
        return (amountMinor * 26 / 12).round();
      case 'monthly':
        return amountMinor;
      case 'custom':
        final days = customIntervalDays ?? 30;
        if (days <= 0) return amountMinor;
        return (amountMinor * 30 / days).round();
      default:
        return amountMinor;
    }
  }

  int _subscriptionToMonthlyMinor(
    int amountMinor,
    String billingFrequency,
    int? customIntervalDays,
  ) {
    switch (billingFrequency) {
      case 'weekly':
        return (amountMinor * 52 / 12).round();
      case 'monthly':
        return amountMinor;
      case 'quarterly':
        return (amountMinor / 3).round();
      case 'semiannual':
        return (amountMinor / 6).round();
      case 'annual':
        return (amountMinor / 12).round();
      case 'custom':
        final days = customIntervalDays ?? 30;
        if (days <= 0) return amountMinor;
        return (amountMinor * 30 / days).round();
      default:
        return amountMinor;
    }
  }

  String _normalizeKey(String raw) {
    return raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  String _isoDate(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  int _severityRank(InsightSeverity s) {
    switch (s) {
      case InsightSeverity.alert:
        return 0;
      case InsightSeverity.warning:
        return 1;
      case InsightSeverity.positive:
        return 2;
      case InsightSeverity.info:
        return 3;
    }
  }

  int _currencyRank(CurrencyCode? c) {
    if (c == CurrencyCode.tryCurrency) return 0;
    if (c == CurrencyCode.usd) return 1;
    return 2;
  }
}
