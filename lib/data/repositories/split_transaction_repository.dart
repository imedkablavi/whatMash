import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../database/app_database.dart';

class SplitAllocationInput {
  const SplitAllocationInput({
    required this.categoryId,
    required this.amountMinor,
    this.notes,
  });

  final int categoryId;
  final int amountMinor;
  final String? notes;
}

/// Manages child category allocations for split transactions.
///
/// Invariants:
/// - Only `income` and `expense` transactions can be split.
/// - `debt_repayment`, `debt_collection`, and any other type are rejected.
/// - Every child allocation amount must be strictly positive (`> 0`).
/// - The sum of child allocations must equal the parent transaction's
///   `amountMinor` exactly.
/// - The parent transaction remains the single authoritative balance row.
class SplitTransactionRepository {
  SplitTransactionRepository(this._db);

  final AppDatabase _db;

  static const Set<String> _supportedTypes = {'expense', 'income'};
  static const int _sqliteBatchSize = 900;

  Future<void> saveAllocations({
    required int transactionId,
    required List<SplitAllocationInput> allocations,
  }) async {
    if (allocations.isEmpty) {
      throw const ValidationException(
        'At least one split allocation is required.',
        code: 'split_empty',
      );
    }

    var totalAllocated = 0;
    for (final alloc in allocations) {
      if (alloc.amountMinor <= 0) {
        throw const ValidationException(
          'Split allocation amount must be greater than zero.',
          code: 'split_invalid_amount',
        );
      }
      totalAllocated += alloc.amountMinor;
    }

    await _db.transaction(() async {
      final parent = await (_db.select(
        _db.transactions,
      )..where((t) => t.id.equals(transactionId))).getSingleOrNull();
      if (parent == null) {
        throw ValidationException(
          'Transaction not found (id=$transactionId).',
          code: 'transaction_not_found',
        );
      }

      if (!_supportedTypes.contains(parent.type)) {
        throw ValidationException(
          'Cannot split transaction of type "${parent.type}". Only income and expense transactions can be split.',
          code: 'split_unsupported_type',
        );
      }

      if (totalAllocated != parent.amountMinor) {
        throw ValidationException(
          'Split allocations sum ($totalAllocated) does not match transaction amount (${parent.amountMinor}).',
          code: 'split_mismatch',
        );
      }

      // Ensure currency is a strictly supported code matching parent.
      final parentCurrency = CurrencyCode.fromCode(parent.currency);

      final uniqueCategoryIds = allocations.map((a) => a.categoryId).toSet();
      final existingCategories = await _fetchExistingCategoryIds(
        uniqueCategoryIds,
      );
      for (final categoryId in uniqueCategoryIds) {
        if (!existingCategories.contains(categoryId)) {
          throw ValidationException(
            'Category not found (id=$categoryId).',
            code: 'split_invalid_category',
          );
        }
      }

      await (_db.delete(
        _db.transactionAllocations,
      )..where((a) => a.transactionId.equals(transactionId))).go();

      final now = DateTime.now();
      await _db.batch((batch) {
        batch.insertAll(
          _db.transactionAllocations,
          allocations
              .map(
                (alloc) => TransactionAllocationsCompanion.insert(
                  transactionId: transactionId,
                  categoryId: alloc.categoryId,
                  amountMinor: alloc.amountMinor,
                  currency: parentCurrency.code,
                  notes: Value(_normalizeNullable(alloc.notes)),
                  createdAt: Value(now),
                  updatedAt: Value(now),
                ),
              )
              .toList(),
        );
      });
    });
  }

  Future<int> clearAllocations(int transactionId) {
    return (_db.delete(
      _db.transactionAllocations,
    )..where((a) => a.transactionId.equals(transactionId))).go();
  }

  Future<List<TransactionAllocation>> getAllocationsForTransaction(
    int transactionId,
  ) {
    return (_db.select(_db.transactionAllocations)
          ..where((a) => a.transactionId.equals(transactionId))
          ..orderBy([(a) => OrderingTerm.asc(a.id)]))
        .get();
  }

  Stream<List<TransactionAllocation>> watchAllocationsForTransaction(
    int transactionId,
  ) {
    return (_db.select(_db.transactionAllocations)
          ..where((a) => a.transactionId.equals(transactionId))
          ..orderBy([(a) => OrderingTerm.asc(a.id)]))
        .watch();
  }

  Future<Map<int, List<TransactionAllocation>>> getAllocationsByTransactionIds(
    Iterable<int> ids,
  ) async {
    final uniqueIds = ids.toSet().toList();
    if (uniqueIds.isEmpty) return const {};

    final result = <int, List<TransactionAllocation>>{};
    for (var i = 0; i < uniqueIds.length; i += _sqliteBatchSize) {
      final end = (i + _sqliteBatchSize < uniqueIds.length)
          ? i + _sqliteBatchSize
          : uniqueIds.length;
      final chunk = uniqueIds.sublist(i, end);
      final rows =
          await (_db.select(_db.transactionAllocations)
                ..where((a) => a.transactionId.isIn(chunk))
                ..orderBy([
                  (a) => OrderingTerm.asc(a.transactionId),
                  (a) => OrderingTerm.asc(a.id),
                ]))
              .get();
      for (final row in rows) {
        result
            .putIfAbsent(row.transactionId, () => <TransactionAllocation>[])
            .add(row);
      }
    }
    return result;
  }

  Future<Map<int, int>> getSplitCountsByTransactionIds(
    Iterable<int> ids,
  ) async {
    final uniqueIds = ids.toSet().toList();
    if (uniqueIds.isEmpty) return const {};

    final counts = <int, int>{};
    final countExpr = _db.transactionAllocations.id.count();
    for (var i = 0; i < uniqueIds.length; i += _sqliteBatchSize) {
      final end = (i + _sqliteBatchSize < uniqueIds.length)
          ? i + _sqliteBatchSize
          : uniqueIds.length;
      final chunk = uniqueIds.sublist(i, end);
      final query = _db.selectOnly(_db.transactionAllocations)
        ..addColumns([_db.transactionAllocations.transactionId, countExpr])
        ..where(_db.transactionAllocations.transactionId.isIn(chunk))
        ..groupBy([_db.transactionAllocations.transactionId]);
      final rows = await query.get();
      for (final row in rows) {
        final txId = row.read(_db.transactionAllocations.transactionId);
        final count = row.read(countExpr);
        if (txId != null && count != null && count > 0) {
          counts[txId] = count;
        }
      }
    }
    return counts;
  }

  Future<Set<int>> _fetchExistingCategoryIds(Set<int> ids) async {
    if (ids.isEmpty) return const {};
    final idList = ids.toList();
    final found = <int>{};
    for (var i = 0; i < idList.length; i += _sqliteBatchSize) {
      final end = (i + _sqliteBatchSize < idList.length)
          ? i + _sqliteBatchSize
          : idList.length;
      final chunk = idList.sublist(i, end);
      final query = _db.selectOnly(_db.categories)
        ..addColumns([_db.categories.id])
        ..where(_db.categories.id.isIn(chunk));
      final rows = await query.get();
      for (final row in rows) {
        final id = row.read(_db.categories.id);
        if (id != null) found.add(id);
      }
    }
    return found;
  }

  String? _normalizeNullable(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }
}
