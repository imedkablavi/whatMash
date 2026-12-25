import 'dart:async';

import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../../services/balance_service.dart';
import '../database/app_database.dart';

class AccountDeletionImpact {
  const AccountDeletionImpact({
    required this.transactions,
    required this.transfers,
    required this.debts,
    required this.debtPayments,
    required this.recurringRules,
    required this.subscriptions,
    required this.budgets,
    required this.savingsGoals,
    required this.statementImportFiles,
    required this.currentBalanceMinor,
    required this.openingBalanceMinor,
    this.openingBalanceDate,
    this.openingBalanceSource = 'manual',
  });

  final int transactions;
  final int transfers;
  final int debts;
  final int debtPayments;
  final int recurringRules;
  final int subscriptions;
  final int budgets;
  final int savingsGoals;
  final int statementImportFiles;
  final int currentBalanceMinor;
  final int openingBalanceMinor;
  final DateTime? openingBalanceDate;
  final String openingBalanceSource;

  int get totalRecords =>
      transactions +
      transfers +
      debts +
      debtPayments +
      recurringRules +
      subscriptions +
      budgets +
      savingsGoals +
      statementImportFiles;

  bool get hasDependencies => totalRecords > 0;
  bool get hasProtectedOpeningBalance =>
      openingBalanceMinor != 0 ||
      openingBalanceDate != null ||
      openingBalanceSource != 'manual';
  bool get hasFinancialData =>
      hasDependencies || hasProtectedOpeningBalance || currentBalanceMinor != 0;
  bool get canDelete => !hasFinancialData;
  bool get archiveRecommended => hasFinancialData;
}

class AccountWithBalance {
  const AccountWithBalance({
    required this.account,
    required this.bank,
    required this.currentBalanceMinor,
  });

  final Account account;
  final Bank bank;
  final int currentBalanceMinor;

  CurrencyCode get currency => CurrencyCode.fromCode(account.currency);
}

class BankWithAccounts {
  const BankWithAccounts({
    required this.bank,
    required this.accounts,
    required this.totals,
    this.activeAccounts = const [],
    this.inactiveOrArchivedAccounts = const [],
    this.allAccountsTotals = const CurrencyTotals(),
  });

  final Bank bank;
  final List<AccountWithBalance> accounts;

  /// Sum of [activeAccounts] (`isActive && !isArchived`) only.
  final CurrencyTotals totals;

  final List<AccountWithBalance> activeAccounts;
  final List<AccountWithBalance> inactiveOrArchivedAccounts;

  /// Informational sum of all accounts under this bank (including inactive/archived).
  final CurrencyTotals allAccountsTotals;
}

class BankAccountRepository {
  BankAccountRepository(this._db, {BalanceService? balanceService})
    : _balanceService = balanceService ?? BalanceService(_db);

  final AppDatabase _db;
  final BalanceService _balanceService;

  static const Set<String> _validBankTypes = {
    'bank',
    'cash',
    'personal_wallet',
    'other',
  };

  static const Set<String> _validAccountTypes = {
    'current',
    'savings',
    'wallet',
    'cash',
    'credit_card',
    'other',
  };

  static const Set<String> _validOpeningBalanceSources = {
    'manual',
    'bank_confirmed',
    'inferred_statement',
  };

  // ---------------------------------------------------------------------------
  // Banks
  // ---------------------------------------------------------------------------

  Stream<List<Bank>> watchBanks({bool activeOnly = false}) {
    final query = _db.select(_db.banks)
      ..orderBy([
        (b) => OrderingTerm.desc(b.isActive),
        (b) => OrderingTerm.asc(b.name),
      ]);
    if (activeOnly) {
      query.where((b) => b.isActive.equals(true));
    }
    return query.watch();
  }

  Future<List<Bank>> getBanks({bool activeOnly = false}) {
    final query = _db.select(_db.banks)
      ..orderBy([
        (b) => OrderingTerm.desc(b.isActive),
        (b) => OrderingTerm.asc(b.name),
      ]);
    if (activeOnly) {
      query.where((b) => b.isActive.equals(true));
    }
    return query.get();
  }

  Future<Bank?> getBankById(int id) {
    return (_db.select(
      _db.banks,
    )..where((b) => b.id.equals(id))).getSingleOrNull();
  }

  Future<int> createBank({
    required String name,
    String type = 'bank',
    String colorHex = '#0F766E',
    String iconName = 'account_balance',
    String? notes,
    bool isActive = true,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw const ValidationException('Bank name cannot be empty.');
    }
    if (!_validBankTypes.contains(type)) {
      throw ValidationException('Invalid bank type: $type');
    }

    final now = DateTime.now();
    return _db
        .into(_db.banks)
        .insert(
          BanksCompanion.insert(
            name: trimmedName,
            type: Value(type),
            colorHex: Value(
              colorHex.trim().isEmpty ? '#0F766E' : colorHex.trim(),
            ),
            iconName: Value(
              iconName.trim().isEmpty ? 'account_balance' : iconName.trim(),
            ),
            notes: Value(_normalizeNullable(notes)),
            isActive: Value(isActive),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> updateBank({
    required int id,
    String? name,
    String? type,
    String? colorHex,
    String? iconName,
    String? notes,
    bool clearNotes = false,
    bool? isActive,
  }) async {
    final existing = await getBankById(id);
    if (existing == null) {
      throw ValidationException('Bank not found (id=$id).');
    }

    if (name != null && name.trim().isEmpty) {
      throw const ValidationException('Bank name cannot be empty.');
    }
    if (type != null && !_validBankTypes.contains(type)) {
      throw ValidationException('Invalid bank type: $type');
    }

    await (_db.update(_db.banks)..where((b) => b.id.equals(id))).write(
      BanksCompanion(
        name: name != null ? Value(name.trim()) : const Value.absent(),
        type: type != null ? Value(type) : const Value.absent(),
        colorHex: colorHex != null
            ? Value(colorHex.trim())
            : const Value.absent(),
        iconName: iconName != null
            ? Value(iconName.trim())
            : const Value.absent(),
        notes: clearNotes
            ? const Value(null)
            : (notes != null
                  ? Value(_normalizeNullable(notes))
                  : const Value.absent()),
        isActive: isActive != null ? Value(isActive) : const Value.absent(),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> setBankActive(int id, bool active) {
    return updateBank(id: id, isActive: active);
  }

  Future<void> deleteBank(int id) async {
    await _db.transaction(() async {
      final existing = await getBankById(id);
      if (existing == null) {
        throw ValidationException('Bank not found (id=$id).');
      }

      final bankAccounts = await (_db.select(
        _db.accounts,
      )..where((a) => a.bankId.equals(id))).get();

      for (final account in bankAccounts) {
        final impact = await getAccountDeletionImpact(account.id);
        if (!impact.canDelete) {
          final reason = impact.hasDependencies
              ? 'has financial records'
              : 'has a protected opening balance or non-zero balance';
          throw ProtectedEntityException(
            'Cannot delete bank "${existing.name}" because account "${account.name}" $reason. Deactivate or archive it instead.',
            code: 'bank_has_records',
          );
        }
      }

      if (bankAccounts.isNotEmpty) {
        final accountIds = bankAccounts.map((a) => a.id).toList();
        await (_db.update(_db.monitoredBankSenders)
              ..where((s) => s.accountId.isIn(accountIds)))
            .write(const MonitoredBankSendersCompanion(accountId: Value(null)));
        await (_db.update(
          _db.pendingBankSuggestions,
        )..where((s) => s.accountId.isIn(accountIds))).write(
          const PendingBankSuggestionsCompanion(accountId: Value(null)),
        );
        await (_db.delete(
          _db.accounts,
        )..where((a) => a.bankId.equals(id))).go();
      }

      await (_db.update(_db.monitoredBankSenders)
            ..where((s) => s.bankId.equals(id)))
          .write(const MonitoredBankSendersCompanion(bankId: Value(null)));
      await (_db.update(_db.pendingBankSuggestions)
            ..where((s) => s.bankId.equals(id)))
          .write(const PendingBankSuggestionsCompanion(bankId: Value(null)));
      await (_db.delete(_db.banks)..where((b) => b.id.equals(id))).go();
    });
  }

  // ---------------------------------------------------------------------------
  // Accounts
  // ---------------------------------------------------------------------------

  Stream<List<Account>> watchAccounts({int? bankId, bool activeOnly = false}) {
    final query = _db.select(_db.accounts)
      ..orderBy([
        (a) => OrderingTerm.desc(a.isActive),
        (a) => OrderingTerm.asc(a.name),
      ]);
    if (bankId != null) {
      query.where((a) => a.bankId.equals(bankId));
    }
    if (activeOnly) {
      query.where((a) => a.isActive.equals(true));
    }
    return query.watch();
  }

  Future<List<Account>> getAccounts({int? bankId, bool activeOnly = false}) {
    final query = _db.select(_db.accounts)
      ..orderBy([
        (a) => OrderingTerm.desc(a.isActive),
        (a) => OrderingTerm.asc(a.name),
      ]);
    if (bankId != null) {
      query.where((a) => a.bankId.equals(bankId));
    }
    if (activeOnly) {
      query.where((a) => a.isActive.equals(true));
    }
    return query.get();
  }

  Future<Account?> getAccountById(int id) {
    return (_db.select(
      _db.accounts,
    )..where((a) => a.id.equals(id))).getSingleOrNull();
  }

  Future<int> createAccount({
    required int bankId,
    required String name,
    required CurrencyCode currency,
    String accountType = 'current',
    int openingBalanceMinor = 0,
    DateTime? openingBalanceDate,
    String openingBalanceSource = 'manual',
    String? maskedAccountNumber,
    String? accountIdentifier,
    String? description,
    bool isActive = true,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw const ValidationException('Account name cannot be empty.');
    }
    if (!_validAccountTypes.contains(accountType)) {
      throw ValidationException('Invalid account type: $accountType');
    }
    if (!_validOpeningBalanceSources.contains(openingBalanceSource)) {
      throw ValidationException(
        'Invalid opening balance source: $openingBalanceSource',
      );
    }
    _validateOpeningBalanceDate(openingBalanceDate);

    final bank = await getBankById(bankId);
    if (bank == null) {
      throw ValidationException('Bank not found (id=$bankId).');
    }

    final now = DateTime.now();
    return _db
        .into(_db.accounts)
        .insert(
          AccountsCompanion.insert(
            bankId: bankId,
            name: trimmedName,
            accountType: Value(accountType),
            currency: currency.code,
            openingBalanceMinor: Value(openingBalanceMinor),
            openingBalanceDate: Value(openingBalanceDate),
            openingBalanceSource: Value(openingBalanceSource),
            maskedAccountNumber: Value(_normalizeNullable(maskedAccountNumber)),
            accountIdentifier: Value(_normalizeNullable(accountIdentifier)),
            description: Value(_normalizeNullable(description)),
            isActive: Value(isActive),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> updateAccount({
    required int id,
    int? bankId,
    String? name,
    String? accountType,
    CurrencyCode? currency,
    int? openingBalanceMinor,
    String? maskedAccountNumber,
    bool clearMaskedAccountNumber = false,
    String? accountIdentifier,
    bool clearAccountIdentifier = false,
    String? description,
    bool clearDescription = false,
    bool? isActive,
  }) async {
    await _db.transaction(() async {
      final existing = await getAccountById(id);
      if (existing == null) {
        throw ValidationException('Account not found (id=$id).');
      }

      if (bankId != null) {
        final bank = await getBankById(bankId);
        if (bank == null) {
          throw ValidationException('Bank not found (id=$bankId).');
        }
        if (bankId != existing.bankId && await _accountHasDependencies(id)) {
          throw const ProtectedEntityException(
            'Cannot reassign an account to another bank after it has financial history. Archive it instead.',
            code: 'account_bank_locked',
          );
        }
      }

      if (name != null && name.trim().isEmpty) {
        throw const ValidationException('Account name cannot be empty.');
      }
      if (accountType != null && !_validAccountTypes.contains(accountType)) {
        throw ValidationException('Invalid account type: $accountType');
      }

      if (currency != null && currency.code != existing.currency) {
        final hasFinancialRecords = await _accountHasCurrencyLockedRecords(id);
        if (hasFinancialRecords) {
          throw const CurrencyMismatchException(
            'Cannot change account currency after transactions, transfers, debt payments, recurring rules, or subscriptions reference it.',
            code: 'account_currency_locked',
          );
        }
      }

      await (_db.update(_db.accounts)..where((a) => a.id.equals(id))).write(
        AccountsCompanion(
          bankId: bankId != null ? Value(bankId) : const Value.absent(),
          name: name != null ? Value(name.trim()) : const Value.absent(),
          accountType: accountType != null
              ? Value(accountType)
              : const Value.absent(),
          currency: currency != null
              ? Value(currency.code)
              : const Value.absent(),
          openingBalanceMinor: openingBalanceMinor != null
              ? Value(openingBalanceMinor)
              : const Value.absent(),
          maskedAccountNumber: clearMaskedAccountNumber
              ? const Value(null)
              : (maskedAccountNumber != null
                    ? Value(_normalizeNullable(maskedAccountNumber))
                    : const Value.absent()),
          accountIdentifier: clearAccountIdentifier
              ? const Value(null)
              : (accountIdentifier != null
                    ? Value(_normalizeNullable(accountIdentifier))
                    : const Value.absent()),
          description: clearDescription
              ? const Value(null)
              : (description != null
                    ? Value(_normalizeNullable(description))
                    : const Value.absent()),
          isActive: isActive != null ? Value(isActive) : const Value.absent(),
          updatedAt: Value(DateTime.now()),
        ),
      );
    });
  }

  Future<void> setAccountActive(int id, bool active) {
    return updateAccount(id: id, isActive: active);
  }

  Future<void> archiveAccount(int id) async {
    final existing = await getAccountById(id);
    if (existing == null) {
      throw ValidationException('Account not found (id=$id).');
    }

    await (_db.update(_db.accounts)..where((a) => a.id.equals(id))).write(
      AccountsCompanion(
        isArchived: const Value(true),
        isActive: const Value(false),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> restoreAccount(int id) async {
    final existing = await getAccountById(id);
    if (existing == null) {
      throw ValidationException('Account not found (id=$id).');
    }

    await (_db.update(_db.accounts)..where((a) => a.id.equals(id))).write(
      AccountsCompanion(
        isArchived: const Value(false),
        isActive: const Value(true),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> updateOpeningBalance({
    required int accountId,
    required int openingBalanceMinor,
    DateTime? openingBalanceDate,
    bool clearOpeningBalanceDate = false,
    required String source,
  }) async {
    if (!_validOpeningBalanceSources.contains(source)) {
      throw ValidationException('Invalid opening balance source: $source');
    }
    if (!clearOpeningBalanceDate) {
      _validateOpeningBalanceDate(openingBalanceDate);
    }

    final existing = await getAccountById(accountId);
    if (existing == null) {
      throw ValidationException('Account not found (id=$accountId).');
    }

    await (_db.update(
      _db.accounts,
    )..where((a) => a.id.equals(accountId))).write(
      AccountsCompanion(
        openingBalanceMinor: Value(openingBalanceMinor),
        openingBalanceDate: clearOpeningBalanceDate
            ? const Value(null)
            : (openingBalanceDate != null
                  ? Value(openingBalanceDate)
                  : const Value.absent()),
        openingBalanceSource: Value(source),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<bool> hasCurrencyLockedRecords(int accountId) {
    return _accountHasCurrencyLockedRecords(accountId);
  }

  Future<bool> hasFinancialHistory(int accountId) {
    return _accountHasDependencies(accountId);
  }

  Future<AccountDeletionImpact> getAccountDeletionImpact(int accountId) async {
    final snapshot = await _balanceService.computeAccountSnapshot(accountId);

    final txCount = await _countRows(
      _db.transactions,
      _db.transactions.accountId.equals(accountId),
    );
    final transferCount = await _countRows(
      _db.transfers,
      _db.transfers.sourceAccountId.equals(accountId) |
          _db.transfers.destinationAccountId.equals(accountId),
    );
    final debtCount = await _countRows(
      _db.debts,
      _db.debts.linkedAccountId.equals(accountId),
    );
    final debtPaymentCount = await _countRows(
      _db.debtPayments,
      _db.debtPayments.accountId.equals(accountId),
    );
    final recurringIncomeCount = await _countRows(
      _db.recurringIncomeRules,
      _db.recurringIncomeRules.accountId.equals(accountId),
    );
    final recurringExpenseCount = await _countRows(
      _db.recurringExpenseRules,
      _db.recurringExpenseRules.accountId.equals(accountId),
    );
    final recurringOccurrenceCount = await _countRows(
      _db.recurringOccurrences,
      _db.recurringOccurrences.accountId.equals(accountId),
    );
    final subscriptionCount = await _countRows(
      _db.subscriptions,
      _db.subscriptions.accountId.equals(accountId),
    );
    final budgetCount = await _countRows(
      _db.budgets,
      _db.budgets.accountId.equals(accountId),
    );
    final savingsGoalCount = await _countRows(
      _db.savingsGoals,
      _db.savingsGoals.linkedAccountId.equals(accountId),
    );
    final statementImportFileCount = await _countRows(
      _db.statementImportFiles,
      _db.statementImportFiles.selectedAccountId.equals(accountId),
    );

    return AccountDeletionImpact(
      transactions: txCount,
      transfers: transferCount,
      debts: debtCount,
      debtPayments: debtPaymentCount,
      recurringRules:
          recurringIncomeCount +
          recurringExpenseCount +
          recurringOccurrenceCount,
      subscriptions: subscriptionCount,
      budgets: budgetCount,
      savingsGoals: savingsGoalCount,
      statementImportFiles: statementImportFileCount,
      currentBalanceMinor: snapshot.currentBalanceMinor,
      openingBalanceMinor: snapshot.account.openingBalanceMinor,
      openingBalanceDate: snapshot.account.openingBalanceDate,
      openingBalanceSource: snapshot.account.openingBalanceSource,
    );
  }

  Future<void> deleteAccount(int id) async {
    await _db.transaction(() async {
      final existing = await getAccountById(id);
      if (existing == null) {
        throw ValidationException('Account not found (id=$id).');
      }

      final impact = await getAccountDeletionImpact(id);
      if (!impact.canDelete) {
        throw ProtectedEntityException(
          impact.hasDependencies
              ? 'Cannot delete account "${existing.name}" because it has linked transactions, transfers, debts, debt payments, recurring rules, subscriptions, budgets, savings goals, or statement imports. Archive or deactivate it instead.'
              : 'Cannot delete account "${existing.name}" because it has a protected opening balance or non-zero balance. Archive or deactivate it instead.',
          code: impact.hasDependencies
              ? 'account_has_records'
              : 'account_has_opening_balance',
        );
      }

      await (_db.update(_db.monitoredBankSenders)
            ..where((s) => s.accountId.equals(id)))
          .write(const MonitoredBankSendersCompanion(accountId: Value(null)));
      await (_db.update(_db.pendingBankSuggestions)
            ..where((s) => s.accountId.equals(id)))
          .write(const PendingBankSuggestionsCompanion(accountId: Value(null)));
      await (_db.delete(_db.accounts)..where((a) => a.id.equals(id))).go();
    });
  }

  // ---------------------------------------------------------------------------
  // Balances & Aggregations (delegated to BalanceService)
  // ---------------------------------------------------------------------------

  Future<int> computeAccountBalanceMinor(int accountId) async {
    final snapshot = await _balanceService.computeAccountSnapshot(accountId);
    return snapshot.currentBalanceMinor;
  }

  Future<List<AccountWithBalance>> getAccountsWithBalances({
    bool activeOnly = false,
  }) async {
    final snapshots = await _balanceService.computeAllSnapshots(
      activeOnly: activeOnly,
    );
    return snapshots.map(_toAccountWithBalance).toList();
  }

  Stream<List<AccountWithBalance>> watchAccountsWithBalances({
    bool activeOnly = false,
  }) {
    return _balanceService
        .watchAllSnapshots(activeOnly: activeOnly)
        .map((snapshots) => snapshots.map(_toAccountWithBalance).toList());
  }

  Stream<List<BankWithAccounts>> watchBanksWithAccounts({
    bool activeOnly = false,
  }) {
    late final StreamController<List<BankWithAccounts>> controller;
    List<Bank>? banks;
    List<AccountBalanceSnapshot>? snapshots;

    final subs = <StreamSubscription<Object?>>[];

    void emitIfReady() {
      if (controller.isClosed) return;
      if (banks == null || snapshots == null) {
        return;
      }

      final accountsByBank = <int, List<AccountWithBalance>>{};
      for (final snapshot in snapshots!) {
        accountsByBank
            .putIfAbsent(snapshot.bank.id, () => [])
            .add(_toAccountWithBalance(snapshot));
      }

      final sortedBanks = [...banks!]
        ..sort((a, b) {
          if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });

      final result = <BankWithAccounts>[];
      for (final bank in sortedBanks) {
        if (activeOnly && !bank.isActive) continue;
        final bankAccts = accountsByBank[bank.id] ?? const [];
        final activeAccts = <AccountWithBalance>[];
        final excludedAccts = <AccountWithBalance>[];
        var activeTotals = const CurrencyTotals();
        var allTotals = const CurrencyTotals();
        for (final acct in bankAccts) {
          allTotals = allTotals.add(acct.currency, acct.currentBalanceMinor);
          if (BalanceService.isActiveNonArchivedAccount(acct.account)) {
            activeAccts.add(acct);
            activeTotals = activeTotals.add(
              acct.currency,
              acct.currentBalanceMinor,
            );
          } else {
            excludedAccts.add(acct);
          }
        }
        result.add(
          BankWithAccounts(
            bank: bank,
            accounts: bankAccts,
            totals: activeTotals,
            activeAccounts: activeAccts,
            inactiveOrArchivedAccounts: excludedAccts,
            allAccountsTotals: allTotals,
          ),
        );
      }

      controller.add(result);
    }

    controller = StreamController<List<BankWithAccounts>>(
      onListen: () {
        subs.add(
          _db.select(_db.banks).watch().listen((data) {
            banks = data;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _balanceService.watchAllSnapshots(activeOnly: activeOnly).listen((
            data,
          ) {
            snapshots = data;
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
  }) {
    return _balanceService.computeTotalsByCurrency(
      bankId: bankId,
      accountId: accountId,
      currency: currency,
      activeOnly: activeOnly,
    );
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  AccountWithBalance _toAccountWithBalance(AccountBalanceSnapshot snapshot) {
    return AccountWithBalance(
      account: snapshot.account,
      bank: snapshot.bank,
      currentBalanceMinor: snapshot.currentBalanceMinor,
    );
  }

  Future<int> _countRows(
    TableInfo<Table, Object?> table,
    Expression<bool> predicate,
  ) async {
    final countExp = countAll();
    final query = _db.selectOnly(table)
      ..addColumns([countExp])
      ..where(predicate);
    final row = await query.getSingle();
    return row.read(countExp) ?? 0;
  }

  Future<bool> _accountHasCurrencyLockedRecords(int accountId) async {
    final tx =
        await (_db.select(_db.transactions)
              ..where((t) => t.accountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    if (tx != null) return true;

    final transfer =
        await (_db.select(_db.transfers)
              ..where(
                (t) =>
                    t.sourceAccountId.equals(accountId) |
                    t.destinationAccountId.equals(accountId),
              )
              ..limit(1))
            .getSingleOrNull();
    if (transfer != null) return true;

    final payment =
        await (_db.select(_db.debtPayments)
              ..where((p) => p.accountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    if (payment != null) return true;

    final recurringIncome =
        await (_db.select(_db.recurringIncomeRules)
              ..where((r) => r.accountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    if (recurringIncome != null) return true;

    final recurringExpense =
        await (_db.select(_db.recurringExpenseRules)
              ..where((r) => r.accountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    if (recurringExpense != null) return true;

    final recurringOccurrence =
        await (_db.select(_db.recurringOccurrences)
              ..where((o) => o.accountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    if (recurringOccurrence != null) return true;

    final subscription =
        await (_db.select(_db.subscriptions)
              ..where((s) => s.accountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    return subscription != null;
  }

  Future<bool> _accountHasDependencies(int accountId) async {
    if (await _accountHasCurrencyLockedRecords(accountId)) return true;

    final linkedDebt =
        await (_db.select(_db.debts)
              ..where((d) => d.linkedAccountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    if (linkedDebt != null) return true;

    final linkedBudget =
        await (_db.select(_db.budgets)
              ..where((b) => b.accountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    if (linkedBudget != null) return true;

    final linkedSavingsGoal =
        await (_db.select(_db.savingsGoals)
              ..where((g) => g.linkedAccountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    if (linkedSavingsGoal != null) return true;

    final linkedStatementFile =
        await (_db.select(_db.statementImportFiles)
              ..where((f) => f.selectedAccountId.equals(accountId))
              ..limit(1))
            .getSingleOrNull();
    return linkedStatementFile != null;
  }

  void _validateOpeningBalanceDate(DateTime? date) {
    if (date == null) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final localDate = date.isUtc ? date.toLocal() : date;
    final effectiveDay = DateTime(
      localDate.year,
      localDate.month,
      localDate.day,
    );
    if (effectiveDay.isAfter(today)) {
      throw const ValidationException(
        'Opening balance effective date cannot be in the future.',
        code: 'future_opening_balance_date',
      );
    }
  }

  String? _normalizeNullable(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
