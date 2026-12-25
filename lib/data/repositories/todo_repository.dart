import 'package:drift/drift.dart';

import '../../core/errors/app_exception.dart';
import '../../core/todo/todo_templates.dart';
import '../database/app_database.dart';

/// Priority levels for personal Todo tasks.
enum TodoPriority {
  low('low', 1),
  medium('medium', 2),
  high('high', 3);

  const TodoPriority(this.value, this.weight);

  final String value;
  final int weight;

  static TodoPriority fromValue(String? raw) {
    return switch (raw) {
      'low' => TodoPriority.low,
      'high' => TodoPriority.high,
      _ => TodoPriority.medium,
    };
  }
}

/// Lifecycle states for personal Todo tasks.
enum TodoStatus {
  pending('pending'),
  inProgress('in_progress'),
  completed('completed'),
  postponed('postponed'),
  cancelled('cancelled');

  const TodoStatus(this.value);

  final String value;

  bool get isTerminal =>
      this == TodoStatus.completed || this == TodoStatus.cancelled;

  static TodoStatus fromValue(String? raw) {
    return switch (raw) {
      'in_progress' => TodoStatus.inProgress,
      'completed' => TodoStatus.completed,
      'postponed' => TodoStatus.postponed,
      'cancelled' => TodoStatus.cancelled,
      _ => TodoStatus.pending,
    };
  }
}

/// Filter views for listing Todo tasks.
enum TodoFilter { today, tomorrow, thisWeek, upcoming, all, completed }

/// Sort orders for listing Todo tasks.
enum TodoSort { priority, dueDate, createdAt }

/// A Todo task paired with its optional category and computed overdue state.
class TodoTaskWithCategory {
  const TodoTaskWithCategory({
    required this.task,
    required this.category,
    required this.isOverdue,
  });

  final TodoTask task;
  final TodoCategory? category;
  final bool isOverdue;
}

/// Aggregated statistics for the Todo dashboard header.
class TodoDashboardSummary {
  const TodoDashboardSummary({
    required this.dueTodayCount,
    required this.completedCount,
    required this.overdueCount,
    required this.inProgressCount,
    required this.upcomingCount,
    required this.totalActiveCount,
    required this.totalCount,
    required this.completionRatio,
  });

  final int dueTodayCount;
  final int completedCount;
  final int overdueCount;
  final int inProgressCount;
  final int upcomingCount;
  final int totalActiveCount;
  final int totalCount;
  final double completionRatio;
}

/// Daily completion and due-count bucket for the 7-day Todo breakdown.
class TodoDailyStat {
  const TodoDailyStat({
    required this.day,
    required this.completedCount,
    required this.dueCount,
  });

  final DateTime day;
  final int completedCount;
  final int dueCount;
}

/// Detailed completion statistics, 7-day breakdown, and recent history for Todo tasks.
class TodoCompletionStats {
  const TodoCompletionStats({
    required this.total,
    required this.completed,
    required this.pending,
    required this.inProgress,
    required this.postponed,
    required this.cancelled,
    required this.overdue,
    required this.completionRate,
    required this.last7Days,
    required this.recentCompleted,
  });

  final int total;
  final int completed;
  final int pending;
  final int inProgress;
  final int postponed;
  final int cancelled;
  final int overdue;
  final double completionRate;
  final List<TodoDailyStat> last7Days;
  final List<TodoTask> recentCompleted;
}

/// Strictly isolated repository for Todo categories, tasks, reusable custom
/// templates, and Todo notification settings. Never touches financial tables.
class TodoRepository {
  TodoRepository(this._db);

  final AppDatabase _db;

  static const Set<String> validPriorities = {'low', 'medium', 'high'};
  static const Set<String> validStatuses = {
    'pending',
    'in_progress',
    'completed',
    'postponed',
    'cancelled',
  };

  static const int _settingsSingletonId = 1;

  // ---------------------------------------------------------------------------
  // Date Helpers
  // ---------------------------------------------------------------------------

  static DateTime dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  static DateTime startOfToday([DateTime? now]) {
    final ref = now ?? DateTime.now();
    return DateTime(ref.year, ref.month, ref.day);
  }

  /// Returns `true` when [task] is still active (not completed/cancelled) and
  /// its calendar due date is strictly before today's calendar date.
  static bool isTaskOverdue(TodoTask task, [DateTime? now]) {
    if (task.dueDate == null) return false;
    if (task.status == TodoStatus.completed.value ||
        task.status == TodoStatus.cancelled.value) {
      return false;
    }
    return dateOnly(task.dueDate!).isBefore(startOfToday(now));
  }

  // ---------------------------------------------------------------------------
  // Categories CRUD
  // ---------------------------------------------------------------------------

  Stream<List<TodoCategory>> watchCategories({bool includeArchived = false}) {
    return _buildCategoryQuery(includeArchived: includeArchived).watch();
  }

  Future<List<TodoCategory>> getCategories({bool includeArchived = false}) {
    return _buildCategoryQuery(includeArchived: includeArchived).get();
  }

  Future<TodoCategory?> getCategoryById(int id) {
    return (_db.select(
      _db.todoCategories,
    )..where((c) => c.id.equals(id))).getSingleOrNull();
  }

  Future<int> createCategory({
    required String nameAr,
    required String nameTr,
    String? customName,
    String iconName = 'checklist',
    String colorHex = '#0F766E',
    int? sortOrder,
  }) async {
    final trimmedAr = nameAr.trim();
    final trimmedTr = nameTr.trim();
    if (trimmedAr.isEmpty || trimmedTr.isEmpty) {
      throw const ValidationException('Todo category names cannot be empty.');
    }
    if (trimmedAr.length > 100 || trimmedTr.length > 100) {
      throw const ValidationException(
        'Todo category names must be at most 100 characters.',
      );
    }

    var nextOrder = sortOrder;
    if (nextOrder == null) {
      final existing = await getCategories(includeArchived: true);
      nextOrder = existing.isEmpty
          ? 1
          : existing.map((c) => c.sortOrder).reduce((a, b) => a > b ? a : b) +
                1;
    }

    final now = DateTime.now();
    return _db
        .into(_db.todoCategories)
        .insert(
          TodoCategoriesCompanion.insert(
            nameAr: trimmedAr,
            nameTr: trimmedTr,
            customName: Value(_normalizeNullable(customName)),
            iconName: Value(
              iconName.trim().isEmpty ? 'checklist' : iconName.trim(),
            ),
            colorHex: Value(
              colorHex.trim().isEmpty ? '#0F766E' : colorHex.trim(),
            ),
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
    String? iconName,
    String? colorHex,
    int? sortOrder,
    bool? isArchived,
  }) async {
    final existing = await getCategoryById(id);
    if (existing == null) {
      throw ValidationException('Todo category not found (id=$id).');
    }

    String? nextNameAr;
    if (nameAr != null) {
      final trimmed = nameAr.trim();
      if (trimmed.isEmpty) {
        throw const ValidationException('Todo category name cannot be empty.');
      }
      if (trimmed.length > 100) {
        throw const ValidationException(
          'Todo category name must be at most 100 characters.',
        );
      }
      nextNameAr = trimmed;
    }

    String? nextNameTr;
    if (nameTr != null) {
      final trimmed = nameTr.trim();
      if (trimmed.isEmpty) {
        throw const ValidationException('Todo category name cannot be empty.');
      }
      if (trimmed.length > 100) {
        throw const ValidationException(
          'Todo category name must be at most 100 characters.',
        );
      }
      nextNameTr = trimmed;
    }

    await (_db.update(_db.todoCategories)..where((c) => c.id.equals(id))).write(
      TodoCategoriesCompanion(
        nameAr: nextNameAr != null ? Value(nextNameAr) : const Value.absent(),
        nameTr: nextNameTr != null ? Value(nextNameTr) : const Value.absent(),
        customName: clearCustomName
            ? const Value(null)
            : (customName != null
                  ? Value(_normalizeNullable(customName))
                  : const Value.absent()),
        iconName: iconName != null && iconName.trim().isNotEmpty
            ? Value(iconName.trim())
            : const Value.absent(),
        colorHex: colorHex != null && colorHex.trim().isNotEmpty
            ? Value(colorHex.trim())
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

  Future<void> setCategoryArchived(int id, bool archived) {
    return updateCategory(id: id, isArchived: archived);
  }

  /// Deletes a category. Any linked tasks are preserved with `categoryId = null`
  /// via the schema's `ON DELETE SET NULL` foreign key constraint.
  Future<void> deleteCategory(int id) async {
    final deleted = await (_db.delete(
      _db.todoCategories,
    )..where((c) => c.id.equals(id))).go();
    if (deleted == 0) {
      throw ValidationException('Todo category not found (id=$id).');
    }
  }

  // ---------------------------------------------------------------------------
  // Tasks CRUD & Lifecycle
  // ---------------------------------------------------------------------------

  Stream<List<TodoTaskWithCategory>> watchTasks({
    TodoFilter filter = TodoFilter.all,
    TodoSort sort = TodoSort.priority,
    int? categoryId,
    String? searchQuery,
    DateTime? now,
  }) {
    final query = _buildJoinedTaskQuery(categoryId: categoryId);
    return query.watch().map(
      (rows) => _mapFilterAndSortTasks(
        rows,
        filter: filter,
        sort: sort,
        searchQuery: searchQuery,
        now: now,
      ),
    );
  }

  Future<List<TodoTaskWithCategory>> getTasks({
    TodoFilter filter = TodoFilter.all,
    TodoSort sort = TodoSort.priority,
    int? categoryId,
    String? searchQuery,
    DateTime? now,
  }) async {
    final rows = await _buildJoinedTaskQuery(categoryId: categoryId).get();
    return _mapFilterAndSortTasks(
      rows,
      filter: filter,
      sort: sort,
      searchQuery: searchQuery,
      now: now,
    );
  }

  Future<TodoTask?> getTaskById(int id) {
    return (_db.select(
      _db.todoTasks,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Stream<TodoTask?> watchTaskById(int id) {
    return (_db.select(
      _db.todoTasks,
    )..where((t) => t.id.equals(id))).watchSingleOrNull();
  }

  Future<int> createTask({
    required String title,
    String? description,
    int? categoryId,
    String? customCategory,
    TodoPriority priority = TodoPriority.medium,
    TodoStatus status = TodoStatus.pending,
    DateTime? dueDate,
    DateTime? reminderAt,
    String? notes,
  }) async {
    final trimmedTitle = title.trim();
    if (trimmedTitle.isEmpty) {
      throw const ValidationException('Task title cannot be empty.');
    }
    if (trimmedTitle.length > 200) {
      throw const ValidationException(
        'Task title must be at most 200 characters.',
      );
    }
    if (categoryId != null) {
      final category = await getCategoryById(categoryId);
      if (category == null) {
        throw ValidationException('Todo category not found (id=$categoryId).');
      }
    }

    final now = DateTime.now();
    return _db
        .into(_db.todoTasks)
        .insert(
          TodoTasksCompanion.insert(
            title: trimmedTitle,
            description: Value(_normalizeNullable(description)),
            categoryId: Value(categoryId),
            customCategory: Value(_normalizeNullable(customCategory)),
            priority: Value(priority.value),
            status: Value(status.value),
            dueDate: Value(dueDate),
            reminderAt: Value(reminderAt),
            completedAt: Value(status == TodoStatus.completed ? now : null),
            notes: Value(_normalizeNullable(notes)),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> updateTask({
    required int id,
    String? title,
    String? description,
    bool clearDescription = false,
    int? categoryId,
    bool clearCategory = false,
    String? customCategory,
    bool clearCustomCategory = false,
    TodoPriority? priority,
    TodoStatus? status,
    DateTime? dueDate,
    bool clearDueDate = false,
    DateTime? reminderAt,
    bool clearReminder = false,
    String? notes,
    bool clearNotes = false,
  }) async {
    final existing = await getTaskById(id);
    if (existing == null) {
      throw ValidationException('Todo task not found (id=$id).');
    }

    String? nextTitle;
    if (title != null) {
      final trimmed = title.trim();
      if (trimmed.isEmpty) {
        throw const ValidationException('Task title cannot be empty.');
      }
      if (trimmed.length > 200) {
        throw const ValidationException(
          'Task title must be at most 200 characters.',
        );
      }
      nextTitle = trimmed;
    }

    if (!clearCategory && categoryId != null) {
      final category = await getCategoryById(categoryId);
      if (category == null) {
        throw ValidationException('Todo category not found (id=$categoryId).');
      }
    }

    final now = DateTime.now();
    Value<DateTime?> nextCompletedAt = const Value.absent();
    if (status != null) {
      if (status == TodoStatus.completed) {
        nextCompletedAt = Value(existing.completedAt ?? now);
      } else {
        nextCompletedAt = const Value(null);
      }
    }

    await (_db.update(_db.todoTasks)..where((t) => t.id.equals(id))).write(
      TodoTasksCompanion(
        title: nextTitle != null ? Value(nextTitle) : const Value.absent(),
        description: clearDescription
            ? const Value(null)
            : (description != null
                  ? Value(_normalizeNullable(description))
                  : const Value.absent()),
        categoryId: clearCategory
            ? const Value(null)
            : (categoryId != null ? Value(categoryId) : const Value.absent()),
        customCategory: clearCustomCategory
            ? const Value(null)
            : (customCategory != null
                  ? Value(_normalizeNullable(customCategory))
                  : const Value.absent()),
        priority: priority != null
            ? Value(priority.value)
            : const Value.absent(),
        status: status != null ? Value(status.value) : const Value.absent(),
        dueDate: clearDueDate
            ? const Value(null)
            : (dueDate != null ? Value(dueDate) : const Value.absent()),
        reminderAt: clearReminder
            ? const Value(null)
            : (reminderAt != null ? Value(reminderAt) : const Value.absent()),
        completedAt: nextCompletedAt,
        notes: clearNotes
            ? const Value(null)
            : (notes != null
                  ? Value(_normalizeNullable(notes))
                  : const Value.absent()),
        updatedAt: Value(now),
      ),
    );
  }

  Future<void> completeTask(int id) async {
    final existing = await getTaskById(id);
    if (existing == null) {
      throw ValidationException('Todo task not found (id=$id).');
    }
    final now = DateTime.now();
    await (_db.update(_db.todoTasks)..where((t) => t.id.equals(id))).write(
      TodoTasksCompanion(
        status: Value(TodoStatus.completed.value),
        completedAt: Value(now),
        updatedAt: Value(now),
      ),
    );
  }

  Future<void> reopenTask(int id) async {
    final existing = await getTaskById(id);
    if (existing == null) {
      throw ValidationException('Todo task not found (id=$id).');
    }
    final now = DateTime.now();
    await (_db.update(_db.todoTasks)..where((t) => t.id.equals(id))).write(
      TodoTasksCompanion(
        status: Value(TodoStatus.pending.value),
        completedAt: const Value(null),
        updatedAt: Value(now),
      ),
    );
  }

  Future<void> setTaskStatus(int id, TodoStatus status) async {
    final existing = await getTaskById(id);
    if (existing == null) {
      throw ValidationException('Todo task not found (id=$id).');
    }
    final now = DateTime.now();
    await (_db.update(_db.todoTasks)..where((t) => t.id.equals(id))).write(
      TodoTasksCompanion(
        status: Value(status.value),
        completedAt: Value(status == TodoStatus.completed ? now : null),
        updatedAt: Value(now),
      ),
    );
  }

  Future<void> postponeTask(
    int id,
    DateTime newDueDate, {
    DateTime? newReminderAt,
    bool clearReminder = false,
  }) async {
    final existing = await getTaskById(id);
    if (existing == null) {
      throw ValidationException('Todo task not found (id=$id).');
    }
    final now = DateTime.now();
    await (_db.update(_db.todoTasks)..where((t) => t.id.equals(id))).write(
      TodoTasksCompanion(
        status: Value(TodoStatus.postponed.value),
        dueDate: Value(newDueDate),
        reminderAt: clearReminder
            ? const Value(null)
            : (newReminderAt != null
                  ? Value(newReminderAt)
                  : const Value.absent()),
        completedAt: const Value(null),
        updatedAt: Value(now),
      ),
    );
  }

  Future<void> deleteTask(int id) async {
    final deleted = await (_db.delete(
      _db.todoTasks,
    )..where((t) => t.id.equals(id))).go();
    if (deleted == 0) {
      throw ValidationException('Todo task not found (id=$id).');
    }
  }

  // ---------------------------------------------------------------------------
  // Notification Settings & Custom Reusable Templates
  // ---------------------------------------------------------------------------

  Future<TodoNotificationSetting> getNotificationSettings() async {
    final existing = await (_db.select(
      _db.todoNotificationSettings,
    )..where((s) => s.id.equals(_settingsSingletonId))).getSingleOrNull();
    if (existing != null) return existing;

    await _db
        .into(_db.todoNotificationSettings)
        .insert(
          TodoNotificationSettingsCompanion.insert(
            id: const Value(_settingsSingletonId),
            updatedAt: Value(DateTime.now()),
          ),
          mode: InsertMode.insertOrIgnore,
        );
    return (_db.select(
      _db.todoNotificationSettings,
    )..where((s) => s.id.equals(_settingsSingletonId))).getSingle();
  }

  Stream<TodoNotificationSetting> watchNotificationSettings() {
    return (_db.select(_db.todoNotificationSettings)
          ..where((s) => s.id.equals(_settingsSingletonId)))
        .watchSingleOrNull()
        .asyncMap((row) async => row ?? await getNotificationSettings());
  }

  Future<void> updateNotificationSettings({
    bool? remindersEnabled,
    bool? upcomingEnabled,
    int? upcomingMinutesBefore,
    bool? overdueEnabled,
    int? overdueNotifyHour,
    int? overdueNotifyMinute,
    String? customTemplatesJson,
  }) async {
    if (upcomingMinutesBefore != null && upcomingMinutesBefore < 0) {
      throw const ValidationException(
        'Upcoming reminder minutes cannot be negative.',
      );
    }
    if (overdueNotifyHour != null &&
        (overdueNotifyHour < 0 || overdueNotifyHour > 23)) {
      throw ValidationException(
        'Overdue notification hour must be between 0 and 23 (got $overdueNotifyHour).',
      );
    }
    if (overdueNotifyMinute != null &&
        (overdueNotifyMinute < 0 || overdueNotifyMinute > 59)) {
      throw ValidationException(
        'Overdue notification minute must be between 0 and 59 (got $overdueNotifyMinute).',
      );
    }

    await getNotificationSettings();

    await (_db.update(
      _db.todoNotificationSettings,
    )..where((s) => s.id.equals(_settingsSingletonId))).write(
      TodoNotificationSettingsCompanion(
        remindersEnabled: remindersEnabled != null
            ? Value(remindersEnabled)
            : const Value.absent(),
        upcomingEnabled: upcomingEnabled != null
            ? Value(upcomingEnabled)
            : const Value.absent(),
        upcomingMinutesBefore: upcomingMinutesBefore != null
            ? Value(upcomingMinutesBefore)
            : const Value.absent(),
        overdueEnabled: overdueEnabled != null
            ? Value(overdueEnabled)
            : const Value.absent(),
        overdueNotifyHour: overdueNotifyHour != null
            ? Value(overdueNotifyHour)
            : const Value.absent(),
        overdueNotifyMinute: overdueNotifyMinute != null
            ? Value(overdueNotifyMinute)
            : const Value.absent(),
        customTemplatesJson: customTemplatesJson != null
            ? Value(customTemplatesJson)
            : const Value.absent(),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<List<TodoTemplateItem>> getCustomTemplates() async {
    final settings = await getNotificationSettings();
    return TodoTemplateItem.decodeCustomList(settings.customTemplatesJson);
  }

  Future<void> addCustomTemplate(TodoTemplateItem item) async {
    final trimmedId = item.id.trim();
    final trimmedAr = item.titleAr.trim();
    final trimmedTr = item.titleTr.trim();
    if (trimmedId.isEmpty) {
      throw const ValidationException('Template id cannot be empty.');
    }
    if (trimmedAr.isEmpty && trimmedTr.isEmpty) {
      throw const ValidationException('Template title cannot be empty.');
    }

    final normalizedPriority = validPriorities.contains(item.defaultPriority)
        ? item.defaultPriority
        : TodoPriority.medium.value;
    final normalized = TodoTemplateItem(
      id: trimmedId,
      categoryKey: item.categoryKey.trim().isEmpty
          ? 'other'
          : item.categoryKey.trim(),
      titleAr: trimmedAr.isEmpty ? trimmedTr : trimmedAr,
      titleTr: trimmedTr.isEmpty ? trimmedAr : trimmedTr,
      descriptionAr: _normalizeNullable(item.descriptionAr),
      descriptionTr: _normalizeNullable(item.descriptionTr),
      defaultPriority: normalizedPriority,
      isCustom: true,
    );

    final current = await getCustomTemplates();
    final updated = [...current.where((t) => t.id != trimmedId), normalized];
    await updateNotificationSettings(
      customTemplatesJson: TodoTemplateItem.encodeCustomList(updated),
    );
  }

  Future<void> removeCustomTemplate(String id) async {
    final current = await getCustomTemplates();
    final updated = current.where((t) => t.id != id).toList();
    if (updated.length == current.length) return;
    await updateNotificationSettings(
      customTemplatesJson: TodoTemplateItem.encodeCustomList(updated),
    );
  }

  // ---------------------------------------------------------------------------
  // Dashboard Summary
  // ---------------------------------------------------------------------------

  Future<TodoDashboardSummary> getDashboardSummary([DateTime? now]) async {
    final tasks = await _db.select(_db.todoTasks).get();
    return _computeDashboardSummary(tasks, now);
  }

  Stream<TodoDashboardSummary> watchDashboardSummary([DateTime? now]) {
    return _db
        .select(_db.todoTasks)
        .watch()
        .map((tasks) => _computeDashboardSummary(tasks, now));
  }

  /// Computes completion statistics, a 7-day weekly breakdown (oldest to
  /// newest, ending today), and recent completed history without touching any
  /// financial tables.
  Future<TodoCompletionStats> getCompletionStatistics({
    DateTime? referenceNow,
  }) async {
    final tasks = await _db.select(_db.todoTasks).get();
    final refNow = referenceNow ?? DateTime.now();
    final today = startOfToday(refNow);

    var completed = 0;
    var pending = 0;
    var inProgress = 0;
    var postponed = 0;
    var cancelled = 0;
    var overdue = 0;

    final completedByDay = <DateTime, int>{};
    final dueByDay = <DateTime, int>{};
    final completedTasks = <TodoTask>[];

    for (final task in tasks) {
      final status = TodoStatus.fromValue(task.status);
      switch (status) {
        case TodoStatus.completed:
          completed++;
          completedTasks.add(task);
          final doneDay = dateOnly(task.completedAt ?? task.updatedAt);
          completedByDay[doneDay] = (completedByDay[doneDay] ?? 0) + 1;
        case TodoStatus.pending:
          pending++;
        case TodoStatus.inProgress:
          inProgress++;
        case TodoStatus.postponed:
          postponed++;
        case TodoStatus.cancelled:
          cancelled++;
      }

      if (isTaskOverdue(task, refNow)) {
        overdue++;
      }

      if (task.dueDate != null) {
        final dueDay = dateOnly(task.dueDate!);
        dueByDay[dueDay] = (dueByDay[dueDay] ?? 0) + 1;
      }
    }

    final total = tasks.length;
    final denominator = total - cancelled;
    final completionRate = denominator <= 0
        ? 0.0
        : (completed / denominator).clamp(0.0, 1.0);

    final last7Days = List<TodoDailyStat>.generate(7, (index) {
      final day = DateTime(today.year, today.month, today.day - (6 - index));
      return TodoDailyStat(
        day: day,
        completedCount: completedByDay[day] ?? 0,
        dueCount: dueByDay[day] ?? 0,
      );
    });

    completedTasks.sort((a, b) {
      final aTime = a.completedAt ?? a.updatedAt;
      final bTime = b.completedAt ?? b.updatedAt;
      final cmp = bTime.compareTo(aTime);
      if (cmp != 0) return cmp;
      return b.id.compareTo(a.id);
    });
    final recentCompleted = completedTasks.take(20).toList(growable: false);

    return TodoCompletionStats(
      total: total,
      completed: completed,
      pending: pending,
      inProgress: inProgress,
      postponed: postponed,
      cancelled: cancelled,
      overdue: overdue,
      completionRate: completionRate,
      last7Days: last7Days,
      recentCompleted: recentCompleted,
    );
  }

  // ---------------------------------------------------------------------------
  // Internal Query & Mapping Helpers
  // ---------------------------------------------------------------------------

  SimpleSelectStatement<$TodoCategoriesTable, TodoCategory>
  _buildCategoryQuery({required bool includeArchived}) {
    final query = _db.select(_db.todoCategories);
    if (!includeArchived) {
      query.where((c) => c.isArchived.equals(false));
    }
    query.orderBy([
      (c) => OrderingTerm.asc(c.sortOrder),
      (c) => OrderingTerm.asc(c.id),
    ]);
    return query;
  }

  JoinedSelectStatement<HasResultSet, dynamic> _buildJoinedTaskQuery({
    int? categoryId,
  }) {
    final query = _db.select(_db.todoTasks).join([
      leftOuterJoin(
        _db.todoCategories,
        _db.todoCategories.id.equalsExp(_db.todoTasks.categoryId),
      ),
    ]);
    if (categoryId != null) {
      query.where(_db.todoTasks.categoryId.equals(categoryId));
    }
    return query;
  }

  List<TodoTaskWithCategory> _mapFilterAndSortTasks(
    List<TypedResult> rows, {
    required TodoFilter filter,
    required TodoSort sort,
    String? searchQuery,
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    final today = startOfToday(refNow);
    final tomorrow = today.add(const Duration(days: 1));
    final weekEnd = today.add(const Duration(days: 6));
    final query = searchQuery?.trim().toLowerCase();

    final results = <TodoTaskWithCategory>[];
    for (final row in rows) {
      final task = row.readTable(_db.todoTasks);
      final category = row.readTableOrNull(_db.todoCategories);
      final status = TodoStatus.fromValue(task.status);
      final dueDay = task.dueDate != null ? dateOnly(task.dueDate!) : null;

      final matchesFilter = switch (filter) {
        TodoFilter.today =>
          !status.isTerminal && dueDay != null && dueDay == today,
        TodoFilter.tomorrow =>
          !status.isTerminal && dueDay != null && dueDay == tomorrow,
        TodoFilter.thisWeek =>
          !status.isTerminal &&
              dueDay != null &&
              !dueDay.isBefore(today) &&
              !dueDay.isAfter(weekEnd),
        TodoFilter.upcoming =>
          !status.isTerminal && dueDay != null && dueDay.isAfter(today),
        TodoFilter.completed => status == TodoStatus.completed,
        TodoFilter.all => true,
      };
      if (!matchesFilter) continue;

      if (query != null && query.isNotEmpty) {
        final haystack = [
          task.title,
          task.description ?? '',
          task.notes ?? '',
          task.customCategory ?? '',
          category?.nameAr ?? '',
          category?.nameTr ?? '',
          category?.customName ?? '',
        ].join(' ').toLowerCase();
        if (!haystack.contains(query)) continue;
      }

      results.add(
        TodoTaskWithCategory(
          task: task,
          category: category,
          isOverdue: isTaskOverdue(task, refNow),
        ),
      );
    }

    results.sort((a, b) => _compareTasks(a.task, b.task, sort));
    return results;
  }

  int _compareTasks(TodoTask a, TodoTask b, TodoSort sort) {
    switch (sort) {
      case TodoSort.priority:
        final weightCmp = TodoPriority.fromValue(
          b.priority,
        ).weight.compareTo(TodoPriority.fromValue(a.priority).weight);
        if (weightCmp != 0) return weightCmp;
        final dueCmp = _compareDueDatesAsc(a.dueDate, b.dueDate);
        if (dueCmp != 0) return dueCmp;
        final createdCmp = b.createdAt.compareTo(a.createdAt);
        if (createdCmp != 0) return createdCmp;
        return b.id.compareTo(a.id);

      case TodoSort.dueDate:
        final dueCmp = _compareDueDatesAsc(a.dueDate, b.dueDate);
        if (dueCmp != 0) return dueCmp;
        final weightCmp = TodoPriority.fromValue(
          b.priority,
        ).weight.compareTo(TodoPriority.fromValue(a.priority).weight);
        if (weightCmp != 0) return weightCmp;
        final createdCmp = b.createdAt.compareTo(a.createdAt);
        if (createdCmp != 0) return createdCmp;
        return b.id.compareTo(a.id);

      case TodoSort.createdAt:
        final createdCmp = b.createdAt.compareTo(a.createdAt);
        if (createdCmp != 0) return createdCmp;
        return b.id.compareTo(a.id);
    }
  }

  int _compareDueDatesAsc(DateTime? a, DateTime? b) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return a.compareTo(b);
  }

  TodoDashboardSummary _computeDashboardSummary(
    List<TodoTask> tasks,
    DateTime? now,
  ) {
    final refNow = now ?? DateTime.now();
    final today = startOfToday(refNow);

    var dueTodayCount = 0;
    var completedCount = 0;
    var cancelledCount = 0;
    var overdueCount = 0;
    var inProgressCount = 0;
    var upcomingCount = 0;
    var totalActiveCount = 0;

    for (final task in tasks) {
      final status = TodoStatus.fromValue(task.status);
      if (status == TodoStatus.completed) {
        completedCount++;
        continue;
      }
      if (status == TodoStatus.cancelled) {
        cancelledCount++;
        continue;
      }

      totalActiveCount++;
      if (status == TodoStatus.inProgress) {
        inProgressCount++;
      }

      final due = task.dueDate;
      if (due != null) {
        final dueDay = dateOnly(due);
        if (dueDay.isBefore(today)) {
          overdueCount++;
        } else if (dueDay == today) {
          dueTodayCount++;
        } else {
          upcomingCount++;
        }
      }
    }

    final totalCount = tasks.length;
    final denominator = totalCount - cancelledCount;
    final completionRatio = denominator <= 0
        ? 0.0
        : (completedCount / denominator).clamp(0.0, 1.0);

    return TodoDashboardSummary(
      dueTodayCount: dueTodayCount,
      completedCount: completedCount,
      overdueCount: overdueCount,
      inProgressCount: inProgressCount,
      upcomingCount: upcomingCount,
      totalActiveCount: totalActiveCount,
      totalCount: totalCount,
      completionRatio: completionRatio,
    );
  }

  String? _normalizeNullable(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
