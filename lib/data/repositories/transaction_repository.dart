import 'dart:async';

import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../database/app_database.dart';

class TransactionFilter {
  const TransactionFilter({
    this.startDate,
    this.endDate,
    this.bankId,
    this.accountId,
    this.currency,
    this.categoryId,
    this.type,
    this.searchQuery,
    this.includeVoided = true,
  });

  final DateTime? startDate;
  final DateTime? endDate;
  final int? bankId;
  final int? accountId;
  final CurrencyCode? currency;
  final int? categoryId;
  final String? type;
  final String? searchQuery;
  final bool includeVoided;
}

class ActivityEntry {
  const ActivityEntry._({
    required this.isTransfer,
    required this.date,
    required this.createdAt,
    required this.description,
    this.transaction,
    this.transfer,
    this.accountName,
    this.bankName,
    this.category,
    this.sourceAccountName,
    this.sourceBankName,
    this.destinationAccountName,
    this.destinationBankName,
  });

  factory ActivityEntry.fromTransaction({
    required Transaction transaction,
    required String accountName,
    required String bankName,
    Category? category,
  }) {
    return ActivityEntry._(
      isTransfer: false,
      date: transaction.date,
      createdAt: transaction.createdAt,
      description: transaction.description,
      transaction: transaction,
      accountName: accountName,
      bankName: bankName,
      category: category,
    );
  }

  factory ActivityEntry.fromTransfer({
    required Transfer transfer,
    required String sourceAccountName,
    required String sourceBankName,
    required String destinationAccountName,
    required String destinationBankName,
  }) {
    return ActivityEntry._(
      isTransfer: true,
      date: transfer.date,
      createdAt: transfer.createdAt,
      description: transfer.description,
      transfer: transfer,
      sourceAccountName: sourceAccountName,
      sourceBankName: sourceBankName,
      destinationAccountName: destinationAccountName,
      destinationBankName: destinationBankName,
    );
  }

  final bool isTransfer;
  final DateTime date;
  final DateTime createdAt;
  final String description;

  final Transaction? transaction;
  final Transfer? transfer;

  final String? accountName;
  final String? bankName;
  final Category? category;

  final String? sourceAccountName;
  final String? sourceBankName;
  final String? destinationAccountName;
  final String? destinationBankName;

  int get id => isTransfer ? transfer!.id : transaction!.id;
  String get entryType => isTransfer ? 'transfer' : transaction!.type;
}

class TransactionRepository {
  TransactionRepository(this._db);

  final AppDatabase _db;

  static const Set<String> _protectedTypes = {
    'debt_repayment',
    'debt_collection',
  };

  static const Set<String> _validSources = {
    'manual',
    'reminder',
    'sms_suggestion',
    'notification_suggestion',
    'debt_payment',
    'recurring_auto',
    'recurring_confirmed',
    'subscription_auto',
    'subscription_confirmed',
    'statement_import',
  };

  // ---------------------------------------------------------------------------
  // Income & Expense
  // ---------------------------------------------------------------------------

  Future<int> addIncome({
    required int accountId,
    required int amountMinor,
    required CurrencyCode currency,
    required DateTime date,
    int? categoryId,
    String description = '',
    String? notes,
    String? reference,
    String source = 'manual',
    String? dedupeKey,
  }) {
    return _insertTransaction(
      type: 'income',
      accountId: accountId,
      amountMinor: amountMinor,
      currency: currency,
      date: date,
      categoryId: categoryId,
      description: description,
      notes: notes,
      reference: reference,
      source: source,
      dedupeKey: dedupeKey,
    );
  }

  Future<int> addExpense({
    required int accountId,
    required int amountMinor,
    required CurrencyCode currency,
    required DateTime date,
    int? categoryId,
    String description = '',
    String? notes,
    String? reference,
    String source = 'manual',
    String? dedupeKey,
  }) {
    return _insertTransaction(
      type: 'expense',
      accountId: accountId,
      amountMinor: amountMinor,
      currency: currency,
      date: date,
      categoryId: categoryId,
      description: description,
      notes: notes,
      reference: reference,
      source: source,
      dedupeKey: dedupeKey,
    );
  }

  Future<int> _insertTransaction({
    required String type,
    required int accountId,
    required int amountMinor,
    required CurrencyCode currency,
    required DateTime date,
    int? categoryId,
    String description = '',
    String? notes,
    String? reference,
    String source = 'manual',
    String? dedupeKey,
  }) async {
    if (amountMinor <= 0) {
      throw const ValidationException('Amount must be greater than zero.');
    }
    if (!_validSources.contains(source)) {
      throw ValidationException('Invalid transaction source: $source');
    }

    return _db.transaction(() async {
      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException('Account not found (id=$accountId).');
      }
      if (account.currency != currency.code) {
        throw CurrencyMismatchException(
          'Transaction currency (${currency.code}) does not match account currency (${account.currency}).',
        );
      }

      if (categoryId != null) {
        final category = await (_db.select(
          _db.categories,
        )..where((c) => c.id.equals(categoryId))).getSingleOrNull();
        if (category == null) {
          throw ValidationException('Category not found (id=$categoryId).');
        }
      }

      final normalizedKey = _normalizeNullable(dedupeKey);
      if (normalizedKey != null) {
        final duplicate = await (_db.select(
          _db.transactions,
        )..where((t) => t.dedupeKey.equals(normalizedKey))).getSingleOrNull();
        if (duplicate != null) {
          throw const DuplicateOperationException(
            'A transaction with this deduplication key already exists.',
          );
        }
      }

      final now = DateTime.now();
      return _db
          .into(_db.transactions)
          .insert(
            TransactionsCompanion.insert(
              type: type,
              accountId: accountId,
              categoryId: Value(categoryId),
              amountMinor: amountMinor,
              currency: currency.code,
              description: Value(description.trim()),
              date: date,
              notes: Value(_normalizeNullable(notes)),
              reference: Value(_normalizeNullable(reference)),
              source: Value(source),
              dedupeKey: Value(normalizedKey),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
    });
  }

  Future<void> updateTransaction({
    required int id,
    int? accountId,
    int? categoryId,
    bool clearCategory = false,
    int? amountMinor,
    CurrencyCode? currency,
    String? description,
    DateTime? date,
    String? notes,
    bool clearNotes = false,
    String? reference,
    bool clearReference = false,
  }) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.transactions,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Transaction not found (id=$id).');
      }
      if (_protectedTypes.contains(existing.type)) {
        throw const ProtectedEntityException(
          'Debt repayment and collection transactions must be managed through the debt audit trail.',
          code: 'protected_debt_transaction',
        );
      }

      final effectiveAccountId = accountId ?? existing.accountId;
      final effectiveCurrency =
          currency ?? CurrencyCode.fromCode(existing.currency);
      final effectiveAmount = amountMinor ?? existing.amountMinor;

      if (effectiveAmount <= 0) {
        throw const ValidationException('Amount must be greater than zero.');
      }

      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(effectiveAccountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException(
          'Account not found (id=$effectiveAccountId).',
        );
      }
      if (account.currency != effectiveCurrency.code) {
        throw CurrencyMismatchException(
          'Transaction currency (${effectiveCurrency.code}) does not match account currency (${account.currency}).',
        );
      }

      if (categoryId != null) {
        final category = await (_db.select(
          _db.categories,
        )..where((c) => c.id.equals(categoryId))).getSingleOrNull();
        if (category == null) {
          throw ValidationException('Category not found (id=$categoryId).');
        }
      }

      await (_db.update(_db.transactions)..where((t) => t.id.equals(id))).write(
        TransactionsCompanion(
          accountId: Value(effectiveAccountId),
          categoryId: clearCategory
              ? const Value(null)
              : (categoryId != null ? Value(categoryId) : const Value.absent()),
          amountMinor: Value(effectiveAmount),
          currency: Value(effectiveCurrency.code),
          description: description != null
              ? Value(description.trim())
              : const Value.absent(),
          date: date != null ? Value(date) : const Value.absent(),
          notes: clearNotes
              ? const Value(null)
              : (notes != null
                    ? Value(_normalizeNullable(notes))
                    : const Value.absent()),
          reference: clearReference
              ? const Value(null)
              : (reference != null
                    ? Value(_normalizeNullable(reference))
                    : const Value.absent()),
          updatedAt: Value(DateTime.now()),
        ),
      );
    });
  }

  Future<void> deleteTransaction(int id) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.transactions,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Transaction not found (id=$id).');
      }
      if (_protectedTypes.contains(existing.type)) {
        throw const ProtectedEntityException(
          'Debt repayment and collection transactions cannot be deleted directly. Manage them from the debt record.',
          code: 'protected_debt_transaction',
        );
      }

      await (_db.update(
        _db.pendingBankSuggestions,
      )..where((s) => s.resolvedTransactionId.equals(id))).write(
        const PendingBankSuggestionsCompanion(
          resolvedTransactionId: Value(null),
        ),
      );

      await (_db.delete(_db.transactions)..where((t) => t.id.equals(id))).go();
    });
  }

  /// Marks a transaction as voided while preserving full ledger history.
  ///
  /// Voided transactions are excluded from balances and reports.
  Future<void> voidTransaction(int id, {required String reason}) async {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw const ValidationException('Void reason cannot be empty.');
    }

    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.transactions,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Transaction not found (id=$id).');
      }
      if (existing.isVoided) {
        throw ValidationException(
          'Transaction is already voided (id=$id).',
          code: 'already_voided',
        );
      }
      if (_protectedTypes.contains(existing.type)) {
        throw const ProtectedEntityException(
          'Debt repayment and collection transactions cannot be voided directly. Manage them from the debt audit trail.',
          code: 'protected_debt_transaction',
        );
      }

      final now = DateTime.now();
      await (_db.update(_db.transactions)..where((t) => t.id.equals(id))).write(
        TransactionsCompanion(
          isVoided: const Value(true),
          voidedAt: Value(now),
          voidReason: Value(trimmedReason),
          // Release the unique dedupeKey slot while keeping the original key
          // traceable so a legitimate re-import is never blocked at SQL level.
          dedupeKey: existing.dedupeKey != null
              ? Value('${existing.dedupeKey}__voided_${existing.id}')
              : const Value.absent(),
          updatedAt: Value(now),
        ),
      );
    });
  }

  /// Inserts an opposing-type (`income` <-> `expense`) linked reversal
  /// transaction while keeping the original ledger entry intact.
  Future<int> createReversalTransaction(
    int id, {
    required String reason,
  }) async {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw const ValidationException('Reversal reason cannot be empty.');
    }

    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.transactions,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Transaction not found (id=$id).');
      }
      if (_protectedTypes.contains(existing.type)) {
        throw const ProtectedEntityException(
          'Debt repayment and collection transactions cannot be reversed directly. Manage them from the debt audit trail.',
          code: 'protected_debt_transaction',
        );
      }
      if (existing.isVoided) {
        throw ValidationException(
          'Cannot reverse a voided transaction (id=$id).',
          code: 'transaction_voided',
        );
      }

      final opposingType = switch (existing.type) {
        'income' => 'expense',
        'expense' => 'income',
        _ => throw ValidationException(
          'Unsupported transaction type for reversal: ${existing.type}',
        ),
      };

      final now = DateTime.now();
      final reversalDesc = existing.description.isEmpty
          ? 'Reversal #$id'
          : 'Reversal: ${existing.description}';

      return _db
          .into(_db.transactions)
          .insert(
            TransactionsCompanion.insert(
              type: opposingType,
              accountId: existing.accountId,
              categoryId: Value(existing.categoryId),
              amountMinor: existing.amountMinor,
              currency: existing.currency,
              description: Value(reversalDesc),
              date: now,
              notes: Value('Reversal of #$id: $trimmedReason'),
              reference: Value(existing.reference),
              source: const Value('manual'),
              reversalOfTransactionId: Value(id),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
    });
  }

  // ---------------------------------------------------------------------------
  // Transfers (Strictly isolated from transactions table)
  // ---------------------------------------------------------------------------

  Future<int> addTransfer({
    required int sourceAccountId,
    required int destinationAccountId,
    required int sourceAmountMinor,
    required int destinationAmountMinor,
    double? exchangeRate,
    required DateTime date,
    String description = '',
    String? notes,
    String? reference,
  }) async {
    return _db.transaction(() async {
      final validated = await _validateTransfer(
        sourceAccountId: sourceAccountId,
        destinationAccountId: destinationAccountId,
        sourceAmountMinor: sourceAmountMinor,
        destinationAmountMinor: destinationAmountMinor,
        exchangeRate: exchangeRate,
      );

      final now = DateTime.now();
      return _db
          .into(_db.transfers)
          .insert(
            TransfersCompanion.insert(
              sourceAccountId: sourceAccountId,
              destinationAccountId: destinationAccountId,
              sourceAmountMinor: sourceAmountMinor,
              sourceCurrency: validated.sourceCurrency.code,
              destinationAmountMinor: destinationAmountMinor,
              destinationCurrency: validated.destinationCurrency.code,
              exchangeRate: Value(validated.exchangeRate),
              description: Value(description.trim()),
              date: date,
              notes: Value(_normalizeNullable(notes)),
              reference: Value(_normalizeNullable(reference)),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
    });
  }

  Future<void> updateTransfer({
    required int id,
    int? sourceAccountId,
    int? destinationAccountId,
    int? sourceAmountMinor,
    int? destinationAmountMinor,
    double? exchangeRate,
    DateTime? date,
    String? description,
    String? notes,
    bool clearNotes = false,
    String? reference,
    bool clearReference = false,
  }) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.transfers,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Transfer not found (id=$id).');
      }

      final effSourceId = sourceAccountId ?? existing.sourceAccountId;
      final effDestId = destinationAccountId ?? existing.destinationAccountId;
      final effSourceAmt = sourceAmountMinor ?? existing.sourceAmountMinor;
      final effDestAmt =
          destinationAmountMinor ?? existing.destinationAmountMinor;
      final effRate = exchangeRate ?? existing.exchangeRate;

      final validated = await _validateTransfer(
        sourceAccountId: effSourceId,
        destinationAccountId: effDestId,
        sourceAmountMinor: effSourceAmt,
        destinationAmountMinor: effDestAmt,
        exchangeRate: effRate,
      );

      await (_db.update(_db.transfers)..where((t) => t.id.equals(id))).write(
        TransfersCompanion(
          sourceAccountId: Value(effSourceId),
          destinationAccountId: Value(effDestId),
          sourceAmountMinor: Value(effSourceAmt),
          sourceCurrency: Value(validated.sourceCurrency.code),
          destinationAmountMinor: Value(effDestAmt),
          destinationCurrency: Value(validated.destinationCurrency.code),
          exchangeRate: Value(validated.exchangeRate),
          description: description != null
              ? Value(description.trim())
              : const Value.absent(),
          date: date != null ? Value(date) : const Value.absent(),
          notes: clearNotes
              ? const Value(null)
              : (notes != null
                    ? Value(_normalizeNullable(notes))
                    : const Value.absent()),
          reference: clearReference
              ? const Value(null)
              : (reference != null
                    ? Value(_normalizeNullable(reference))
                    : const Value.absent()),
          updatedAt: Value(DateTime.now()),
        ),
      );
    });
  }

  Future<void> deleteTransfer(int id) async {
    final deleted = await (_db.delete(
      _db.transfers,
    )..where((t) => t.id.equals(id))).go();
    if (deleted == 0) {
      throw ValidationException('Transfer not found (id=$id).');
    }
  }

  // ---------------------------------------------------------------------------
  // Queries & Activity Feed
  // ---------------------------------------------------------------------------

  Future<List<Transaction>> getTransactions({TransactionFilter? filter}) async {
    final allTxs =
        await (_db.select(_db.transactions)..orderBy([
              (t) => OrderingTerm.desc(t.date),
              (t) => OrderingTerm.desc(t.id),
            ]))
            .get();
    if (filter == null) return allTxs;

    final accounts = await _db.select(_db.accounts).get();
    final categories = await _db.select(_db.categories).get();
    final accountMap = {for (final a in accounts) a.id: a};
    final categoryMap = {for (final c in categories) c.id: c};

    return allTxs
        .where(
          (tx) =>
              _matchesTransactionFilter(tx, filter, accountMap, categoryMap),
        )
        .toList();
  }

  Future<List<Transfer>> getTransfers({TransactionFilter? filter}) async {
    final allTransfers =
        await (_db.select(_db.transfers)..orderBy([
              (t) => OrderingTerm.desc(t.date),
              (t) => OrderingTerm.desc(t.id),
            ]))
            .get();
    if (filter == null) return allTransfers;

    if (filter.categoryId != null) return const [];
    if (filter.type != null && filter.type != 'transfer') return const [];

    final accounts = await _db.select(_db.accounts).get();
    final accountMap = {for (final a in accounts) a.id: a};

    return allTransfers
        .where((tr) => _matchesTransferFilter(tr, filter, accountMap))
        .toList();
  }

  Future<List<ActivityEntry>> getActivityFeed({
    TransactionFilter? filter,
  }) async {
    final banks = await _db.select(_db.banks).get();
    final accounts = await _db.select(_db.accounts).get();
    final categories = await _db.select(_db.categories).get();
    final txs = await _db.select(_db.transactions).get();
    final transfers = await _db.select(_db.transfers).get();

    return _buildActivityFeed(
      banks: banks,
      accounts: accounts,
      categories: categories,
      transactions: txs,
      transfers: transfers,
      filter: filter,
    );
  }

  Stream<List<ActivityEntry>> watchActivityFeed({TransactionFilter? filter}) {
    late final StreamController<List<ActivityEntry>> controller;
    List<Bank>? banks;
    List<Account>? accounts;
    List<Category>? categories;
    List<Transaction>? transactions;
    List<Transfer>? transfers;

    final subs = <StreamSubscription<Object?>>[];

    void emitIfReady() {
      if (controller.isClosed) return;
      if (banks == null ||
          accounts == null ||
          categories == null ||
          transactions == null ||
          transfers == null) {
        return;
      }
      controller.add(
        _buildActivityFeed(
          banks: banks!,
          accounts: accounts!,
          categories: categories!,
          transactions: transactions!,
          transfers: transfers!,
          filter: filter,
        ),
      );
    }

    controller = StreamController<List<ActivityEntry>>(
      onListen: () {
        subs.add(
          _db.select(_db.banks).watch().listen((d) {
            banks = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.accounts).watch().listen((d) {
            accounts = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.categories).watch().listen((d) {
            categories = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.transactions).watch().listen((d) {
            transactions = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.transfers).watch().listen((d) {
            transfers = d;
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

  /// Counts strictly ordinary `income` and `expense` transactions.
  /// Transfers, `debt_repayment`, and `debt_collection` are excluded.
  Future<({CurrencyTotals income, CurrencyTotals expense})>
  computePeriodIncomeExpense({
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

    final txs = await getTransactions(filter: effectiveFilter);
    var income = const CurrencyTotals();
    var expense = const CurrencyTotals();

    for (final tx in txs) {
      if (tx.isVoided) continue;
      final curr = CurrencyCode.fromCode(tx.currency);
      if (tx.type == 'income') {
        income = income.add(curr, tx.amountMinor);
      } else if (tx.type == 'expense') {
        expense = expense.add(curr, tx.amountMinor);
      }
    }

    return (income: income, expense: expense);
  }

  // ---------------------------------------------------------------------------
  // Internal Helpers
  // ---------------------------------------------------------------------------

  Future<
    ({
      CurrencyCode sourceCurrency,
      CurrencyCode destinationCurrency,
      double exchangeRate,
    })
  >
  _validateTransfer({
    required int sourceAccountId,
    required int destinationAccountId,
    required int sourceAmountMinor,
    required int destinationAmountMinor,
    required double? exchangeRate,
  }) async {
    if (sourceAccountId == destinationAccountId) {
      throw const ValidationException(
        'Source and destination accounts must be different.',
      );
    }
    if (sourceAmountMinor <= 0 || destinationAmountMinor <= 0) {
      throw const ValidationException(
        'Transfer amounts must be greater than zero.',
      );
    }

    final sourceAccount = await (_db.select(
      _db.accounts,
    )..where((a) => a.id.equals(sourceAccountId))).getSingleOrNull();
    if (sourceAccount == null) {
      throw ValidationException(
        'Source account not found (id=$sourceAccountId).',
      );
    }

    final destAccount = await (_db.select(
      _db.accounts,
    )..where((a) => a.id.equals(destinationAccountId))).getSingleOrNull();
    if (destAccount == null) {
      throw ValidationException(
        'Destination account not found (id=$destinationAccountId).',
      );
    }

    final sourceCurr = CurrencyCode.fromCode(sourceAccount.currency);
    final destCurr = CurrencyCode.fromCode(destAccount.currency);

    if (sourceCurr == destCurr) {
      if (sourceAmountMinor != destinationAmountMinor) {
        throw const ValidationException(
          'Same-currency transfer requires equal source and destination amounts.',
        );
      }
      return (
        sourceCurrency: sourceCurr,
        destinationCurrency: destCurr,
        exchangeRate: 1.0,
      );
    }

    if (exchangeRate == null || exchangeRate <= 0 || !exchangeRate.isFinite) {
      throw const ValidationException(
        'Cross-currency transfer requires an explicit positive exchange rate.',
      );
    }

    return (
      sourceCurrency: sourceCurr,
      destinationCurrency: destCurr,
      exchangeRate: exchangeRate,
    );
  }

  List<ActivityEntry> _buildActivityFeed({
    required List<Bank> banks,
    required List<Account> accounts,
    required List<Category> categories,
    required List<Transaction> transactions,
    required List<Transfer> transfers,
    TransactionFilter? filter,
  }) {
    final bankMap = {for (final b in banks) b.id: b};
    final accountMap = {for (final a in accounts) a.id: a};
    final categoryMap = {for (final c in categories) c.id: c};

    final entries = <ActivityEntry>[];

    for (final tx in transactions) {
      if (filter != null &&
          !_matchesTransactionFilter(tx, filter, accountMap, categoryMap)) {
        continue;
      }
      final account = accountMap[tx.accountId];
      final bank = account != null ? bankMap[account.bankId] : null;
      entries.add(
        ActivityEntry.fromTransaction(
          transaction: tx,
          accountName: account?.name ?? '',
          bankName: bank?.name ?? '',
          category: tx.categoryId != null ? categoryMap[tx.categoryId!] : null,
        ),
      );
    }

    final includeTransfers =
        filter == null ||
        (filter.categoryId == null &&
            (filter.type == null || filter.type == 'transfer'));

    if (includeTransfers) {
      for (final tr in transfers) {
        if (filter != null && !_matchesTransferFilter(tr, filter, accountMap)) {
          continue;
        }
        final srcAcc = accountMap[tr.sourceAccountId];
        final dstAcc = accountMap[tr.destinationAccountId];
        final srcBank = srcAcc != null ? bankMap[srcAcc.bankId] : null;
        final dstBank = dstAcc != null ? bankMap[dstAcc.bankId] : null;
        entries.add(
          ActivityEntry.fromTransfer(
            transfer: tr,
            sourceAccountName: srcAcc?.name ?? '',
            sourceBankName: srcBank?.name ?? '',
            destinationAccountName: dstAcc?.name ?? '',
            destinationBankName: dstBank?.name ?? '',
          ),
        );
      }
    }

    entries.sort((a, b) {
      final dateCmp = b.date.compareTo(a.date);
      if (dateCmp != 0) return dateCmp;
      final createdCmp = b.createdAt.compareTo(a.createdAt);
      if (createdCmp != 0) return createdCmp;
      return b.id.compareTo(a.id);
    });

    return entries;
  }

  bool _matchesTransactionFilter(
    Transaction tx,
    TransactionFilter filter,
    Map<int, Account> accountMap,
    Map<int, Category> categoryMap,
  ) {
    if (!filter.includeVoided && tx.isVoided) {
      return false;
    }
    if (filter.startDate != null && tx.date.isBefore(filter.startDate!)) {
      return false;
    }
    if (filter.endDate != null && tx.date.isAfter(filter.endDate!)) {
      return false;
    }
    if (filter.accountId != null && tx.accountId != filter.accountId) {
      return false;
    }
    if (filter.bankId != null) {
      final account = accountMap[tx.accountId];
      if (account == null || account.bankId != filter.bankId) return false;
    }
    if (filter.currency != null && tx.currency != filter.currency!.code) {
      return false;
    }
    if (filter.categoryId != null && tx.categoryId != filter.categoryId) {
      return false;
    }
    if (filter.type != null && tx.type != filter.type) {
      return false;
    }
    final q = filter.searchQuery?.trim().toLowerCase();
    if (q != null && q.isNotEmpty) {
      final cat = tx.categoryId != null ? categoryMap[tx.categoryId!] : null;
      final account = accountMap[tx.accountId];
      final haystack = [
        tx.description,
        tx.notes ?? '',
        tx.reference ?? '',
        account?.name ?? '',
        cat?.nameAr ?? '',
        cat?.nameTr ?? '',
        cat?.customName ?? '',
      ].join(' ').toLowerCase();
      if (!haystack.contains(q)) return false;
    }
    return true;
  }

  bool _matchesTransferFilter(
    Transfer tr,
    TransactionFilter filter,
    Map<int, Account> accountMap,
  ) {
    if (filter.startDate != null && tr.date.isBefore(filter.startDate!)) {
      return false;
    }
    if (filter.endDate != null && tr.date.isAfter(filter.endDate!)) {
      return false;
    }
    if (filter.accountId != null &&
        tr.sourceAccountId != filter.accountId &&
        tr.destinationAccountId != filter.accountId) {
      return false;
    }
    if (filter.bankId != null) {
      final src = accountMap[tr.sourceAccountId];
      final dst = accountMap[tr.destinationAccountId];
      if (src?.bankId != filter.bankId && dst?.bankId != filter.bankId) {
        return false;
      }
    }
    if (filter.currency != null &&
        tr.sourceCurrency != filter.currency!.code &&
        tr.destinationCurrency != filter.currency!.code) {
      return false;
    }
    final q = filter.searchQuery?.trim().toLowerCase();
    if (q != null && q.isNotEmpty) {
      final src = accountMap[tr.sourceAccountId];
      final dst = accountMap[tr.destinationAccountId];
      final haystack = [
        tr.description,
        tr.notes ?? '',
        tr.reference ?? '',
        src?.name ?? '',
        dst?.name ?? '',
      ].join(' ').toLowerCase();
      if (!haystack.contains(q)) return false;
    }
    return true;
  }

  String? _normalizeNullable(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
