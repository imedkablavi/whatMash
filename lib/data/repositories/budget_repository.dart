import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../database/app_database.dart';
import 'split_transaction_repository.dart';

class BudgetStatus {
  const BudgetStatus({
    required this.budget,
    required this.category,
    required this.account,
    required this.currency,
    required this.year,
    required this.month,
    required this.baseLimitMinor,
    required this.rolloverMinor,
    required this.effectiveLimitMinor,
    required this.spentMinor,
    required this.remainingMinor,
    required this.utilizationRatio,
    required this.isWarning,
    required this.isExceeded,
    required this.previousMonthSpentMinor,
    required this.deltaFromPreviousMinor,
    required this.isCategoryArchived,
    required this.alert80SentAt,
    required this.alert100SentAt,
  });

  final Budget budget;
  final Category? category;
  final Account? account;
  final CurrencyCode currency;
  final int year;
  final int month;
  final int baseLimitMinor;
  final int rolloverMinor;
  final int effectiveLimitMinor;
  final int spentMinor;
  final int remainingMinor;
  final double utilizationRatio;
  final bool isWarning;
  final bool isExceeded;
  final int previousMonthSpentMinor;
  final int deltaFromPreviousMinor;
  final bool isCategoryArchived;
  final DateTime? alert80SentAt;
  final DateTime? alert100SentAt;
}

/// Manages planning budgets and period utilization snapshots.
///
/// Accounting invariants:
/// - Budgets are strictly planning limits, never transactions or balance entries.
/// - TRY and USD are strictly separated; account-scoped budgets must match
///   their account's currency.
/// - Spent calculations include confirmed `expense` transactions only,
///   excluding transfers, `debt_repayment`, `debt_collection`, and unconfirmed
///   recurring occurrences.
/// - Split transactions contribute strictly via their child allocations, never
///   double-counting the parent transaction.
class BudgetRepository {
  BudgetRepository(this._db) : _splitRepo = SplitTransactionRepository(_db);

  final AppDatabase _db;
  final SplitTransactionRepository _splitRepo;

  static const int _maxRolloverDepth = 12;

  // ---------------------------------------------------------------------------
  // CRUD
  // ---------------------------------------------------------------------------

  Future<int> createBudget({
    required String name,
    int? categoryId,
    int? accountId,
    required CurrencyCode currency,
    required int limitMinor,
    int warningThresholdPercent = 80,
    bool rolloverEnabled = false,
    bool isActive = true,
    String? notes,
  }) async {
    final trimmedName = name.trim();
    _validateBudgetFields(
      name: trimmedName,
      limitMinor: limitMinor,
      warningThresholdPercent: warningThresholdPercent,
    );

    return _db.transaction(() async {
      if (categoryId != null) {
        final category = await (_db.select(
          _db.categories,
        )..where((c) => c.id.equals(categoryId))).getSingleOrNull();
        if (category == null) {
          throw ValidationException('Category not found (id=$categoryId).');
        }
      }

      if (accountId != null) {
        final account = await (_db.select(
          _db.accounts,
        )..where((a) => a.id.equals(accountId))).getSingleOrNull();
        if (account == null) {
          throw ValidationException('Account not found (id=$accountId).');
        }
        if (account.currency != currency.code) {
          throw CurrencyMismatchException(
            'Budget currency (${currency.code}) does not match account currency (${account.currency}).',
          );
        }
      }

      final now = DateTime.now();
      return _db
          .into(_db.budgets)
          .insert(
            BudgetsCompanion.insert(
              name: trimmedName,
              categoryId: Value(categoryId),
              accountId: Value(accountId),
              currency: currency.code,
              limitMinor: limitMinor,
              warningThresholdPercent: Value(warningThresholdPercent),
              rolloverEnabled: Value(rolloverEnabled),
              isActive: Value(isActive),
              notes: Value(_normalizeNullable(notes)),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
    });
  }

  Future<void> updateBudget({
    required int id,
    String? name,
    int? categoryId,
    bool clearCategoryId = false,
    int? accountId,
    bool clearAccountId = false,
    CurrencyCode? currency,
    int? limitMinor,
    int? warningThresholdPercent,
    bool? rolloverEnabled,
    bool? isActive,
    String? notes,
    bool clearNotes = false,
  }) async {
    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.budgets,
      )..where((b) => b.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Budget not found (id=$id).');
      }

      final nextName = name != null ? name.trim() : existing.name;
      final nextCurrency = currency ?? CurrencyCode.fromCode(existing.currency);
      final nextLimitMinor = limitMinor ?? existing.limitMinor;
      final nextThreshold =
          warningThresholdPercent ?? existing.warningThresholdPercent;
      final nextCategoryId = clearCategoryId
          ? null
          : (categoryId ?? existing.categoryId);
      final nextAccountId = clearAccountId
          ? null
          : (accountId ?? existing.accountId);
      final nextNotes = clearNotes
          ? null
          : (notes != null ? _normalizeNullable(notes) : existing.notes);

      _validateBudgetFields(
        name: nextName,
        limitMinor: nextLimitMinor,
        warningThresholdPercent: nextThreshold,
      );

      if (nextCategoryId != null && nextCategoryId != existing.categoryId) {
        final category = await (_db.select(
          _db.categories,
        )..where((c) => c.id.equals(nextCategoryId))).getSingleOrNull();
        if (category == null) {
          throw ValidationException('Category not found (id=$nextCategoryId).');
        }
      }

      if (nextAccountId != null) {
        final account = await (_db.select(
          _db.accounts,
        )..where((a) => a.id.equals(nextAccountId))).getSingleOrNull();
        if (account == null) {
          throw ValidationException('Account not found (id=$nextAccountId).');
        }
        if (account.currency != nextCurrency.code) {
          throw CurrencyMismatchException(
            'Budget currency (${nextCurrency.code}) does not match account currency (${account.currency}).',
          );
        }
      }

      await (_db.update(_db.budgets)..where((b) => b.id.equals(id))).write(
        BudgetsCompanion(
          name: Value(nextName),
          categoryId: Value(nextCategoryId),
          accountId: Value(nextAccountId),
          currency: Value(nextCurrency.code),
          limitMinor: Value(nextLimitMinor),
          warningThresholdPercent: Value(nextThreshold),
          rolloverEnabled: Value(rolloverEnabled ?? existing.rolloverEnabled),
          isActive: Value(isActive ?? existing.isActive),
          notes: Value(nextNotes),
          updatedAt: Value(DateTime.now()),
        ),
      );
    });
  }

  Future<void> setBudgetActive(int id, bool isActive) async {
    final existing = await getBudgetById(id);
    if (existing == null) {
      throw ValidationException('Budget not found (id=$id).');
    }
    await (_db.update(_db.budgets)..where((b) => b.id.equals(id))).write(
      BudgetsCompanion(
        isActive: Value(isActive),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<int> deleteBudget(int id) {
    return (_db.delete(_db.budgets)..where((b) => b.id.equals(id))).go();
  }

  Stream<List<Budget>> watchBudgets({bool includeInactive = false}) {
    final query = _db.select(_db.budgets);
    if (!includeInactive) {
      query.where((b) => b.isActive.equals(true));
    }
    query.orderBy([
      (b) => OrderingTerm.desc(b.isActive),
      (b) => OrderingTerm.asc(b.name),
      (b) => OrderingTerm.asc(b.id),
    ]);
    return query.watch();
  }

  Future<List<Budget>> getBudgets({bool includeInactive = false}) {
    final query = _db.select(_db.budgets);
    if (!includeInactive) {
      query.where((b) => b.isActive.equals(true));
    }
    query.orderBy([
      (b) => OrderingTerm.desc(b.isActive),
      (b) => OrderingTerm.asc(b.name),
      (b) => OrderingTerm.asc(b.id),
    ]);
    return query.get();
  }

  Future<Budget?> getBudgetById(int id) {
    return (_db.select(
      _db.budgets,
    )..where((b) => b.id.equals(id))).getSingleOrNull();
  }

  // ---------------------------------------------------------------------------
  // Monthly Status & Period Rollover
  // ---------------------------------------------------------------------------

  Future<List<BudgetStatus>> getBudgetStatusesForMonth(
    int year,
    int month, {
    CurrencyCode? currency,
    int? accountId,
    bool includeInactive = false,
  }) async {
    _validateYearMonth(year, month);

    final allBudgets = await getBudgets(includeInactive: includeInactive);
    final budgets = allBudgets.where((b) {
      if (currency != null && b.currency != currency.code) return false;
      if (accountId != null && b.accountId != accountId) return false;
      return true;
    }).toList();

    if (budgets.isEmpty) return const [];

    final categories = await _db.select(_db.categories).get();
    final categoryMap = {for (final c in categories) c.id: c};

    final accounts = await _db.select(_db.accounts).get();
    final accountMap = {for (final a in accounts) a.id: a};

    final context = await _loadComputationContext(
      budgets: budgets,
      year: year,
      month: month,
      currency: currency,
    );

    final statuses = <BudgetStatus>[];
    final periodUpserts = <_PeriodUpsert>[];

    for (final budget in budgets) {
      final budgetCurr = CurrencyCode.fromCode(budget.currency);
      final current = _computeBudgetMonth(
        budget: budget,
        year: year,
        month: month,
        depth: 0,
        context: context,
        pendingUpserts: periodUpserts,
      );

      final (prevYear, prevMonth) = _previousMonth(year, month);
      final previousMonthSpentMinor = _spentForBudgetInMonth(
        budget: budget,
        year: prevYear,
        month: prevMonth,
        context: context,
      );

      final effectiveLimit = current.effectiveLimitMinor;
      final spent = current.spentMinor;
      final remaining = effectiveLimit - spent;
      final ratio = effectiveLimit > 0 ? spent / effectiveLimit : 0.0;
      final isExceeded = effectiveLimit > 0 && spent >= effectiveLimit;
      final isWarning =
          effectiveLimit > 0 &&
          spent * 100 >= effectiveLimit * budget.warningThresholdPercent;

      final category = budget.categoryId != null
          ? categoryMap[budget.categoryId!]
          : null;
      final account = budget.accountId != null
          ? accountMap[budget.accountId!]
          : null;

      final persisted = context.existingPeriods[(budget.id, year, month)];

      statuses.add(
        BudgetStatus(
          budget: budget,
          category: category,
          account: account,
          currency: budgetCurr,
          year: year,
          month: month,
          baseLimitMinor: current.baseLimitMinor,
          rolloverMinor: current.rolloverMinor,
          effectiveLimitMinor: effectiveLimit,
          spentMinor: spent,
          remainingMinor: remaining,
          utilizationRatio: ratio,
          isWarning: isWarning,
          isExceeded: isExceeded,
          previousMonthSpentMinor: previousMonthSpentMinor,
          deltaFromPreviousMinor: spent - previousMonthSpentMinor,
          isCategoryArchived: category?.isArchived ?? false,
          alert80SentAt: persisted?.alert80SentAt,
          alert100SentAt: persisted?.alert100SentAt,
        ),
      );
    }

    if (periodUpserts.isNotEmpty) {
      await _persistPeriodUpserts(periodUpserts, context.existingPeriods);
    }

    return statuses;
  }

  Future<void> markAlertSent(
    int budgetId,
    int year,
    int month, {
    required bool is100Percent,
  }) async {
    _validateYearMonth(year, month);

    final budget = await getBudgetById(budgetId);
    if (budget == null) {
      throw ValidationException('Budget not found (id=$budgetId).');
    }

    final context = await _loadComputationContext(
      budgets: [budget],
      year: year,
      month: month,
      currency: CurrencyCode.fromCode(budget.currency),
    );
    final upserts = <_PeriodUpsert>[];
    final computed = _computeBudgetMonth(
      budget: budget,
      year: year,
      month: month,
      depth: 0,
      context: context,
      pendingUpserts: upserts,
    );

    final now = DateTime.now();
    await _db.transaction(() async {
      await _persistPeriodUpsertsLocked(upserts, context.existingPeriods);

      final existing =
          await (_db.select(_db.budgetPeriods)..where(
                (p) =>
                    p.budgetId.equals(budgetId) &
                    p.year.equals(year) &
                    p.month.equals(month),
              ))
              .getSingleOrNull();

      if (existing == null) {
        await _db
            .into(_db.budgetPeriods)
            .insert(
              BudgetPeriodsCompanion.insert(
                budgetId: budgetId,
                year: year,
                month: month,
                baseLimitMinor: computed.baseLimitMinor,
                rolloverMinor: Value(computed.rolloverMinor),
                effectiveLimitMinor: computed.effectiveLimitMinor,
                alert80SentAt: Value(is100Percent ? null : now),
                alert100SentAt: Value(is100Percent ? now : null),
              ),
            );
      } else if (is100Percent && existing.alert100SentAt == null) {
        await (_db.update(_db.budgetPeriods)
              ..where((p) => p.id.equals(existing.id)))
            .write(BudgetPeriodsCompanion(alert100SentAt: Value(now)));
      } else if (!is100Percent && existing.alert80SentAt == null) {
        await (_db.update(_db.budgetPeriods)
              ..where((p) => p.id.equals(existing.id)))
            .write(BudgetPeriodsCompanion(alert80SentAt: Value(now)));
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  Future<_ComputationContext> _loadComputationContext({
    required List<Budget> budgets,
    required int year,
    required int month,
    CurrencyCode? currency,
  }) async {
    final earliestStart = DateTime(year, month - _maxRolloverDepth, 1);
    final periodEndExclusive = DateTime(year, month + 1, 1);

    final txQuery = _db.select(_db.transactions)
      ..where(
        (t) =>
            t.type.equals('expense') &
            t.date.isBiggerOrEqualValue(earliestStart) &
            t.date.isSmallerThanValue(periodEndExclusive),
      );
    if (currency != null) {
      txQuery.where((t) => t.currency.equals(currency.code));
    }
    final expenseTxs = await txQuery.get();

    final allocationsByTx = await _splitRepo.getAllocationsByTransactionIds(
      expenseTxs.map((t) => t.id),
    );

    final txsByMonth = <(int, int), List<Transaction>>{};
    for (final tx in expenseTxs) {
      final key = (tx.date.year, tx.date.month);
      txsByMonth.putIfAbsent(key, () => <Transaction>[]).add(tx);
    }

    final budgetIds = budgets.map((b) => b.id).toSet().toList();
    final existingPeriods = <(int, int, int), BudgetPeriod>{};
    if (budgetIds.isNotEmpty) {
      final periods = await (_db.select(
        _db.budgetPeriods,
      )..where((p) => p.budgetId.isIn(budgetIds))).get();
      for (final p in periods) {
        existingPeriods[(p.budgetId, p.year, p.month)] = p;
      }
    }

    return _ComputationContext(
      txsByMonth: txsByMonth,
      allocationsByTx: allocationsByTx,
      existingPeriods: existingPeriods,
      memo: <(int, int, int), _ComputedPeriod>{},
    );
  }

  _ComputedPeriod _computeBudgetMonth({
    required Budget budget,
    required int year,
    required int month,
    required int depth,
    required _ComputationContext context,
    required List<_PeriodUpsert> pendingUpserts,
  }) {
    final memoKey = (budget.id, year, month);
    final cached = context.memo[memoKey];
    if (cached != null) return cached;

    final spent = _spentForBudgetInMonth(
      budget: budget,
      year: year,
      month: month,
      context: context,
    );

    var rollover = 0;
    if (budget.rolloverEnabled && depth < _maxRolloverDepth) {
      final (prevYear, prevMonth) = _previousMonth(year, month);
      final hasExistingPeriod = context.existingPeriods.containsKey((
        budget.id,
        prevYear,
        prevMonth,
      ));
      final hasPrevActivity = _hasMatchingExpenseInMonth(
        budget: budget,
        year: prevYear,
        month: prevMonth,
        context: context,
      );
      final existedInPrev =
          _compareYearMonth(
            prevYear,
            prevMonth,
            budget.createdAt.year,
            budget.createdAt.month,
          ) >=
          0;

      if (hasExistingPeriod || hasPrevActivity || existedInPrev) {
        final prev = _computeBudgetMonth(
          budget: budget,
          year: prevYear,
          month: prevMonth,
          depth: depth + 1,
          context: context,
          pendingUpserts: pendingUpserts,
        );
        rollover = math.max(0, prev.effectiveLimitMinor - prev.spentMinor);
      }
    }

    final result = _ComputedPeriod(
      baseLimitMinor: budget.limitMinor,
      rolloverMinor: rollover,
      effectiveLimitMinor: budget.limitMinor + rollover,
      spentMinor: spent,
    );
    context.memo[memoKey] = result;

    if (depth == 0 || budget.rolloverEnabled) {
      pendingUpserts.add(
        _PeriodUpsert(
          budgetId: budget.id,
          year: year,
          month: month,
          baseLimitMinor: result.baseLimitMinor,
          rolloverMinor: result.rolloverMinor,
          effectiveLimitMinor: result.effectiveLimitMinor,
        ),
      );
    }

    return result;
  }

  int _spentForBudgetInMonth({
    required Budget budget,
    required int year,
    required int month,
    required _ComputationContext context,
  }) {
    final txs = context.txsByMonth[(year, month)];
    if (txs == null || txs.isEmpty) return 0;

    var total = 0;
    for (final tx in txs) {
      if (tx.currency != budget.currency) continue;
      if (budget.accountId != null && tx.accountId != budget.accountId) {
        continue;
      }

      final allocs = context.allocationsByTx[tx.id];
      if (allocs != null && allocs.isNotEmpty) {
        for (final alloc in allocs) {
          if (budget.categoryId == null ||
              alloc.categoryId == budget.categoryId) {
            total += alloc.amountMinor;
          }
        }
      } else {
        if (budget.categoryId == null || tx.categoryId == budget.categoryId) {
          total += tx.amountMinor;
        }
      }
    }
    return total;
  }

  bool _hasMatchingExpenseInMonth({
    required Budget budget,
    required int year,
    required int month,
    required _ComputationContext context,
  }) {
    final txs = context.txsByMonth[(year, month)];
    if (txs == null || txs.isEmpty) return false;

    for (final tx in txs) {
      if (tx.currency != budget.currency) continue;
      if (budget.accountId != null && tx.accountId != budget.accountId) {
        continue;
      }
      final allocs = context.allocationsByTx[tx.id];
      if (allocs != null && allocs.isNotEmpty) {
        if (budget.categoryId == null ||
            allocs.any((a) => a.categoryId == budget.categoryId)) {
          return true;
        }
      } else if (budget.categoryId == null ||
          tx.categoryId == budget.categoryId) {
        return true;
      }
    }
    return false;
  }

  Future<void> _persistPeriodUpserts(
    List<_PeriodUpsert> upserts,
    Map<(int, int, int), BudgetPeriod> existingPeriods,
  ) {
    return _db.transaction(
      () => _persistPeriodUpsertsLocked(upserts, existingPeriods),
    );
  }

  Future<void> _persistPeriodUpsertsLocked(
    List<_PeriodUpsert> upserts,
    Map<(int, int, int), BudgetPeriod> existingPeriods,
  ) async {
    final seen = <(int, int, int)>{};
    for (final upsert in upserts) {
      final key = (upsert.budgetId, upsert.year, upsert.month);
      if (!seen.add(key)) continue;

      final existing = existingPeriods[key];
      if (existing == null) {
        await _db
            .into(_db.budgetPeriods)
            .insert(
              BudgetPeriodsCompanion.insert(
                budgetId: upsert.budgetId,
                year: upsert.year,
                month: upsert.month,
                baseLimitMinor: upsert.baseLimitMinor,
                rolloverMinor: Value(upsert.rolloverMinor),
                effectiveLimitMinor: upsert.effectiveLimitMinor,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      } else if (existing.baseLimitMinor != upsert.baseLimitMinor ||
          existing.rolloverMinor != upsert.rolloverMinor ||
          existing.effectiveLimitMinor != upsert.effectiveLimitMinor) {
        await (_db.update(
          _db.budgetPeriods,
        )..where((p) => p.id.equals(existing.id))).write(
          BudgetPeriodsCompanion(
            baseLimitMinor: Value(upsert.baseLimitMinor),
            rolloverMinor: Value(upsert.rolloverMinor),
            effectiveLimitMinor: Value(upsert.effectiveLimitMinor),
          ),
        );
      }
    }
  }

  void _validateBudgetFields({
    required String name,
    required int limitMinor,
    required int warningThresholdPercent,
  }) {
    if (name.isEmpty) {
      throw const ValidationException('Budget name is required.');
    }
    if (name.length > 120) {
      throw const ValidationException(
        'Budget name must be 120 characters or fewer.',
      );
    }
    if (limitMinor <= 0) {
      throw const ValidationException(
        'Budget limit must be greater than zero.',
      );
    }
    if (warningThresholdPercent < 1 || warningThresholdPercent > 100) {
      throw const ValidationException(
        'Warning threshold percent must be between 1 and 100.',
      );
    }
  }

  void _validateYearMonth(int year, int month) {
    if (month < 1 || month > 12) {
      throw ValidationException('Invalid month: $month. Must be 1..12.');
    }
    if (year < 1970 || year > 9999) {
      throw ValidationException('Invalid year: $year.');
    }
  }

  (int, int) _previousMonth(int year, int month) {
    if (month == 1) return (year - 1, 12);
    return (year, month - 1);
  }

  int _compareYearMonth(int y1, int m1, int y2, int m2) {
    if (y1 != y2) return y1.compareTo(y2);
    return m1.compareTo(m2);
  }

  String? _normalizeNullable(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }
}

class _ComputationContext {
  _ComputationContext({
    required this.txsByMonth,
    required this.allocationsByTx,
    required this.existingPeriods,
    required this.memo,
  });

  final Map<(int, int), List<Transaction>> txsByMonth;
  final Map<int, List<TransactionAllocation>> allocationsByTx;
  final Map<(int, int, int), BudgetPeriod> existingPeriods;
  final Map<(int, int, int), _ComputedPeriod> memo;
}

class _ComputedPeriod {
  const _ComputedPeriod({
    required this.baseLimitMinor,
    required this.rolloverMinor,
    required this.effectiveLimitMinor,
    required this.spentMinor,
  });

  final int baseLimitMinor;
  final int rolloverMinor;
  final int effectiveLimitMinor;
  final int spentMinor;
}

class _PeriodUpsert {
  const _PeriodUpsert({
    required this.budgetId,
    required this.year,
    required this.month,
    required this.baseLimitMinor,
    required this.rolloverMinor,
    required this.effectiveLimitMinor,
  });

  final int budgetId;
  final int year;
  final int month;
  final int baseLimitMinor;
  final int rolloverMinor;
  final int effectiveLimitMinor;
}
