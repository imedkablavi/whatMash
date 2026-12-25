import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../database/app_database.dart';

class CategoryBudgetProgress {
  const CategoryBudgetProgress({
    required this.category,
    required this.spentMinor,
    required this.budgetMinor,
    required this.budgetCurrency,
    required this.progress,
    required this.isOverBudget,
  });

  final Category category;
  final int spentMinor;
  final int? budgetMinor;
  final CurrencyCode budgetCurrency;
  final double progress;
  final bool isOverBudget;
}

class CategoryRepository {
  CategoryRepository(this._db);

  final AppDatabase _db;

  static const Set<String> _validKinds = {'expense', 'income'};

  Stream<List<Category>> watchCategories({
    String? kind,
    bool includeArchived = false,
  }) {
    final query = _buildCategoryQuery(
      kind: kind,
      includeArchived: includeArchived,
    );
    return query.watch();
  }

  Future<List<Category>> getCategories({
    String? kind,
    bool includeArchived = false,
  }) {
    final query = _buildCategoryQuery(
      kind: kind,
      includeArchived: includeArchived,
    );
    return query.get();
  }

  Future<Category?> getCategoryById(int id) {
    return (_db.select(
      _db.categories,
    )..where((c) => c.id.equals(id))).getSingleOrNull();
  }

  Future<int> createCategory({
    required String nameAr,
    required String nameTr,
    String? customName,
    String kind = 'expense',
    String iconName = 'category',
    String colorHex = '#0F766E',
    String? description,
    int? monthlyBudgetMinor,
    CurrencyCode budgetCurrency = CurrencyCode.tryCurrency,
    int? sortOrder,
  }) async {
    final trimmedAr = nameAr.trim();
    final trimmedTr = nameTr.trim();
    if (trimmedAr.isEmpty || trimmedTr.isEmpty) {
      throw const ValidationException('Category names cannot be empty.');
    }
    if (!_validKinds.contains(kind)) {
      throw ValidationException('Invalid category kind: $kind');
    }
    if (monthlyBudgetMinor != null && monthlyBudgetMinor < 0) {
      throw const ValidationException('Monthly budget cannot be negative.');
    }

    var nextOrder = sortOrder;
    if (nextOrder == null) {
      final existing = await getCategories(kind: kind, includeArchived: true);
      nextOrder = existing.isEmpty
          ? 1
          : existing.map((c) => c.sortOrder).reduce((a, b) => a > b ? a : b) +
                1;
    }

    final now = DateTime.now();
    return _db
        .into(_db.categories)
        .insert(
          CategoriesCompanion.insert(
            nameAr: trimmedAr,
            nameTr: trimmedTr,
            customName: Value(_normalizeNullable(customName)),
            kind: Value(kind),
            iconName: Value(
              iconName.trim().isEmpty ? 'category' : iconName.trim(),
            ),
            colorHex: Value(
              colorHex.trim().isEmpty ? '#0F766E' : colorHex.trim(),
            ),
            description: Value(_normalizeNullable(description)),
            monthlyBudgetMinor: Value(monthlyBudgetMinor),
            budgetCurrency: Value(budgetCurrency.code),
            sortOrder: Value(nextOrder),
            isArchived: const Value(false),
            isSystem: const Value(false),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> updateCategory({
    required int id,
    String? nameAr,
    String? nameTr,
    String? customName,
    bool clearCustomName = false,
    String? kind,
    String? iconName,
    String? colorHex,
    String? description,
    bool clearDescription = false,
    int? monthlyBudgetMinor,
    bool clearMonthlyBudget = false,
    CurrencyCode? budgetCurrency,
    int? sortOrder,
    bool? isArchived,
  }) async {
    final existing = await getCategoryById(id);
    if (existing == null) {
      throw ValidationException('Category not found (id=$id).');
    }
    if (nameAr != null && nameAr.trim().isEmpty) {
      throw const ValidationException('Arabic category name cannot be empty.');
    }
    if (nameTr != null && nameTr.trim().isEmpty) {
      throw const ValidationException('Turkish category name cannot be empty.');
    }
    if (kind != null && !_validKinds.contains(kind)) {
      throw ValidationException('Invalid category kind: $kind');
    }
    if (monthlyBudgetMinor != null && monthlyBudgetMinor < 0) {
      throw const ValidationException('Monthly budget cannot be negative.');
    }

    await (_db.update(_db.categories)..where((c) => c.id.equals(id))).write(
      CategoriesCompanion(
        nameAr: nameAr != null ? Value(nameAr.trim()) : const Value.absent(),
        nameTr: nameTr != null ? Value(nameTr.trim()) : const Value.absent(),
        customName: clearCustomName
            ? const Value(null)
            : (customName != null
                  ? Value(_normalizeNullable(customName))
                  : const Value.absent()),
        kind: kind != null ? Value(kind) : const Value.absent(),
        iconName: iconName != null
            ? Value(iconName.trim())
            : const Value.absent(),
        colorHex: colorHex != null
            ? Value(colorHex.trim())
            : const Value.absent(),
        description: clearDescription
            ? const Value(null)
            : (description != null
                  ? Value(_normalizeNullable(description))
                  : const Value.absent()),
        monthlyBudgetMinor: clearMonthlyBudget
            ? const Value(null)
            : (monthlyBudgetMinor != null
                  ? Value(monthlyBudgetMinor)
                  : const Value.absent()),
        budgetCurrency: budgetCurrency != null
            ? Value(budgetCurrency.code)
            : const Value.absent(),
        sortOrder: sortOrder != null ? Value(sortOrder) : const Value.absent(),
        isArchived: isArchived != null
            ? Value(isArchived)
            : const Value.absent(),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> renameCategory(int id, String customName) {
    final trimmed = customName.trim();
    return updateCategory(
      id: id,
      customName: trimmed.isEmpty ? null : trimmed,
      clearCustomName: trimmed.isEmpty,
    );
  }

  Future<void> reorderCategories(List<int> orderedIds) async {
    final now = DateTime.now();
    await _db.transaction(() async {
      for (var i = 0; i < orderedIds.length; i++) {
        await (_db.update(
          _db.categories,
        )..where((c) => c.id.equals(orderedIds[i]))).write(
          CategoriesCompanion(sortOrder: Value(i + 1), updatedAt: Value(now)),
        );
      }
    });
  }

  /// Archives or unarchives a category without ever deleting historical transactions.
  Future<void> setArchived(int id, bool archived) {
    return updateCategory(id: id, isArchived: archived);
  }

  Future<List<CategoryBudgetProgress>> getBudgetProgress({
    required int year,
    required int month,
    CurrencyCode? currency,
  }) async {
    if (month < 1 || month > 12) {
      throw ValidationException('Invalid month: $month');
    }

    final monthStart = DateTime(year, month, 1);
    final nextMonthStart = month == 12
        ? DateTime(year + 1, 1, 1)
        : DateTime(year, month + 1, 1);

    final cats = await getCategories(kind: 'expense', includeArchived: false);
    final filteredCats = currency == null
        ? cats
        : cats.where((c) => c.budgetCurrency == currency.code).toList();

    final txs =
        await (_db.select(_db.transactions)..where(
              (t) =>
                  t.type.equals('expense') &
                  t.date.isBiggerOrEqualValue(monthStart) &
                  t.date.isSmallerThanValue(nextMonthStart),
            ))
            .get();

    final spentByCatAndCurrency = <(int, String), int>{};
    for (final tx in txs) {
      final catId = tx.categoryId;
      if (catId == null) continue;
      final key = (catId, tx.currency);
      spentByCatAndCurrency.update(
        key,
        (value) => value + tx.amountMinor,
        ifAbsent: () => tx.amountMinor,
      );
    }

    return filteredCats.map((cat) {
      final budgetCurr = CurrencyCode.fromCode(cat.budgetCurrency);
      final spent = spentByCatAndCurrency[(cat.id, budgetCurr.code)] ?? 0;
      final budget = cat.monthlyBudgetMinor;
      final progress = (budget != null && budget > 0) ? spent / budget : 0.0;
      final isOverBudget = budget != null && budget > 0 && spent > budget;

      return CategoryBudgetProgress(
        category: cat,
        spentMinor: spent,
        budgetMinor: budget,
        budgetCurrency: budgetCurr,
        progress: progress,
        isOverBudget: isOverBudget,
      );
    }).toList();
  }

  SimpleSelectStatement<$CategoriesTable, Category> _buildCategoryQuery({
    String? kind,
    bool includeArchived = false,
  }) {
    final query = _db.select(_db.categories)
      ..orderBy([
        (c) => OrderingTerm.asc(c.isArchived),
        (c) => OrderingTerm.asc(c.sortOrder),
        (c) => OrderingTerm.asc(c.id),
      ]);

    if (kind != null) {
      query.where((c) => c.kind.equals(kind));
    }
    if (!includeArchived) {
      query.where((c) => c.isArchived.equals(false));
    }
    return query;
  }

  String? _normalizeNullable(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
