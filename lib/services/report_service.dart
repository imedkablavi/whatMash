import '../core/currency.dart';
import '../data/database/app_database.dart';
import '../data/repositories/split_transaction_repository.dart';
import '../data/repositories/transaction_repository.dart';
import 'balance_service.dart';

class PeriodSummary {
  const PeriodSummary({
    required this.start,
    required this.end,
    required this.income,
    required this.expense,
    required this.net,
    required this.transactionCount,
    required this.transferCount,
  });

  final DateTime start;
  final DateTime end;
  final CurrencyTotals income;
  final CurrencyTotals expense;
  final CurrencyTotals net;
  final int transactionCount;
  final int transferCount;
}

class AccountBreakdown {
  const AccountBreakdown({
    required this.account,
    required this.bank,
    required this.currency,
    required this.incomeMinor,
    required this.expenseMinor,
    required this.netMinor,
    required this.currentBalanceMinor,
  });

  final Account account;
  final Bank bank;
  final CurrencyCode currency;
  final int incomeMinor;
  final int expenseMinor;
  final int netMinor;
  final int currentBalanceMinor;
}

class GroupBreakdown {
  const GroupBreakdown({
    required this.category,
    required this.currency,
    required this.totalMinor,
    required this.share,
    required this.transactionCount,
  });

  final Category? category;
  final CurrencyCode currency;
  final int totalMinor;
  final double share;
  final int transactionCount;
}

class MonthlyTrendPoint {
  const MonthlyTrendPoint({
    required this.year,
    required this.month,
    required this.currency,
    required this.incomeMinor,
    required this.expenseMinor,
  });

  final int year;
  final int month;
  final CurrencyCode currency;
  final int incomeMinor;
  final int expenseMinor;

  int get netMinor => incomeMinor - expenseMinor;
}

class DebtReport {
  const DebtReport({
    required this.totalPrincipalOwedByMe,
    required this.totalPrincipalOwedToMe,
    required this.outstandingOwedByMe,
    required this.outstandingOwedToMe,
    required this.periodRepayments,
    required this.periodCollections,
    required this.activeDebtCount,
    required this.overdueDebtCount,
    required this.paidDebtCount,
  });

  final CurrencyTotals totalPrincipalOwedByMe;
  final CurrencyTotals totalPrincipalOwedToMe;
  final CurrencyTotals outstandingOwedByMe;
  final CurrencyTotals outstandingOwedToMe;
  final CurrencyTotals periodRepayments;
  final CurrencyTotals periodCollections;
  final int activeDebtCount;
  final int overdueDebtCount;
  final int paidDebtCount;
}

/// Pure DB-backed financial analytics service.
///
/// Strictly separates TRY and USD totals and excludes transfers, debt repayments,
/// and debt collections from ordinary income/expense totals.
class ReportService {
  ReportService(this._db, {BalanceService? balanceService})
    : _txRepo = TransactionRepository(_db),
      _splitRepo = SplitTransactionRepository(_db),
      _balanceService = balanceService ?? BalanceService(_db);

  final AppDatabase _db;
  final TransactionRepository _txRepo;
  final SplitTransactionRepository _splitRepo;
  final BalanceService _balanceService;

  Future<PeriodSummary> getPeriodSummary({
    required DateTime start,
    required DateTime end,
    TransactionFilter? filter,
  }) async {
    final effectiveFilter = TransactionFilter(
      startDate: start,
      endDate: end,
      bankId: filter?.bankId,
      accountId: filter?.accountId,
      currency: filter?.currency,
      categoryId: filter?.categoryId,
      searchQuery: filter?.searchQuery,
      includeVoided: false,
    );

    final txs = await _txRepo.getTransactions(filter: effectiveFilter);
    final transfers = await _txRepo.getTransfers(filter: effectiveFilter);

    var income = const CurrencyTotals();
    var expense = const CurrencyTotals();
    var ordinaryTxCount = 0;

    for (final tx in txs) {
      if (tx.isVoided) continue;
      final curr = CurrencyCode.fromCode(tx.currency);
      if (tx.type == 'income') {
        income = income.add(curr, tx.amountMinor);
        ordinaryTxCount++;
      } else if (tx.type == 'expense') {
        expense = expense.add(curr, tx.amountMinor);
        ordinaryTxCount++;
      }
    }

    final net = CurrencyTotals(
      tryMinor: income.tryMinor - expense.tryMinor,
      usdMinor: income.usdMinor - expense.usdMinor,
    );

    return PeriodSummary(
      start: start,
      end: end,
      income: income,
      expense: expense,
      net: net,
      transactionCount: ordinaryTxCount,
      transferCount: transfers.length,
    );
  }

  Future<PeriodSummary> getDailySummary(
    DateTime day, {
    TransactionFilter? filter,
  }) {
    final start = DateTime(day.year, day.month, day.day);
    final end = DateTime(day.year, day.month, day.day, 23, 59, 59, 999);
    return getPeriodSummary(start: start, end: end, filter: filter);
  }

  Future<PeriodSummary> getWeeklySummary(
    DateTime anyDayInWeek, {
    TransactionFilter? filter,
  }) {
    // ISO week starts on Monday (weekday == 1).
    final monday = DateTime(
      anyDayInWeek.year,
      anyDayInWeek.month,
      anyDayInWeek.day,
    ).subtract(Duration(days: anyDayInWeek.weekday - 1));
    final sundayEnd = DateTime(
      monday.year,
      monday.month,
      monday.day + 6,
      23,
      59,
      59,
      999,
    );
    return getPeriodSummary(start: monday, end: sundayEnd, filter: filter);
  }

  Future<PeriodSummary> getMonthlySummary(
    int year,
    int month, {
    TransactionFilter? filter,
  }) {
    final start = DateTime(year, month, 1);
    final end = DateTime(year, month + 1, 0, 23, 59, 59, 999);
    return getPeriodSummary(start: start, end: end, filter: filter);
  }

  Future<PeriodSummary> getYearlySummary(
    int year, {
    TransactionFilter? filter,
  }) {
    final start = DateTime(year, 1, 1);
    final end = DateTime(year, 12, 31, 23, 59, 59, 999);
    return getPeriodSummary(start: start, end: end, filter: filter);
  }

  Future<List<AccountBreakdown>> getAccountBreakdowns({
    DateTime? start,
    DateTime? end,
    int? bankId,
    CurrencyCode? currency,
    bool activeOnly = false,
  }) async {
    final snapshots = await _balanceService.computeAllSnapshots(
      activeOnly: activeOnly,
    );
    final allTxs = await _db.select(_db.transactions).get();

    final periodIncome = <int, int>{};
    final periodExpense = <int, int>{};

    for (final tx in allTxs) {
      if (tx.isVoided) continue;

      final inPeriod =
          (start == null || !tx.date.isBefore(start)) &&
          (end == null || !tx.date.isAfter(end));
      if (!inPeriod) continue;

      if (tx.type == 'income') {
        periodIncome.update(
          tx.accountId,
          (v) => v + tx.amountMinor,
          ifAbsent: () => tx.amountMinor,
        );
      } else if (tx.type == 'expense') {
        periodExpense.update(
          tx.accountId,
          (v) => v + tx.amountMinor,
          ifAbsent: () => tx.amountMinor,
        );
      }
    }

    final breakdowns = <AccountBreakdown>[];
    for (final snapshot in snapshots) {
      if (bankId != null && snapshot.bank.id != bankId) continue;
      final curr = snapshot.currency;
      if (currency != null && curr != currency) continue;

      final inc = periodIncome[snapshot.account.id] ?? 0;
      final exp = periodExpense[snapshot.account.id] ?? 0;

      breakdowns.add(
        AccountBreakdown(
          account: snapshot.account,
          bank: snapshot.bank,
          currency: curr,
          incomeMinor: inc,
          expenseMinor: exp,
          netMinor: inc - exp,
          currentBalanceMinor: snapshot.currentBalanceMinor,
        ),
      );
    }

    breakdowns.sort((a, b) {
      final bankCmp = a.bank.name.toLowerCase().compareTo(
        b.bank.name.toLowerCase(),
      );
      if (bankCmp != 0) return bankCmp;
      return a.account.name.toLowerCase().compareTo(
        b.account.name.toLowerCase(),
      );
    });

    return breakdowns;
  }

  Future<List<GroupBreakdown>> getGroupBreakdowns({
    required DateTime start,
    required DateTime end,
    required CurrencyCode currency,
    String kind = 'expense',
    int? bankId,
    int? accountId,
  }) async {
    final txs = await _txRepo.getTransactions(
      filter: TransactionFilter(
        startDate: start,
        endDate: end,
        bankId: bankId,
        accountId: accountId,
        currency: currency,
        type: kind,
        includeVoided: false,
      ),
    );

    final categories = await _db.select(_db.categories).get();
    final categoryMap = {for (final c in categories) c.id: c};
    final allocationsByTx = await _splitRepo.getAllocationsByTransactionIds(
      txs.map((t) => t.id),
    );

    final totalsByCat = <int?, int>{};
    final countsByCat = <int?, int>{};
    var grandTotal = 0;

    for (final tx in txs) {
      if (tx.isVoided) continue;
      final allocations = allocationsByTx[tx.id];
      if (allocations != null && allocations.isNotEmpty) {
        for (final alloc in allocations) {
          totalsByCat.update(
            alloc.categoryId,
            (v) => v + alloc.amountMinor,
            ifAbsent: () => alloc.amountMinor,
          );
          countsByCat.update(alloc.categoryId, (v) => v + 1, ifAbsent: () => 1);
          grandTotal += alloc.amountMinor;
        }
      } else {
        totalsByCat.update(
          tx.categoryId,
          (v) => v + tx.amountMinor,
          ifAbsent: () => tx.amountMinor,
        );
        countsByCat.update(tx.categoryId, (v) => v + 1, ifAbsent: () => 1);
        grandTotal += tx.amountMinor;
      }
    }

    final result = totalsByCat.entries.map((entry) {
      final total = entry.value;
      final share = grandTotal > 0 ? total / grandTotal : 0.0;
      return GroupBreakdown(
        category: entry.key != null ? categoryMap[entry.key!] : null,
        currency: currency,
        totalMinor: total,
        share: share,
        transactionCount: countsByCat[entry.key] ?? 0,
      );
    }).toList()..sort((a, b) => b.totalMinor.compareTo(a.totalMinor));

    return result;
  }

  Future<List<MonthlyTrendPoint>> getMonthlyTrend({
    int months = 6,
    CurrencyCode currency = CurrencyCode.tryCurrency,
    DateTime? anchor,
  }) async {
    if (months <= 0) return const [];
    final ref = anchor ?? DateTime.now();

    final earliestMonthStart = DateTime(ref.year, ref.month - (months - 1), 1);
    final latestMonthEnd = DateTime(
      ref.year,
      ref.month + 1,
      0,
      23,
      59,
      59,
      999,
    );

    final txs = await _txRepo.getTransactions(
      filter: TransactionFilter(
        startDate: earliestMonthStart,
        endDate: latestMonthEnd,
        currency: currency,
        includeVoided: false,
      ),
    );

    final incomeByMonth = <(int, int), int>{};
    final expenseByMonth = <(int, int), int>{};

    for (final tx in txs) {
      if (tx.isVoided) continue;
      final key = (tx.date.year, tx.date.month);
      if (tx.type == 'income') {
        incomeByMonth.update(
          key,
          (v) => v + tx.amountMinor,
          ifAbsent: () => tx.amountMinor,
        );
      } else if (tx.type == 'expense') {
        expenseByMonth.update(
          key,
          (v) => v + tx.amountMinor,
          ifAbsent: () => tx.amountMinor,
        );
      }
    }

    final points = <MonthlyTrendPoint>[];
    for (var i = months - 1; i >= 0; i--) {
      final dt = DateTime(ref.year, ref.month - i, 1);
      final key = (dt.year, dt.month);
      points.add(
        MonthlyTrendPoint(
          year: dt.year,
          month: dt.month,
          currency: currency,
          incomeMinor: incomeByMonth[key] ?? 0,
          expenseMinor: expenseByMonth[key] ?? 0,
        ),
      );
    }
    return points;
  }

  Future<DebtReport> getDebtReport({
    DateTime? start,
    DateTime? end,
    CurrencyCode? currency,
  }) async {
    final debts = await _db.select(_db.debts).get();
    final payments = await _db.select(_db.debtPayments).get();

    final filteredDebts = currency == null
        ? debts
        : debts.where((d) => d.currency == currency.code).toList();
    final debtMap = {for (final d in filteredDebts) d.id: d};

    final paidByDebt = <int, int>{};
    var periodRepayments = const CurrencyTotals();
    var periodCollections = const CurrencyTotals();

    for (final pay in payments) {
      final debt = debtMap[pay.debtId];
      if (debt == null) continue;

      paidByDebt.update(
        pay.debtId,
        (v) => v + pay.amountMinor,
        ifAbsent: () => pay.amountMinor,
      );

      final inPeriod =
          (start == null || !pay.paymentDate.isBefore(start)) &&
          (end == null || !pay.paymentDate.isAfter(end));
      if (!inPeriod) continue;

      final curr = CurrencyCode.fromCode(pay.currency);
      if (debt.direction == 'owed_by_me') {
        periodRepayments = periodRepayments.add(curr, pay.amountMinor);
      } else if (debt.direction == 'owed_to_me') {
        periodCollections = periodCollections.add(curr, pay.amountMinor);
      }
    }

    var totalPrincipalOwedByMe = const CurrencyTotals();
    var totalPrincipalOwedToMe = const CurrencyTotals();
    var outstandingOwedByMe = const CurrencyTotals();
    var outstandingOwedToMe = const CurrencyTotals();
    var activeCount = 0;
    var overdueCount = 0;
    var paidCount = 0;

    for (final debt in filteredDebts) {
      final curr = CurrencyCode.fromCode(debt.currency);
      final paid = paidByDebt[debt.id] ?? 0;
      final remaining = (debt.principalMinor - paid).clamp(
        0,
        debt.principalMinor,
      );

      if (debt.direction == 'owed_by_me') {
        totalPrincipalOwedByMe = totalPrincipalOwedByMe.add(
          curr,
          debt.principalMinor,
        );
        outstandingOwedByMe = outstandingOwedByMe.add(curr, remaining);
      } else if (debt.direction == 'owed_to_me') {
        totalPrincipalOwedToMe = totalPrincipalOwedToMe.add(
          curr,
          debt.principalMinor,
        );
        outstandingOwedToMe = outstandingOwedToMe.add(curr, remaining);
      }

      if (debt.status == 'paid' || remaining == 0) {
        paidCount++;
      } else if (debt.status == 'overdue') {
        overdueCount++;
      } else {
        activeCount++;
      }
    }

    return DebtReport(
      totalPrincipalOwedByMe: totalPrincipalOwedByMe,
      totalPrincipalOwedToMe: totalPrincipalOwedToMe,
      outstandingOwedByMe: outstandingOwedByMe,
      outstandingOwedToMe: outstandingOwedToMe,
      periodRepayments: periodRepayments,
      periodCollections: periodCollections,
      activeDebtCount: activeCount,
      overdueDebtCount: overdueCount,
      paidDebtCount: paidCount,
    );
  }
}
