import 'dart:async';

import 'package:drift/drift.dart';

import '../core/currency.dart';
import '../core/errors/app_exception.dart';
import '../data/database/app_database.dart';

DateTime _toLocal(DateTime d) => d.isUtc ? d.toLocal() : d;

/// Immutable balance snapshot for a single account computed in exact integer
/// minor units by [BalanceService].
class AccountBalanceSnapshot {
  const AccountBalanceSnapshot({
    required this.account,
    required this.bank,
    required this.openingBalanceMinor,
    required this.openingBalanceDate,
    required this.openingBalanceSource,
    required this.postedDeltaMinor,
    required this.currentBalanceMinor,
    required this.lastStatementBalanceMinor,
    required this.lastStatementBalanceDate,
    required this.preAnchorMovementCount,
    this.postedIncomeMinor = 0,
    this.postedExpenseMinor = 0,
    this.transferInMinor = 0,
    this.transferOutMinor = 0,
    this.voidedMovementCount = 0,
    this.futureScheduledDeltaMinor = 0,
    this.futureScheduledMovementCount = 0,
  });

  final Account account;
  final Bank bank;
  final int openingBalanceMinor;
  final DateTime? openingBalanceDate;
  final String openingBalanceSource;
  final int postedIncomeMinor;
  final int postedExpenseMinor;
  final int transferInMinor;
  final int transferOutMinor;
  final int voidedMovementCount;
  final int postedDeltaMinor;
  final int currentBalanceMinor;
  final int? lastStatementBalanceMinor;
  final DateTime? lastStatementBalanceDate;
  final int preAnchorMovementCount;
  final int futureScheduledDeltaMinor;
  final int futureScheduledMovementCount;

  /// `true` when this account contributes to active overall available balance.
  bool get isIncludedInAvailableBalance =>
      BalanceService.isEligibleForAvailableBalance(account, bank);

  /// Projected balance including posted movements and future-scheduled
  /// (post-cutoff) movements, in exact integer minor units.
  int get projectedBalanceMinor =>
      currentBalanceMinor + futureScheduledDeltaMinor;

  /// Difference between computed ledger balance and last imported statement
  /// balance, or `null` if no statement balance has been recorded yet.
  int? get reconciliationDifferenceMinor => lastStatementBalanceMinor != null
      ? currentBalanceMinor - lastStatementBalanceMinor!
      : null;

  /// `true` strictly when a statement balance exists and matches the ledger
  /// balance down to the exact minor unit.
  bool get isReconciled => reconciliationDifferenceMinor == 0;

  CurrencyCode get currency => CurrencyCode.fromCode(account.currency);
}

/// Centralized single source of truth for all WhatMash account balances.
///
/// Balance rules (exact integer minor units, TRY & USD strictly separated):
/// 1. All date comparisons normalize UTC timestamps to local time first via
///    `_toLocal`.
/// 2. Transactions with `isVoided == true` are excluded completely.
/// 3. If `account.openingBalanceDate != null`, anchor at local start-of-day
///    `DateTime(local.year, local.month, local.day)`. Movements strictly before
///    `anchorStart` are preserved in history and counted in
///    `preAnchorMovementCount`, excluded from both `postedDeltaMinor` and
///    `futureScheduledDeltaMinor`.
/// 4. Movements strictly after local end-of-day of `asOf ?? DateTime.now()`
///    (`DateTime(y, m, d, 23, 59, 59, 999)`) are tracked separately in
///    `futureScheduledDeltaMinor` and `futureScheduledMovementCount` and do not
///    affect `currentBalanceMinor`.
/// 5. `currentBalanceMinor = account.openingBalanceMinor + postedDeltaMinor`.
/// 6. `projectedBalanceMinor = currentBalanceMinor + futureScheduledDeltaMinor`.
class BalanceService {
  BalanceService(this._db);

  final AppDatabase _db;

  /// Canonical account inclusion policy for bank active totals.
  static bool isActiveNonArchivedAccount(Account account) =>
      account.isActive && !account.isArchived;

  /// Canonical account inclusion policy for overall available balance.
  static bool isEligibleForAvailableBalance(Account account, Bank bank) =>
      isActiveNonArchivedAccount(account) && bank.isActive;

  /// Sums TRY and USD balances separately across active, non-archived accounts
  /// belonging to active banks.
  static CurrencyTotals sumAvailableTotals(
    Iterable<AccountBalanceSnapshot> snapshots,
  ) {
    var totals = const CurrencyTotals();
    for (final snapshot in snapshots) {
      if (!isEligibleForAvailableBalance(snapshot.account, snapshot.bank)) {
        continue;
      }
      totals = totals.add(snapshot.currency, snapshot.currentBalanceMinor);
    }
    return totals;
  }

  /// Sums TRY and USD balances separately across active, non-archived accounts
  /// regardless of bank active status.
  static CurrencyTotals sumActiveAccountTotals(
    Iterable<AccountBalanceSnapshot> snapshots,
  ) {
    var totals = const CurrencyTotals();
    for (final snapshot in snapshots) {
      if (!isActiveNonArchivedAccount(snapshot.account)) continue;
      totals = totals.add(snapshot.currency, snapshot.currentBalanceMinor);
    }
    return totals;
  }

  Future<AccountBalanceSnapshot> computeAccountSnapshot(
    int accountId, {
    DateTime? asOf,
  }) async {
    final account = await (_db.select(
      _db.accounts,
    )..where((a) => a.id.equals(accountId))).getSingleOrNull();
    if (account == null) {
      throw ValidationException('Account not found (id=$accountId).');
    }

    final bank = await (_db.select(
      _db.banks,
    )..where((b) => b.id.equals(account.bankId))).getSingleOrNull();
    if (bank == null) {
      throw ValidationException('Bank not found (id=${account.bankId}).');
    }

    final transactions = await (_db.select(
      _db.transactions,
    )..where((t) => t.accountId.equals(accountId))).get();

    final transfers =
        await (_db.select(_db.transfers)..where(
              (t) =>
                  t.sourceAccountId.equals(accountId) |
                  t.destinationAccountId.equals(accountId),
            ))
            .get();

    final refNow = _toLocal(asOf ?? DateTime.now());
    final endOfAsOf = DateTime(
      refNow.year,
      refNow.month,
      refNow.day,
      23,
      59,
      59,
      999,
    );

    return _computeSingleSnapshot(
      account: account,
      bank: bank,
      transactions: transactions,
      transfers: transfers,
      endOfAsOf: endOfAsOf,
    );
  }

  Future<List<AccountBalanceSnapshot>> computeAllSnapshots({
    bool activeOnly = false,
    bool excludeArchived = false,
    DateTime? asOf,
  }) async {
    final banks = await _db.select(_db.banks).get();
    final accounts = await _db.select(_db.accounts).get();
    final transactions = await _db.select(_db.transactions).get();
    final transfers = await _db.select(_db.transfers).get();

    return _buildSnapshots(
      banks: banks,
      accounts: accounts,
      transactions: transactions,
      transfers: transfers,
      activeOnly: activeOnly,
      excludeArchived: excludeArchived,
      asOf: asOf,
    );
  }

  Stream<List<AccountBalanceSnapshot>> watchAllSnapshots({
    bool activeOnly = false,
    bool excludeArchived = false,
    DateTime? asOf,
  }) {
    late final StreamController<List<AccountBalanceSnapshot>> controller;
    List<Bank>? banks;
    List<Account>? accounts;
    List<Transaction>? transactions;
    List<Transfer>? transfers;

    final subs = <StreamSubscription<Object?>>[];

    void emitIfReady() {
      if (controller.isClosed) return;
      if (banks == null ||
          accounts == null ||
          transactions == null ||
          transfers == null) {
        return;
      }
      controller.add(
        _buildSnapshots(
          banks: banks!,
          accounts: accounts!,
          transactions: transactions!,
          transfers: transfers!,
          activeOnly: activeOnly,
          excludeArchived: excludeArchived,
          asOf: asOf,
        ),
      );
    }

    controller = StreamController<List<AccountBalanceSnapshot>>(
      onListen: () {
        subs.add(
          _db.select(_db.banks).watch().listen((data) {
            banks = data;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.accounts).watch().listen((data) {
            accounts = data;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.transactions).watch().listen((data) {
            transactions = data;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.transfers).watch().listen((data) {
            transfers = data;
            emitIfReady();
          }, onError: controller.addError),
        );
      },
      onCancel: () async {
        for (final sub in subs) {
          await sub.cancel();
        }
        subs.clear();
      },
    );

    return controller.stream;
  }

  Future<CurrencyTotals> computeTotalsByCurrency({
    int? bankId,
    int? accountId,
    CurrencyCode? currency,
    bool activeOnly = true,
    DateTime? asOf,
  }) async {
    final snapshots = await computeAllSnapshots(
      activeOnly: activeOnly,
      asOf: asOf,
    );
    var totals = const CurrencyTotals();

    for (final snapshot in snapshots) {
      if (bankId != null && snapshot.bank.id != bankId) continue;
      if (accountId != null && snapshot.account.id != accountId) continue;
      if (currency != null && snapshot.currency != currency) continue;
      totals = totals.add(snapshot.currency, snapshot.currentBalanceMinor);
    }

    return totals;
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  List<AccountBalanceSnapshot> _buildSnapshots({
    required List<Bank> banks,
    required List<Account> accounts,
    required List<Transaction> transactions,
    required List<Transfer> transfers,
    required bool activeOnly,
    required bool excludeArchived,
    DateTime? asOf,
  }) {
    final refNow = _toLocal(asOf ?? DateTime.now());
    final endOfAsOf = DateTime(
      refNow.year,
      refNow.month,
      refNow.day,
      23,
      59,
      59,
      999,
    );

    final bankMap = {for (final b in banks) b.id: b};

    final txsByAccount = <int, List<Transaction>>{};
    for (final tx in transactions) {
      txsByAccount.putIfAbsent(tx.accountId, () => []).add(tx);
    }

    final transfersByAccount = <int, List<Transfer>>{};
    for (final tr in transfers) {
      transfersByAccount.putIfAbsent(tr.sourceAccountId, () => []).add(tr);
      if (tr.destinationAccountId != tr.sourceAccountId) {
        transfersByAccount
            .putIfAbsent(tr.destinationAccountId, () => [])
            .add(tr);
      }
    }

    final snapshots = <AccountBalanceSnapshot>[];
    for (final account in accounts) {
      final bank = bankMap[account.bankId];
      if (bank == null) continue;
      if (activeOnly && !isEligibleForAvailableBalance(account, bank)) {
        continue;
      }
      if (excludeArchived && account.isArchived) continue;

      snapshots.add(
        _computeSingleSnapshot(
          account: account,
          bank: bank,
          transactions: txsByAccount[account.id] ?? const [],
          transfers: transfersByAccount[account.id] ?? const [],
          endOfAsOf: endOfAsOf,
        ),
      );
    }

    snapshots.sort((a, b) {
      if (a.account.isActive != b.account.isActive) {
        return a.account.isActive ? -1 : 1;
      }
      final bankCmp = a.bank.name.toLowerCase().compareTo(
        b.bank.name.toLowerCase(),
      );
      if (bankCmp != 0) return bankCmp;
      return a.account.name.toLowerCase().compareTo(
        b.account.name.toLowerCase(),
      );
    });

    return snapshots;
  }

  AccountBalanceSnapshot _computeSingleSnapshot({
    required Account account,
    required Bank bank,
    required List<Transaction> transactions,
    required List<Transfer> transfers,
    required DateTime endOfAsOf,
  }) {
    final rawAnchor = account.openingBalanceDate;
    final localAnchor = rawAnchor != null ? _toLocal(rawAnchor) : null;
    final anchorStart = localAnchor != null
        ? DateTime(localAnchor.year, localAnchor.month, localAnchor.day)
        : null;

    var postedIncome = 0;
    var postedExpense = 0;
    var transferIn = 0;
    var transferOut = 0;
    var voidedCount = 0;
    var postedDelta = 0;
    var preAnchorCount = 0;
    var futureScheduledDelta = 0;
    var futureScheduledCount = 0;

    for (final tx in transactions) {
      if (tx.accountId != account.id) continue;
      if (tx.isVoided) {
        voidedCount++;
        continue;
      }

      final localDate = _toLocal(tx.date);
      if (anchorStart != null && localDate.isBefore(anchorStart)) {
        preAnchorCount++;
        continue;
      }

      final delta = switch (tx.type) {
        'income' || 'debt_collection' => tx.amountMinor,
        'expense' || 'debt_repayment' => -tx.amountMinor,
        _ => 0,
      };

      if (localDate.isAfter(endOfAsOf)) {
        futureScheduledDelta += delta;
        futureScheduledCount++;
      } else {
        postedDelta += delta;
        if (delta > 0) {
          postedIncome += delta;
        } else if (delta < 0) {
          postedExpense += -delta;
        }
      }
    }

    for (final tr in transfers) {
      final localDate = _toLocal(tr.date);
      if (tr.sourceAccountId == account.id) {
        if (anchorStart != null && localDate.isBefore(anchorStart)) {
          preAnchorCount++;
        } else if (localDate.isAfter(endOfAsOf)) {
          futureScheduledDelta -= tr.sourceAmountMinor;
          futureScheduledCount++;
        } else {
          postedDelta -= tr.sourceAmountMinor;
          transferOut += tr.sourceAmountMinor;
        }
      }
      if (tr.destinationAccountId == account.id) {
        if (anchorStart != null && localDate.isBefore(anchorStart)) {
          preAnchorCount++;
        } else if (localDate.isAfter(endOfAsOf)) {
          futureScheduledDelta += tr.destinationAmountMinor;
          futureScheduledCount++;
        } else {
          postedDelta += tr.destinationAmountMinor;
          transferIn += tr.destinationAmountMinor;
        }
      }
    }

    return AccountBalanceSnapshot(
      account: account,
      bank: bank,
      openingBalanceMinor: account.openingBalanceMinor,
      openingBalanceDate: account.openingBalanceDate,
      openingBalanceSource: account.openingBalanceSource,
      postedIncomeMinor: postedIncome,
      postedExpenseMinor: postedExpense,
      transferInMinor: transferIn,
      transferOutMinor: transferOut,
      voidedMovementCount: voidedCount,
      postedDeltaMinor: postedDelta,
      currentBalanceMinor: account.openingBalanceMinor + postedDelta,
      lastStatementBalanceMinor: account.lastStatementBalanceMinor,
      lastStatementBalanceDate: account.lastStatementBalanceDate,
      preAnchorMovementCount: preAnchorCount,
      futureScheduledDeltaMinor: futureScheduledDelta,
      futureScheduledMovementCount: futureScheduledCount,
    );
  }
}
