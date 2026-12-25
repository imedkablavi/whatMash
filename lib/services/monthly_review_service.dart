import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../core/currency.dart';
import '../core/errors/app_exception.dart';
import '../data/database/app_database.dart';
import 'report_service.dart';

/// Budget utilization summary row inside a monthly financial review.
class BudgetReviewRow {
  const BudgetReviewRow({
    required this.budgetId,
    required this.name,
    this.categoryId,
    this.categoryNameAr,
    this.categoryNameTr,
    this.categoryCustomName,
    this.accountId,
    required this.currency,
    required this.limitMinor,
    required this.rolloverMinor,
    required this.effectiveLimitMinor,
    required this.spentMinor,
    required this.remainingMinor,
    required this.percentUsed,
    required this.isOverBudget,
  });

  final int budgetId;
  final String name;
  final int? categoryId;
  final String? categoryNameAr;
  final String? categoryNameTr;
  final String? categoryCustomName;
  final int? accountId;
  final CurrencyCode currency;
  final int limitMinor;
  final int rolloverMinor;
  final int effectiveLimitMinor;
  final int spentMinor;
  final int remainingMinor;
  final double percentUsed;
  final bool isOverBudget;

  String localizedCategoryName(String localeCode) {
    final custom = categoryCustomName?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    if (localeCode == 'tr') return categoryNameTr ?? categoryNameAr ?? '';
    return categoryNameAr ?? categoryNameTr ?? '';
  }

  Map<String, dynamic> toJson() => {
    'budgetId': budgetId,
    'name': name,
    'categoryId': categoryId,
    'categoryNameAr': categoryNameAr,
    'categoryNameTr': categoryNameTr,
    'categoryCustomName': categoryCustomName,
    'accountId': accountId,
    'currency': currency.code,
    'limitMinor': limitMinor,
    'rolloverMinor': rolloverMinor,
    'effectiveLimitMinor': effectiveLimitMinor,
    'spentMinor': spentMinor,
    'remainingMinor': remainingMinor,
    'percentUsed': percentUsed,
    'isOverBudget': isOverBudget,
  };

  factory BudgetReviewRow.fromJson(Map<String, dynamic> json) {
    return BudgetReviewRow(
      budgetId: (json['budgetId'] as num).toInt(),
      name: json['name'] as String? ?? '',
      categoryId: (json['categoryId'] as num?)?.toInt(),
      categoryNameAr: json['categoryNameAr'] as String?,
      categoryNameTr: json['categoryNameTr'] as String?,
      categoryCustomName: json['categoryCustomName'] as String?,
      accountId: (json['accountId'] as num?)?.toInt(),
      currency: CurrencyCode.fromCode(json['currency'] as String? ?? 'TRY'),
      limitMinor: (json['limitMinor'] as num?)?.toInt() ?? 0,
      rolloverMinor: (json['rolloverMinor'] as num?)?.toInt() ?? 0,
      effectiveLimitMinor: (json['effectiveLimitMinor'] as num?)?.toInt() ?? 0,
      spentMinor: (json['spentMinor'] as num?)?.toInt() ?? 0,
      remainingMinor: (json['remainingMinor'] as num?)?.toInt() ?? 0,
      percentUsed: (json['percentUsed'] as num?)?.toDouble() ?? 0.0,
      isOverBudget: json['isOverBudget'] as bool? ?? false,
    );
  }
}

/// Complete read-only monthly financial & task review payload.
///
/// Strictly keeps TRY and USD separated across every monetary total.
class MonthlyReviewData {
  const MonthlyReviewData({
    required this.year,
    required this.month,
    required this.generatedAt,
    required this.dataFingerprint,
    required this.isOutdated,
    required this.summary,
    required this.previousSummary,
    required this.incomeDelta,
    required this.expenseDelta,
    required this.subscriptionsPaid,
    required this.subscriptionsMonthlyCommitment,
    required this.activeSubscriptionsCount,
    required this.debtReport,
    required this.budgetRows,
    required this.savingsContributions,
    required this.savingsGoalsCount,
    required this.savingsCompletedCount,
    required this.categoryBreakdownsTry,
    required this.categoryBreakdownsUsd,
    required this.recurringIncomeCount,
    required this.recurringExpenseCount,
    required this.todoTotal,
    required this.todoCompleted,
    required this.todoOverdue,
  });

  final int year;
  final int month;
  final DateTime generatedAt;
  final String dataFingerprint;
  final bool isOutdated;
  final PeriodSummary summary;
  final PeriodSummary previousSummary;
  final CurrencyTotals incomeDelta;
  final CurrencyTotals expenseDelta;
  final CurrencyTotals subscriptionsPaid;
  final CurrencyTotals subscriptionsMonthlyCommitment;
  final int activeSubscriptionsCount;
  final DebtReport debtReport;
  final List<BudgetReviewRow> budgetRows;
  final CurrencyTotals savingsContributions;
  final int savingsGoalsCount;
  final int savingsCompletedCount;
  final List<GroupBreakdown> categoryBreakdownsTry;
  final List<GroupBreakdown> categoryBreakdownsUsd;
  final int recurringIncomeCount;
  final int recurringExpenseCount;
  final int todoTotal;
  final int todoCompleted;
  final int todoOverdue;

  MonthlyReviewData copyWith({bool? isOutdated, String? dataFingerprint}) {
    return MonthlyReviewData(
      year: year,
      month: month,
      generatedAt: generatedAt,
      dataFingerprint: dataFingerprint ?? this.dataFingerprint,
      isOutdated: isOutdated ?? this.isOutdated,
      summary: summary,
      previousSummary: previousSummary,
      incomeDelta: incomeDelta,
      expenseDelta: expenseDelta,
      subscriptionsPaid: subscriptionsPaid,
      subscriptionsMonthlyCommitment: subscriptionsMonthlyCommitment,
      activeSubscriptionsCount: activeSubscriptionsCount,
      debtReport: debtReport,
      budgetRows: budgetRows,
      savingsContributions: savingsContributions,
      savingsGoalsCount: savingsGoalsCount,
      savingsCompletedCount: savingsCompletedCount,
      categoryBreakdownsTry: categoryBreakdownsTry,
      categoryBreakdownsUsd: categoryBreakdownsUsd,
      recurringIncomeCount: recurringIncomeCount,
      recurringExpenseCount: recurringExpenseCount,
      todoTotal: todoTotal,
      todoCompleted: todoCompleted,
      todoOverdue: todoOverdue,
    );
  }

  Map<String, dynamic> toJson() => {
    'schemaVersion': 1,
    'year': year,
    'month': month,
    'generatedAt': generatedAt.toIso8601String(),
    'dataFingerprint': dataFingerprint,
    'isOutdated': isOutdated,
    'summary': _periodSummaryToJson(summary),
    'previousSummary': _periodSummaryToJson(previousSummary),
    'incomeDelta': _totalsToJson(incomeDelta),
    'expenseDelta': _totalsToJson(expenseDelta),
    'subscriptionsPaid': _totalsToJson(subscriptionsPaid),
    'subscriptionsMonthlyCommitment': _totalsToJson(
      subscriptionsMonthlyCommitment,
    ),
    'activeSubscriptionsCount': activeSubscriptionsCount,
    'debtReport': _debtReportToJson(debtReport),
    'budgetRows': budgetRows.map((b) => b.toJson()).toList(),
    'savingsContributions': _totalsToJson(savingsContributions),
    'savingsGoalsCount': savingsGoalsCount,
    'savingsCompletedCount': savingsCompletedCount,
    'categoryBreakdownsTry': categoryBreakdownsTry
        .map(_groupBreakdownToJson)
        .toList(),
    'categoryBreakdownsUsd': categoryBreakdownsUsd
        .map(_groupBreakdownToJson)
        .toList(),
    'recurringIncomeCount': recurringIncomeCount,
    'recurringExpenseCount': recurringExpenseCount,
    'todoTotal': todoTotal,
    'todoCompleted': todoCompleted,
    'todoOverdue': todoOverdue,
  };

  factory MonthlyReviewData.fromJson(Map<String, dynamic> json) {
    return MonthlyReviewData(
      year: (json['year'] as num).toInt(),
      month: (json['month'] as num).toInt(),
      generatedAt:
          DateTime.tryParse(json['generatedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      dataFingerprint: json['dataFingerprint'] as String? ?? '',
      isOutdated: json['isOutdated'] as bool? ?? false,
      summary: _periodSummaryFromJson(
        Map<String, dynamic>.from(json['summary'] as Map? ?? const {}),
      ),
      previousSummary: _periodSummaryFromJson(
        Map<String, dynamic>.from(json['previousSummary'] as Map? ?? const {}),
      ),
      incomeDelta: _totalsFromJson(json['incomeDelta'] as Map?),
      expenseDelta: _totalsFromJson(json['expenseDelta'] as Map?),
      subscriptionsPaid: _totalsFromJson(json['subscriptionsPaid'] as Map?),
      subscriptionsMonthlyCommitment: _totalsFromJson(
        json['subscriptionsMonthlyCommitment'] as Map?,
      ),
      activeSubscriptionsCount:
          (json['activeSubscriptionsCount'] as num?)?.toInt() ?? 0,
      debtReport: _debtReportFromJson(
        Map<String, dynamic>.from(json['debtReport'] as Map? ?? const {}),
      ),
      budgetRows: (json['budgetRows'] as List? ?? const [])
          .whereType<Map>()
          .map((m) => BudgetReviewRow.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      savingsContributions: _totalsFromJson(
        json['savingsContributions'] as Map?,
      ),
      savingsGoalsCount: (json['savingsGoalsCount'] as num?)?.toInt() ?? 0,
      savingsCompletedCount:
          (json['savingsCompletedCount'] as num?)?.toInt() ?? 0,
      categoryBreakdownsTry:
          (json['categoryBreakdownsTry'] as List? ?? const [])
              .whereType<Map>()
              .map(
                (m) => _groupBreakdownFromJson(
                  Map<String, dynamic>.from(m),
                  CurrencyCode.tryCurrency,
                ),
              )
              .toList(),
      categoryBreakdownsUsd:
          (json['categoryBreakdownsUsd'] as List? ?? const [])
              .whereType<Map>()
              .map(
                (m) => _groupBreakdownFromJson(
                  Map<String, dynamic>.from(m),
                  CurrencyCode.usd,
                ),
              )
              .toList(),
      recurringIncomeCount:
          (json['recurringIncomeCount'] as num?)?.toInt() ?? 0,
      recurringExpenseCount:
          (json['recurringExpenseCount'] as num?)?.toInt() ?? 0,
      todoTotal: (json['todoTotal'] as num?)?.toInt() ?? 0,
      todoCompleted: (json['todoCompleted'] as num?)?.toInt() ?? 0,
      todoOverdue: (json['todoOverdue'] as num?)?.toInt() ?? 0,
    );
  }

  static Map<String, int> _totalsToJson(CurrencyTotals totals) => {
    'tryMinor': totals.tryMinor,
    'usdMinor': totals.usdMinor,
  };

  static CurrencyTotals _totalsFromJson(Map<dynamic, dynamic>? json) {
    if (json == null) return const CurrencyTotals();
    return CurrencyTotals(
      tryMinor: (json['tryMinor'] as num?)?.toInt() ?? 0,
      usdMinor: (json['usdMinor'] as num?)?.toInt() ?? 0,
    );
  }

  static Map<String, dynamic> _periodSummaryToJson(PeriodSummary s) => {
    'start': s.start.toIso8601String(),
    'end': s.end.toIso8601String(),
    'income': _totalsToJson(s.income),
    'expense': _totalsToJson(s.expense),
    'net': _totalsToJson(s.net),
    'transactionCount': s.transactionCount,
    'transferCount': s.transferCount,
  };

  static PeriodSummary _periodSummaryFromJson(Map<String, dynamic> json) {
    return PeriodSummary(
      start:
          DateTime.tryParse(json['start'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      end:
          DateTime.tryParse(json['end'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      income: _totalsFromJson(json['income'] as Map?),
      expense: _totalsFromJson(json['expense'] as Map?),
      net: _totalsFromJson(json['net'] as Map?),
      transactionCount: (json['transactionCount'] as num?)?.toInt() ?? 0,
      transferCount: (json['transferCount'] as num?)?.toInt() ?? 0,
    );
  }

  static Map<String, dynamic> _debtReportToJson(DebtReport d) => {
    'totalPrincipalOwedByMe': _totalsToJson(d.totalPrincipalOwedByMe),
    'totalPrincipalOwedToMe': _totalsToJson(d.totalPrincipalOwedToMe),
    'outstandingOwedByMe': _totalsToJson(d.outstandingOwedByMe),
    'outstandingOwedToMe': _totalsToJson(d.outstandingOwedToMe),
    'periodRepayments': _totalsToJson(d.periodRepayments),
    'periodCollections': _totalsToJson(d.periodCollections),
    'activeDebtCount': d.activeDebtCount,
    'overdueDebtCount': d.overdueDebtCount,
    'paidDebtCount': d.paidDebtCount,
  };

  static DebtReport _debtReportFromJson(Map<String, dynamic> json) {
    return DebtReport(
      totalPrincipalOwedByMe: _totalsFromJson(
        json['totalPrincipalOwedByMe'] as Map?,
      ),
      totalPrincipalOwedToMe: _totalsFromJson(
        json['totalPrincipalOwedToMe'] as Map?,
      ),
      outstandingOwedByMe: _totalsFromJson(json['outstandingOwedByMe'] as Map?),
      outstandingOwedToMe: _totalsFromJson(json['outstandingOwedToMe'] as Map?),
      periodRepayments: _totalsFromJson(json['periodRepayments'] as Map?),
      periodCollections: _totalsFromJson(json['periodCollections'] as Map?),
      activeDebtCount: (json['activeDebtCount'] as num?)?.toInt() ?? 0,
      overdueDebtCount: (json['overdueDebtCount'] as num?)?.toInt() ?? 0,
      paidDebtCount: (json['paidDebtCount'] as num?)?.toInt() ?? 0,
    );
  }

  static Map<String, dynamic> _groupBreakdownToJson(GroupBreakdown g) {
    final c = g.category;
    return {
      'category': c == null
          ? null
          : {
              'id': c.id,
              'nameAr': c.nameAr,
              'nameTr': c.nameTr,
              'customName': c.customName,
              'kind': c.kind,
              'iconName': c.iconName,
              'colorHex': c.colorHex,
              'description': c.description,
              'monthlyBudgetMinor': c.monthlyBudgetMinor,
              'budgetCurrency': c.budgetCurrency,
              'sortOrder': c.sortOrder,
              'isArchived': c.isArchived,
              'isSystem': c.isSystem,
              'createdAt': c.createdAt.toIso8601String(),
              'updatedAt': c.updatedAt.toIso8601String(),
            },
      'currency': g.currency.code,
      'totalMinor': g.totalMinor,
      'share': g.share,
      'transactionCount': g.transactionCount,
    };
  }

  static GroupBreakdown _groupBreakdownFromJson(
    Map<String, dynamic> json,
    CurrencyCode fallbackCurrency,
  ) {
    final catMap = json['category'] as Map?;
    Category? category;
    if (catMap != null) {
      final cm = Map<String, dynamic>.from(catMap);
      final epoch = DateTime.fromMillisecondsSinceEpoch(0);
      category = Category(
        id: (cm['id'] as num).toInt(),
        nameAr: cm['nameAr'] as String? ?? '',
        nameTr: cm['nameTr'] as String? ?? '',
        customName: cm['customName'] as String?,
        kind: cm['kind'] as String? ?? 'expense',
        iconName: cm['iconName'] as String? ?? 'category',
        colorHex: cm['colorHex'] as String? ?? '#0F766E',
        description: cm['description'] as String?,
        monthlyBudgetMinor: (cm['monthlyBudgetMinor'] as num?)?.toInt(),
        budgetCurrency: cm['budgetCurrency'] as String? ?? 'TRY',
        sortOrder: (cm['sortOrder'] as num?)?.toInt() ?? 0,
        isArchived: cm['isArchived'] as bool? ?? false,
        isSystem: cm['isSystem'] as bool? ?? false,
        createdAt: DateTime.tryParse(cm['createdAt'] as String? ?? '') ?? epoch,
        updatedAt: DateTime.tryParse(cm['updatedAt'] as String? ?? '') ?? epoch,
      );
    }
    return GroupBreakdown(
      category: category,
      currency:
          CurrencyCode.tryParse(json['currency'] as String?) ??
          fallbackCurrency,
      totalMinor: (json['totalMinor'] as num?)?.toInt() ?? 0,
      share: (json['share'] as num?)?.toDouble() ?? 0.0,
      transactionCount: (json['transactionCount'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Strictly read-only monthly financial review generator with deterministic
/// staleness detection cached in `monthly_review_snapshots`.
///
/// This service never writes to any financial or task table; it only upserts
/// or updates the `isOutdated` flag in `monthly_review_snapshots`.
class MonthlyReviewService {
  MonthlyReviewService(this._db, {ReportService? reportService})
    : _reportService = reportService ?? ReportService(_db);

  final AppDatabase _db;
  final ReportService _reportService;

  void _validateYearMonth(int year, int month) {
    if (year < 2000 || year > 2100 || month < 1 || month > 12) {
      throw ValidationException(
        'Invalid review period: $year-$month.',
        code: 'invalid_review_period',
      );
    }
  }

  /// Computes a deterministic SHA-256 fingerprint across all 11 source tables
  /// that affect the monthly review: `transactions`, `transfers`,
  /// `transaction_allocations`, `debt_payments`, `debts`, `subscriptions`,
  /// `subscription_billing_periods`, `budgets`, `savings_goals`,
  /// `savings_contributions`, and `todo_tasks`.
  Future<String> computeDataFingerprint(int year, int month) async {
    _validateYearMonth(year, month);

    final buf = StringBuffer()
      ..writeln('v1|$year-${month.toString().padLeft(2, '0')}');

    // 1. transactions
    final txs = await (_db.select(
      _db.transactions,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
    var txSum = 0;
    var txMaxUpdated = 0;
    final txDigestBuf = StringBuffer();
    for (final t in txs) {
      txSum += t.amountMinor;
      final u = t.updatedAt.millisecondsSinceEpoch;
      if (u > txMaxUpdated) txMaxUpdated = u;
      txDigestBuf.writeln(
        '${t.id}:${t.type}:${t.accountId}:${t.categoryId}:${t.amountMinor}:${t.currency}:${t.date.millisecondsSinceEpoch}:$u',
      );
    }
    buf.writeln(
      'transactions|${txs.length}|$txSum|$txMaxUpdated|${_sha256Short(txDigestBuf.toString())}',
    );

    // 2. transfers
    final transfers = await (_db.select(
      _db.transfers,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
    var trSumSrc = 0;
    var trSumDst = 0;
    var trMaxUpdated = 0;
    final trDigestBuf = StringBuffer();
    for (final tr in transfers) {
      trSumSrc += tr.sourceAmountMinor;
      trSumDst += tr.destinationAmountMinor;
      final u = tr.updatedAt.millisecondsSinceEpoch;
      if (u > trMaxUpdated) trMaxUpdated = u;
      trDigestBuf.writeln(
        '${tr.id}:${tr.sourceAccountId}:${tr.destinationAccountId}:${tr.sourceAmountMinor}:${tr.sourceCurrency}:${tr.destinationAmountMinor}:${tr.destinationCurrency}:${tr.date.millisecondsSinceEpoch}:$u',
      );
    }
    buf.writeln(
      'transfers|${transfers.length}|$trSumSrc:$trSumDst|$trMaxUpdated|${_sha256Short(trDigestBuf.toString())}',
    );

    // 3. transaction_allocations
    final allocs = await (_db.select(
      _db.transactionAllocations,
    )..orderBy([(a) => OrderingTerm.asc(a.id)])).get();
    var allocSum = 0;
    var allocMaxUpdated = 0;
    final allocDigestBuf = StringBuffer();
    for (final a in allocs) {
      allocSum += a.amountMinor;
      final u = a.updatedAt.millisecondsSinceEpoch;
      if (u > allocMaxUpdated) allocMaxUpdated = u;
      allocDigestBuf.writeln(
        '${a.id}:${a.transactionId}:${a.categoryId}:${a.amountMinor}:${a.currency}:$u',
      );
    }
    buf.writeln(
      'transaction_allocations|${allocs.length}|$allocSum|$allocMaxUpdated|${_sha256Short(allocDigestBuf.toString())}',
    );

    // 4. debt_payments
    final debtPayments = await (_db.select(
      _db.debtPayments,
    )..orderBy([(d) => OrderingTerm.asc(d.id)])).get();
    var dpSum = 0;
    var dpMaxCreated = 0;
    final dpDigestBuf = StringBuffer();
    for (final dp in debtPayments) {
      dpSum += dp.amountMinor;
      final c = dp.createdAt.millisecondsSinceEpoch;
      if (c > dpMaxCreated) dpMaxCreated = c;
      dpDigestBuf.writeln(
        '${dp.id}:${dp.debtId}:${dp.amountMinor}:${dp.currency}:${dp.paymentDate.millisecondsSinceEpoch}:${dp.paymentKind}:$c',
      );
    }
    buf.writeln(
      'debt_payments|${debtPayments.length}|$dpSum|$dpMaxCreated|${_sha256Short(dpDigestBuf.toString())}',
    );

    // 5. debts
    final debts = await (_db.select(
      _db.debts,
    )..orderBy([(d) => OrderingTerm.asc(d.id)])).get();
    var debtSum = 0;
    var debtMaxUpdated = 0;
    final debtDigestBuf = StringBuffer();
    for (final d in debts) {
      debtSum += d.principalMinor;
      final u = d.updatedAt.millisecondsSinceEpoch;
      if (u > debtMaxUpdated) debtMaxUpdated = u;
      debtDigestBuf.writeln(
        '${d.id}:${d.principalMinor}:${d.currency}:${d.direction}:${d.status}:$u',
      );
    }
    buf.writeln(
      'debts|${debts.length}|$debtSum|$debtMaxUpdated|${_sha256Short(debtDigestBuf.toString())}',
    );

    // 6. subscriptions
    final subs = await (_db.select(
      _db.subscriptions,
    )..orderBy([(s) => OrderingTerm.asc(s.id)])).get();
    var subSum = 0;
    var subMaxUpdated = 0;
    final subDigestBuf = StringBuffer();
    for (final s in subs) {
      subSum += s.amountMinor;
      final u = s.updatedAt.millisecondsSinceEpoch;
      if (u > subMaxUpdated) subMaxUpdated = u;
      subDigestBuf.writeln(
        '${s.id}:${s.amountMinor}:${s.currency}:${s.billingFrequency}:${s.customIntervalDays}:${s.status}:$u',
      );
    }
    buf.writeln(
      'subscriptions|${subs.length}|$subSum|$subMaxUpdated|${_sha256Short(subDigestBuf.toString())}',
    );

    // 7. subscription_billing_periods
    final subPeriods = await (_db.select(
      _db.subscriptionBillingPeriods,
    )..orderBy([(p) => OrderingTerm.asc(p.id)])).get();
    var spSum = 0;
    var spMaxCreated = 0;
    final spDigestBuf = StringBuffer();
    for (final sp in subPeriods) {
      spSum += sp.amountMinor;
      final c = sp.createdAt.millisecondsSinceEpoch;
      if (c > spMaxCreated) spMaxCreated = c;
      spDigestBuf.writeln(
        '${sp.id}:${sp.subscriptionId}:${sp.amountMinor}:${sp.currency}:${sp.status}:${sp.dueDate.millisecondsSinceEpoch}:${sp.paidAt?.millisecondsSinceEpoch}:$c',
      );
    }
    buf.writeln(
      'subscription_billing_periods|${subPeriods.length}|$spSum|$spMaxCreated|${_sha256Short(spDigestBuf.toString())}',
    );

    // 8. budgets
    final budgets = await (_db.select(
      _db.budgets,
    )..orderBy([(b) => OrderingTerm.asc(b.id)])).get();
    var budgetSum = 0;
    var budgetMaxUpdated = 0;
    final budgetDigestBuf = StringBuffer();
    for (final b in budgets) {
      budgetSum += b.limitMinor;
      final u = b.updatedAt.millisecondsSinceEpoch;
      if (u > budgetMaxUpdated) budgetMaxUpdated = u;
      budgetDigestBuf.writeln(
        '${b.id}:${b.categoryId}:${b.accountId}:${b.currency}:${b.limitMinor}:${b.rolloverEnabled}:${b.isActive}:$u',
      );
    }
    buf.writeln(
      'budgets|${budgets.length}|$budgetSum|$budgetMaxUpdated|${_sha256Short(budgetDigestBuf.toString())}',
    );

    // 9. savings_goals
    final goals = await (_db.select(
      _db.savingsGoals,
    )..orderBy([(g) => OrderingTerm.asc(g.id)])).get();
    var goalSum = 0;
    var goalMaxUpdated = 0;
    final goalDigestBuf = StringBuffer();
    for (final g in goals) {
      goalSum += g.targetAmountMinor;
      final u = g.updatedAt.millisecondsSinceEpoch;
      if (u > goalMaxUpdated) goalMaxUpdated = u;
      goalDigestBuf.writeln(
        '${g.id}:${g.targetAmountMinor}:${g.currency}:${g.status}:$u',
      );
    }
    buf.writeln(
      'savings_goals|${goals.length}|$goalSum|$goalMaxUpdated|${_sha256Short(goalDigestBuf.toString())}',
    );

    // 10. savings_contributions
    final contribs = await (_db.select(
      _db.savingsContributions,
    )..orderBy([(c) => OrderingTerm.asc(c.id)])).get();
    var contribSum = 0;
    var contribMaxCreated = 0;
    final contribDigestBuf = StringBuffer();
    for (final c in contribs) {
      contribSum += c.amountMinor;
      final ts = c.createdAt.millisecondsSinceEpoch;
      if (ts > contribMaxCreated) contribMaxCreated = ts;
      contribDigestBuf.writeln(
        '${c.id}:${c.goalId}:${c.kind}:${c.amountMinor}:${c.currency}:${c.contributionDate.millisecondsSinceEpoch}:$ts',
      );
    }
    buf.writeln(
      'savings_contributions|${contribs.length}|$contribSum|$contribMaxCreated|${_sha256Short(contribDigestBuf.toString())}',
    );

    // 11. todo_tasks
    final todos = await (_db.select(
      _db.todoTasks,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
    var todoCompletedSum = 0;
    var todoMaxUpdated = 0;
    final todoDigestBuf = StringBuffer();
    for (final t in todos) {
      if (t.status == 'completed') todoCompletedSum++;
      final u = t.updatedAt.millisecondsSinceEpoch;
      if (u > todoMaxUpdated) todoMaxUpdated = u;
      todoDigestBuf.writeln(
        '${t.id}:${t.status}:${t.dueDate?.millisecondsSinceEpoch}:${t.completedAt?.millisecondsSinceEpoch}:$u',
      );
    }
    buf.writeln(
      'todo_tasks|${todos.length}|$todoCompletedSum|$todoMaxUpdated|${_sha256Short(todoDigestBuf.toString())}',
    );

    return sha256.convert(utf8.encode(buf.toString())).toString().toLowerCase();
  }

  /// Generates a fresh monthly financial review for [year]/[month].
  ///
  /// Strictly read-only across all financial tables. When [saveSnapshot] is
  /// `true`, upserts the cached snapshot into `monthly_review_snapshots` with
  /// `isOutdated = false`.
  Future<MonthlyReviewData> generateReview(
    int year,
    int month, {
    bool saveSnapshot = true,
  }) async {
    _validateYearMonth(year, month);

    final start = DateTime(year, month, 1);
    final end = DateTime(year, month + 1, 0, 23, 59, 59, 999);
    final prevMonthDate = DateTime(year, month - 1, 1);

    final summary = await _reportService.getMonthlySummary(year, month);
    final previousSummary = await _reportService.getMonthlySummary(
      prevMonthDate.year,
      prevMonthDate.month,
    );
    final debtReport = await _reportService.getDebtReport(
      start: start,
      end: end,
    );

    final incomeDelta = CurrencyTotals(
      tryMinor: summary.income.tryMinor - previousSummary.income.tryMinor,
      usdMinor: summary.income.usdMinor - previousSummary.income.usdMinor,
    );
    final expenseDelta = CurrencyTotals(
      tryMinor: summary.expense.tryMinor - previousSummary.expense.tryMinor,
      usdMinor: summary.expense.usdMinor - previousSummary.expense.usdMinor,
    );

    // Load data for split-aware breakdowns, budgets, subscriptions, savings,
    // recurring rules, and todo summary.
    final allCategories = await _db.select(_db.categories).get();
    final categoryMap = {for (final c in allCategories) c.id: c};

    final monthExpenseTxs =
        await (_db.select(_db.transactions)..where(
              (t) =>
                  t.type.equals('expense') &
                  t.date.isBiggerOrEqualValue(start) &
                  t.date.isSmallerOrEqualValue(end),
            ))
            .get();
    final allAllocations = await _db.select(_db.transactionAllocations).get();
    final allocationsByTx = <int, List<TransactionAllocation>>{};
    for (final a in allAllocations) {
      allocationsByTx.putIfAbsent(a.transactionId, () => []).add(a);
    }

    // Split-aware category breakdowns per currency.
    final categoryBreakdownsTry = _buildSplitAwareBreakdowns(
      txs: monthExpenseTxs,
      allocationsByTx: allocationsByTx,
      categoryMap: categoryMap,
      currency: CurrencyCode.tryCurrency,
    );
    final categoryBreakdownsUsd = _buildSplitAwareBreakdowns(
      txs: monthExpenseTxs,
      allocationsByTx: allocationsByTx,
      categoryMap: categoryMap,
      currency: CurrencyCode.usd,
    );

    // Budgets (split-aware spending).
    final activeBudgets =
        await (_db.select(_db.budgets)
              ..where((b) => b.isActive.equals(true))
              ..orderBy([(b) => OrderingTerm.asc(b.id)]))
            .get();
    final budgetPeriods = await (_db.select(
      _db.budgetPeriods,
    )..where((bp) => bp.year.equals(year) & bp.month.equals(month))).get();
    final periodByBudget = {for (final bp in budgetPeriods) bp.budgetId: bp};

    final budgetRows = <BudgetReviewRow>[];
    for (final b in activeBudgets) {
      final curr = CurrencyCode.fromCode(b.currency);
      final bp = periodByBudget[b.id];
      final rolloverMinor = bp?.rolloverMinor ?? 0;
      final effectiveLimitMinor =
          bp?.effectiveLimitMinor ?? (b.limitMinor + rolloverMinor);
      final spentMinor = _computeSplitAwareBudgetSpent(
        budget: b,
        txs: monthExpenseTxs,
        allocationsByTx: allocationsByTx,
      );
      final remainingMinor = effectiveLimitMinor - spentMinor;
      final percentUsed = effectiveLimitMinor > 0
          ? (spentMinor / effectiveLimitMinor) * 100.0
          : (spentMinor > 0 ? 100.0 : 0.0);
      final cat = b.categoryId != null ? categoryMap[b.categoryId!] : null;

      budgetRows.add(
        BudgetReviewRow(
          budgetId: b.id,
          name: b.name,
          categoryId: b.categoryId,
          categoryNameAr: cat?.nameAr,
          categoryNameTr: cat?.nameTr,
          categoryCustomName: cat?.customName,
          accountId: b.accountId,
          currency: curr,
          limitMinor: b.limitMinor,
          rolloverMinor: rolloverMinor,
          effectiveLimitMinor: effectiveLimitMinor,
          spentMinor: spentMinor,
          remainingMinor: remainingMinor,
          percentUsed: percentUsed,
          isOverBudget: spentMinor > effectiveLimitMinor,
        ),
      );
    }

    // Subscriptions.
    final subs = await _db.select(_db.subscriptions).get();
    var activeSubscriptionsCount = 0;
    var subscriptionsMonthlyCommitment = const CurrencyTotals();
    for (final s in subs) {
      if (s.status != 'active') continue;
      activeSubscriptionsCount++;
      final curr = CurrencyCode.fromCode(s.currency);
      subscriptionsMonthlyCommitment = subscriptionsMonthlyCommitment.add(
        curr,
        _monthlyEquivalentMinor(
          s.amountMinor,
          s.billingFrequency,
          s.customIntervalDays,
        ),
      );
    }

    final subPeriods = await _db.select(_db.subscriptionBillingPeriods).get();
    var subscriptionsPaid = const CurrencyTotals();
    for (final sp in subPeriods) {
      if (sp.status != 'paid' && sp.status != 'auto_posted') continue;
      final refDate = sp.paidAt ?? sp.dueDate;
      if (!refDate.isBefore(start) && !refDate.isAfter(end)) {
        final curr = CurrencyCode.fromCode(sp.currency);
        subscriptionsPaid = subscriptionsPaid.add(curr, sp.amountMinor);
      }
    }

    // Savings goals & period contributions.
    final savingsGoals = await _db.select(_db.savingsGoals).get();
    final savingsGoalsCount = savingsGoals.length;
    final savingsCompletedCount = savingsGoals
        .where((g) => g.status == 'completed')
        .length;

    final contribs =
        await (_db.select(_db.savingsContributions)..where(
              (c) =>
                  c.contributionDate.isBiggerOrEqualValue(start) &
                  c.contributionDate.isSmallerOrEqualValue(end),
            ))
            .get();
    var savingsContributions = const CurrencyTotals();
    for (final c in contribs) {
      final curr = CurrencyCode.fromCode(c.currency);
      final delta = c.kind == 'withdrawal' ? -c.amountMinor : c.amountMinor;
      savingsContributions = savingsContributions.add(curr, delta);
    }

    // Recurring rules.
    final recIncome = await (_db.select(
      _db.recurringIncomeRules,
    )..where((r) => r.status.equals('active'))).get();
    final recExpense = await (_db.select(
      _db.recurringExpenseRules,
    )..where((r) => r.status.equals('active'))).get();

    // Todo summary.
    final todos = await _db.select(_db.todoTasks).get();
    final now = DateTime.now();
    final overdueRef = end.isBefore(now) ? end : now;
    final todoTotal = todos.length;
    var todoCompleted = 0;
    var todoOverdue = 0;
    for (final t in todos) {
      if (t.status == 'completed') {
        todoCompleted++;
      } else if (t.status != 'cancelled' &&
          t.dueDate != null &&
          t.dueDate!.isBefore(overdueRef)) {
        todoOverdue++;
      }
    }

    final fingerprint = await computeDataFingerprint(year, month);
    final review = MonthlyReviewData(
      year: year,
      month: month,
      generatedAt: now,
      dataFingerprint: fingerprint,
      isOutdated: false,
      summary: summary,
      previousSummary: previousSummary,
      incomeDelta: incomeDelta,
      expenseDelta: expenseDelta,
      subscriptionsPaid: subscriptionsPaid,
      subscriptionsMonthlyCommitment: subscriptionsMonthlyCommitment,
      activeSubscriptionsCount: activeSubscriptionsCount,
      debtReport: debtReport,
      budgetRows: budgetRows,
      savingsContributions: savingsContributions,
      savingsGoalsCount: savingsGoalsCount,
      savingsCompletedCount: savingsCompletedCount,
      categoryBreakdownsTry: categoryBreakdownsTry,
      categoryBreakdownsUsd: categoryBreakdownsUsd,
      recurringIncomeCount: recIncome.length,
      recurringExpenseCount: recExpense.length,
      todoTotal: todoTotal,
      todoCompleted: todoCompleted,
      todoOverdue: todoOverdue,
    );

    if (saveSnapshot) {
      final payload = jsonEncode(review.toJson());
      final existing =
          await (_db.select(_db.monthlyReviewSnapshots)
                ..where((s) => s.year.equals(year) & s.month.equals(month)))
              .getSingleOrNull();
      if (existing == null) {
        await _db
            .into(_db.monthlyReviewSnapshots)
            .insert(
              MonthlyReviewSnapshotsCompanion.insert(
                year: year,
                month: month,
                payloadJson: payload,
                dataFingerprint: fingerprint,
                isOutdated: const Value(false),
                generatedAt: Value(now),
              ),
            );
      } else {
        await (_db.update(
          _db.monthlyReviewSnapshots,
        )..where((s) => s.id.equals(existing.id))).write(
          MonthlyReviewSnapshotsCompanion(
            payloadJson: Value(payload),
            dataFingerprint: Value(fingerprint),
            isOutdated: const Value(false),
            generatedAt: Value(now),
          ),
        );
      }
    }

    return review;
  }

  /// Loads a cached snapshot for [year]/[month], verifies its stored
  /// `dataFingerprint` against live database state, updates `isOutdated` in
  /// `monthly_review_snapshots` when changed, and returns the decoded review.
  Future<MonthlyReviewData?> getStoredSnapshot(int year, int month) async {
    _validateYearMonth(year, month);

    final row =
        await (_db.select(_db.monthlyReviewSnapshots)
              ..where((s) => s.year.equals(year) & s.month.equals(month)))
            .getSingleOrNull();
    if (row == null) return null;

    final liveFingerprint = await computeDataFingerprint(year, month);
    final isOutdated = row.dataFingerprint != liveFingerprint;

    if (row.isOutdated != isOutdated) {
      await (_db.update(
        _db.monthlyReviewSnapshots,
      )..where((s) => s.id.equals(row.id))).write(
        MonthlyReviewSnapshotsCompanion(isOutdated: Value(isOutdated)),
      );
    }

    final decoded = jsonDecode(row.payloadJson) as Map<String, dynamic>;
    return MonthlyReviewData.fromJson(
      decoded,
    ).copyWith(isOutdated: isOutdated, dataFingerprint: row.dataFingerprint);
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  List<GroupBreakdown> _buildSplitAwareBreakdowns({
    required List<Transaction> txs,
    required Map<int, List<TransactionAllocation>> allocationsByTx,
    required Map<int, Category> categoryMap,
    required CurrencyCode currency,
  }) {
    final totalsByCat = <int?, int>{};
    final txSetsByCat = <int?, Set<int>>{};
    var grandTotal = 0;

    for (final tx in txs) {
      if (tx.currency != currency.code) continue;
      final allocs = allocationsByTx[tx.id];
      if (allocs != null && allocs.isNotEmpty) {
        for (final a in allocs) {
          if (a.currency != currency.code) continue;
          totalsByCat.update(
            a.categoryId,
            (v) => v + a.amountMinor,
            ifAbsent: () => a.amountMinor,
          );
          txSetsByCat.putIfAbsent(a.categoryId, () => <int>{}).add(tx.id);
          grandTotal += a.amountMinor;
        }
      } else {
        totalsByCat.update(
          tx.categoryId,
          (v) => v + tx.amountMinor,
          ifAbsent: () => tx.amountMinor,
        );
        txSetsByCat.putIfAbsent(tx.categoryId, () => <int>{}).add(tx.id);
        grandTotal += tx.amountMinor;
      }
    }

    return totalsByCat.entries.map((entry) {
      final total = entry.value;
      final share = grandTotal > 0 ? total / grandTotal : 0.0;
      return GroupBreakdown(
        category: entry.key != null ? categoryMap[entry.key!] : null,
        currency: currency,
        totalMinor: total,
        share: share,
        transactionCount: txSetsByCat[entry.key]?.length ?? 0,
      );
    }).toList()..sort((a, b) => b.totalMinor.compareTo(a.totalMinor));
  }

  int _computeSplitAwareBudgetSpent({
    required Budget budget,
    required List<Transaction> txs,
    required Map<int, List<TransactionAllocation>> allocationsByTx,
  }) {
    var spent = 0;
    for (final tx in txs) {
      if (tx.currency != budget.currency) continue;
      if (budget.accountId != null && tx.accountId != budget.accountId) {
        continue;
      }

      final allocs = allocationsByTx[tx.id];
      if (allocs != null && allocs.isNotEmpty) {
        for (final a in allocs) {
          if (a.currency != budget.currency) continue;
          if (budget.categoryId == null || a.categoryId == budget.categoryId) {
            spent += a.amountMinor;
          }
        }
      } else {
        if (budget.categoryId == null || tx.categoryId == budget.categoryId) {
          spent += tx.amountMinor;
        }
      }
    }
    return spent;
  }

  int _monthlyEquivalentMinor(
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
        if (customIntervalDays != null && customIntervalDays > 0) {
          return (amountMinor * 30.4375 / customIntervalDays).round();
        }
        return amountMinor;
      default:
        return amountMinor;
    }
  }

  String _sha256Short(String input) {
    return sha256.convert(utf8.encode(input)).toString().substring(0, 16);
  }
}
