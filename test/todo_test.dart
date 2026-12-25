import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart'
    show OpeningDetails, QueryExecutorUser, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:timezone/timezone.dart' as tz;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/core/todo/todo_templates.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/todo_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/providers/app_providers.dart';
import 'package:whatmash/router/app_router.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/native_bridge_service.dart';
import 'package:whatmash/services/notification_service.dart';

class _FakeTodoBridge extends NativeBridgeService {
  bool notificationGranted = true;
  bool exactAlarmAllowed = true;
  int sdkInt = 34;

  @override
  Future<String> getDeviceTimezone() async => 'UTC';

  @override
  Future<bool> isNotificationPermissionGranted() async => notificationGranted;

  @override
  Future<bool> canScheduleExactAlarms() async => exactAlarmAllowed;

  @override
  Future<int> getAndroidSdkInt() async => sdkInt;
}

class _ScheduledTodoCall {
  const _ScheduledTodoCall({
    required this.id,
    required this.title,
    required this.body,
    required this.scheduledDate,
    required this.channelId,
    required this.channelName,
    required this.payload,
    required this.useExactAlarm,
    this.matchDateTimeComponents,
  });

  final int id;
  final String title;
  final String body;
  final tz.TZDateTime scheduledDate;
  final String channelId;
  final String channelName;
  final String payload;
  final bool useExactAlarm;
  final DateTimeComponents? matchDateTimeComponents;
}

class _FakeTodoNotificationAdapter implements NotificationClientAdapter {
  final List<_ScheduledTodoCall> scheduled = [];
  final List<int> cancelledIds = [];
  int cancelAllCount = 0;

  @override
  Future<void> initialize({
    required void Function(String payload) onTap,
  }) async {}

  @override
  Future<void> cancelAll() async {
    cancelAllCount++;
    scheduled.clear();
  }

  @override
  Future<void> cancelNotification(int id) async {
    cancelledIds.add(id);
    scheduled.removeWhere((c) => c.id == id);
  }

  @override
  Future<void> scheduleNotification({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required String channelId,
    required String channelName,
    required String payload,
    required bool useExactAlarm,
    List<AndroidNotificationAction> actions = const [],
    DateTimeComponents? matchDateTimeComponents,
  }) async {
    scheduled.add(
      _ScheduledTodoCall(
        id: id,
        title: title,
        body: body,
        scheduledDate: scheduledDate,
        channelId: channelId,
        channelName: channelName,
        payload: payload,
        useExactAlarm: useExactAlarm,
        matchDateTimeComponents: matchDateTimeComponents,
      ),
    );
  }

  @override
  Future<void> showImmediate({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required String payload,
    List<AndroidNotificationAction> actions = const [],
  }) async {}
}

class _V3RawUser implements QueryExecutorUser {
  const _V3RawUser();

  @override
  int get schemaVersion => 3;

  @override
  Future<void> beforeOpen(dynamic executor, OpeningDetails details) async {}
}

dynamic _canonicalize(dynamic value) {
  if (value is Map) {
    final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
    return {for (final k in sortedKeys) k: _canonicalize(value[k])};
  }
  if (value is List) return value.map(_canonicalize).toList();
  return value;
}

String _sha256Checksum(Map<String, List<Map<String, dynamic>>> data) {
  return crypto.sha256
      .convert(utf8.encode(jsonEncode(_canonicalize(data))))
      .toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Todo Repository — Tasks, Templates, Categories & Summary', () {
    late AppDatabase db;
    late TodoRepository todoRepo;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      todoRepo = TodoRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'Scenario 1: Create custom task validates non-empty title and persists all fields',
      () async {
        await expectLater(
          () => todoRepo.createTask(title: ''),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          () => todoRepo.createTask(title: '   \t\n  '),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          () => todoRepo.createTask(title: 'a' * 201),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          () => todoRepo.createTask(title: 'Orphan cat', categoryId: 99999),
          throwsA(isA<ValidationException>()),
        );

        final cats = await todoRepo.getCategories();
        expect(cats, hasLength(10));
        final workCat = cats.firstWhere((c) => c.nameTr == 'İş');
        final due = DateTime(2026, 6, 15, 18, 0);
        final reminder = DateTime(2026, 6, 15, 17, 0);

        final id = await todoRepo.createTask(
          title: '  Prepare sprint demo  ',
          description: 'Include backup validation metrics',
          categoryId: workCat.id,
          customCategory: 'QA',
          priority: TodoPriority.high,
          status: TodoStatus.pending,
          dueDate: due,
          reminderAt: reminder,
          notes: 'Check Arabic RTL screenshots',
        );

        final saved = (await todoRepo.getTaskById(id))!;
        expect(saved.title, 'Prepare sprint demo');
        expect(saved.description, 'Include backup validation metrics');
        expect(saved.categoryId, workCat.id);
        expect(saved.customCategory, 'QA');
        expect(saved.priority, 'high');
        expect(saved.status, 'pending');
        expect(saved.dueDate, due);
        expect(saved.reminderAt, reminder);
        expect(saved.completedAt, isNull);
        expect(saved.notes, 'Check Arabic RTL screenshots');
      },
    );

    test(
      'Scenario 2: Quick suggestion templates pre-fill without auto-inserting tasks',
      () async {
        final cats = await todoRepo.getCategories();
        final progCat = cats.firstWhere((c) => c.nameAr == 'برمجة');
        final key = TodoBuiltInTemplates.categoryKeyForNames(
          progCat.nameAr,
          progCat.nameTr,
        );
        expect(key, 'programming');

        final templates = TodoBuiltInTemplates.forCategoryKey(key);
        expect(templates, isNotEmpty);
        expect(templates.every((t) => t.categoryKey == 'programming'), isTrue);

        // Reading templates MUST NOT create any task rows automatically.
        expect(await todoRepo.getTasks(), isEmpty);
        expect(await db.select(db.todoTasks).get(), isEmpty);

        // Explicitly create a task from the selected suggestion template.
        final chosen = templates.first;
        final taskId = await todoRepo.createTask(
          title: chosen.localizedTitle(false),
          description: chosen.localizedDescription(false),
          categoryId: progCat.id,
          priority: TodoPriority.fromValue(chosen.defaultPriority),
        );
        final saved = (await todoRepo.getTaskById(taskId))!;
        expect(saved.title, chosen.titleAr);
        expect(saved.priority, chosen.defaultPriority);
        expect(saved.categoryId, progCat.id);
        expect(await todoRepo.getTasks(), hasLength(1));

        // Turkish localization check & fallback for 'other'
        expect(chosen.localizedTitle(true), chosen.titleTr);
        expect(
          TodoBuiltInTemplates.forCategoryKey('other').length,
          TodoBuiltInTemplates.all.length,
        );
      },
    );

    test('Scenario 3: Custom reusable templates CRUD and validation', () async {
      expect(await todoRepo.getCustomTemplates(), isEmpty);

      await expectLater(
        () => todoRepo.addCustomTemplate(
          const TodoTemplateItem(
            id: '  ',
            categoryKey: 'work',
            titleAr: 'اختبار',
            titleTr: 'Test',
          ),
        ),
        throwsA(isA<ValidationException>()),
      );
      await expectLater(
        () => todoRepo.addCustomTemplate(
          const TodoTemplateItem(
            id: 'empty_titles',
            categoryKey: 'work',
            titleAr: '',
            titleTr: '  ',
          ),
        ),
        throwsA(isA<ValidationException>()),
      );

      await todoRepo.addCustomTemplate(
        const TodoTemplateItem(
          id: 'custom_backup',
          categoryKey: 'programming',
          titleAr: 'فحص النسخة الاحتياطية',
          titleTr: 'Yedek kontrolü yap',
          descriptionAr: 'التحقق من ملف JSON المشفر',
          descriptionTr: 'Şifreli JSON dosyasını doğrula',
          defaultPriority: 'high',
        ),
      );
      await todoRepo.addCustomTemplate(
        const TodoTemplateItem(
          id: 'custom_ar_only',
          categoryKey: 'personal',
          titleAr: 'قراءة أذكار الصباح',
          titleTr: '',
          defaultPriority: 'invalid_priority_normalizes_to_medium',
        ),
      );

      var custom = await todoRepo.getCustomTemplates();
      expect(custom, hasLength(2));
      final backupTpl = custom.firstWhere((t) => t.id == 'custom_backup');
      expect(backupTpl.isCustom, isTrue);
      expect(backupTpl.defaultPriority, 'high');
      final arOnly = custom.firstWhere((t) => t.id == 'custom_ar_only');
      expect(arOnly.titleTr, 'قراءة أذكار الصباح');
      expect(arOnly.defaultPriority, 'medium');

      // Custom template appears ahead of built-in templates for matching key
      final progCombined = TodoBuiltInTemplates.forCategoryKey(
        'programming',
        customTemplates: custom,
      );
      expect(progCombined.first.id, 'custom_backup');

      // Replacing same id updates rather than duplicates
      await todoRepo.addCustomTemplate(
        const TodoTemplateItem(
          id: 'custom_backup',
          categoryKey: 'programming',
          titleAr: 'فحص النسخة الاحتياطية الأسبوعي',
          titleTr: 'Haftalık yedek kontrolü',
          defaultPriority: 'medium',
        ),
      );
      custom = await todoRepo.getCustomTemplates();
      expect(custom, hasLength(2));
      expect(
        custom.firstWhere((t) => t.id == 'custom_backup').titleAr,
        'فحص النسخة الاحتياطية الأسبوعي',
      );

      // Removing non-existent id is a safe no-op; removing existing works
      await todoRepo.removeCustomTemplate('does_not_exist');
      expect(await todoRepo.getCustomTemplates(), hasLength(2));
      await todoRepo.removeCustomTemplate('custom_backup');
      custom = await todoRepo.getCustomTemplates();
      expect(custom, hasLength(1));
      expect(custom.single.id, 'custom_ar_only');

      // Reading/managing templates never creates task rows
      expect(await todoRepo.getTasks(), isEmpty);
    });

    test(
      'Scenario 4: Category CRUD — create, rename, icon/color, archive preserving history, delete sets task.categoryId to null',
      () async {
        await expectLater(
          () => todoRepo.createCategory(nameAr: '', nameTr: 'Test'),
          throwsA(isA<ValidationException>()),
        );

        final catId = await todoRepo.createCategory(
          nameAr: 'تطوير ذاتي',
          nameTr: 'Kişisel Gelişim',
          iconName: 'star',
          colorHex: '#111827',
        );
        final taskId = await todoRepo.createTask(
          title: 'Finish Dart generics guide',
          categoryId: catId,
        );

        // Rename & update icon/color
        await todoRepo.renameCategory(catId, 'تطوير يومي');
        await todoRepo.updateCategory(
          id: catId,
          iconName: 'rocket_launch',
          colorHex: '#2563EB',
        );
        var cat = (await todoRepo.getCategoryById(catId))!;
        expect(cat.customName, 'تطوير يومي');
        expect(cat.iconName, 'rocket_launch');
        expect(cat.colorHex, '#2563EB');

        // Archive hides from active list, keeps task history intact
        await todoRepo.setCategoryArchived(catId, true);
        expect(
          (await todoRepo.getCategories()).any((c) => c.id == catId),
          isFalse,
        );
        expect(
          (await todoRepo.getCategories(
            includeArchived: true,
          )).any((c) => c.id == catId),
          isTrue,
        );
        final taskWhileArchived = (await todoRepo.getTaskById(taskId))!;
        expect(taskWhileArchived.categoryId, catId);

        // Delete category -> ON DELETE SET NULL keeps task intact!
        await todoRepo.deleteCategory(catId);
        expect(await todoRepo.getCategoryById(catId), isNull);
        final taskAfterDelete = (await todoRepo.getTaskById(taskId))!;
        expect(taskAfterDelete.title, 'Finish Dart generics guide');
        expect(taskAfterDelete.categoryId, isNull);

        await expectLater(
          () => todoRepo.deleteCategory(catId),
          throwsA(isA<ValidationException>()),
        );
      },
    );

    test(
      'Scenario 5 & 6: Edit, complete, reopen, in_progress, cancel, postpone, and delete task lifecycle',
      () async {
        final id = await todoRepo.createTask(
          title: 'Write unit tests',
          description: 'Initial draft',
          dueDate: DateTime(2026, 5, 1, 10, 0),
          reminderAt: DateTime(2026, 5, 1, 9, 0),
        );

        // Edit fields
        await todoRepo.updateTask(
          id: id,
          title: 'Write comprehensive QA tests',
          priority: TodoPriority.high,
          clearDescription: true,
          notes: 'Cover all 19 scenarios',
        );
        var task = (await todoRepo.getTaskById(id))!;
        expect(task.title, 'Write comprehensive QA tests');
        expect(task.priority, 'high');
        expect(task.description, isNull);
        expect(task.notes, 'Cover all 19 scenarios');

        // In progress
        await todoRepo.setTaskStatus(id, TodoStatus.inProgress);
        task = (await todoRepo.getTaskById(id))!;
        expect(task.status, 'in_progress');
        expect(task.completedAt, isNull);

        // Complete sets completedAt
        await todoRepo.completeTask(id);
        task = (await todoRepo.getTaskById(id))!;
        expect(task.status, 'completed');
        expect(task.completedAt, isNotNull);

        // Reopen clears completedAt
        await todoRepo.reopenTask(id);
        task = (await todoRepo.getTaskById(id))!;
        expect(task.status, 'pending');
        expect(task.completedAt, isNull);

        // Postpone updates status, dueDate, and reminderAt
        final newDue = DateTime(2026, 5, 4, 15, 0);
        final newReminder = DateTime(2026, 5, 4, 14, 0);
        await todoRepo.postponeTask(id, newDue, newReminderAt: newReminder);
        task = (await todoRepo.getTaskById(id))!;
        expect(task.status, 'postponed');
        expect(task.dueDate, newDue);
        expect(task.reminderAt, newReminder);
        expect(task.completedAt, isNull);

        // Postpone with clearReminder clears reminderAt
        final laterDue = DateTime(2026, 5, 10, 12, 0);
        await todoRepo.postponeTask(id, laterDue, clearReminder: true);
        task = (await todoRepo.getTaskById(id))!;
        expect(task.status, 'postponed');
        expect(task.dueDate, laterDue);
        expect(task.reminderAt, isNull);

        // Cancel task keeps completedAt null
        await todoRepo.setTaskStatus(id, TodoStatus.cancelled);
        task = (await todoRepo.getTaskById(id))!;
        expect(task.status, 'cancelled');
        expect(task.completedAt, isNull);

        // Delete task
        await todoRepo.deleteTask(id);
        expect(await todoRepo.getTaskById(id), isNull);
        await expectLater(
          () => todoRepo.deleteTask(id),
          throwsA(isA<ValidationException>()),
        );
      },
    );

    test(
      'Scenario 7: Priority sorting, due-date sorting (nulls last), and creation-date sorting',
      () async {
        final tLow = await todoRepo.createTask(
          title: 'Low task',
          priority: TodoPriority.low,
          dueDate: DateTime(2026, 5, 1),
        );
        final tMedNull = await todoRepo.createTask(
          title: 'Med no due',
          priority: TodoPriority.medium,
        );
        final tHighLate = await todoRepo.createTask(
          title: 'High late',
          priority: TodoPriority.high,
          dueDate: DateTime(2026, 5, 10),
        );
        final tHighEarly = await todoRepo.createTask(
          title: 'High early',
          priority: TodoPriority.high,
          dueDate: DateTime(2026, 5, 2),
        );

        // Set distinct createdAt timestamps so creation-date sorting is deterministic.
        await db.customStatement(
          "UPDATE todo_tasks SET created_at = ? WHERE id = ?",
          [DateTime(2026, 4, 1, 10, 0).millisecondsSinceEpoch ~/ 1000, tLow],
        );
        await db.customStatement(
          "UPDATE todo_tasks SET created_at = ? WHERE id = ?",
          [
            DateTime(2026, 4, 2, 10, 0).millisecondsSinceEpoch ~/ 1000,
            tMedNull,
          ],
        );
        await db.customStatement(
          "UPDATE todo_tasks SET created_at = ? WHERE id = ?",
          [
            DateTime(2026, 4, 3, 10, 0).millisecondsSinceEpoch ~/ 1000,
            tHighLate,
          ],
        );
        await db.customStatement(
          "UPDATE todo_tasks SET created_at = ? WHERE id = ?",
          [
            DateTime(2026, 4, 4, 10, 0).millisecondsSinceEpoch ~/ 1000,
            tHighEarly,
          ],
        );

        final byPriority = await todoRepo.getTasks(sort: TodoSort.priority);
        expect(byPriority.map((r) => r.task.id).toList(), [
          tHighEarly,
          tHighLate,
          tMedNull,
          tLow,
        ]);

        final byDue = await todoRepo.getTasks(sort: TodoSort.dueDate);
        expect(byDue.map((r) => r.task.id).toList(), [
          tLow,
          tHighEarly,
          tHighLate,
          tMedNull,
        ]);
        expect(byDue.last.task.dueDate, isNull);

        final byCreated = await todoRepo.getTasks(sort: TodoSort.createdAt);
        expect(byCreated.map((r) => r.task.id).toList(), [
          tHighEarly,
          tHighLate,
          tMedNull,
          tLow,
        ]);
      },
    );

    test(
      'Scenario 8 & 9: Quick filters, overdue detection, and dashboard summary (excluding cancelled from completionRatio)',
      () async {
        final refNow = DateTime(2026, 5, 10, 14, 30);

        final overdueId = await todoRepo.createTask(
          title: 'Overdue pending',
          dueDate: DateTime(2026, 5, 9, 23, 59),
        );
        final todayId = await todoRepo.createTask(
          title: 'Due today in progress',
          status: TodoStatus.inProgress,
          dueDate: DateTime(2026, 5, 10, 8, 0), // earlier today -> NOT overdue
        );
        final tomorrowId = await todoRepo.createTask(
          title: 'Due tomorrow',
          dueDate: DateTime(2026, 5, 11, 12, 0),
        );
        final weekId = await todoRepo.createTask(
          title: 'Due in 6 days',
          dueDate: DateTime(2026, 5, 16, 12, 0),
        );
        final laterId = await todoRepo.createTask(
          title: 'Due next month',
          dueDate: DateTime(2026, 6, 1, 12, 0),
        );
        final noDueId = await todoRepo.createTask(title: 'No due date');
        final completedPastId = await todoRepo.createTask(
          title: 'Completed past due',
          status: TodoStatus.completed,
          dueDate: DateTime(2026, 5, 1, 9, 0),
        );
        final cancelledPastId = await todoRepo.createTask(
          title: 'Cancelled past due',
          status: TodoStatus.cancelled,
          dueDate: DateTime(2026, 5, 2, 9, 0),
        );

        // Overdue checks
        expect(
          TodoRepository.isTaskOverdue(
            (await todoRepo.getTaskById(overdueId))!,
            refNow,
          ),
          isTrue,
        );
        expect(
          TodoRepository.isTaskOverdue(
            (await todoRepo.getTaskById(todayId))!,
            refNow,
          ),
          isFalse,
        );
        expect(
          TodoRepository.isTaskOverdue(
            (await todoRepo.getTaskById(completedPastId))!,
            refNow,
          ),
          isFalse,
        );
        expect(
          TodoRepository.isTaskOverdue(
            (await todoRepo.getTaskById(cancelledPastId))!,
            refNow,
          ),
          isFalse,
        );

        // Quick filters
        expect(
          (await todoRepo.getTasks(
            filter: TodoFilter.today,
            now: refNow,
          )).map((r) => r.task.id).toSet(),
          {todayId},
        );
        expect(
          (await todoRepo.getTasks(
            filter: TodoFilter.tomorrow,
            now: refNow,
          )).map((r) => r.task.id).toSet(),
          {tomorrowId},
        );
        expect(
          (await todoRepo.getTasks(
            filter: TodoFilter.thisWeek,
            now: refNow,
          )).map((r) => r.task.id).toSet(),
          {todayId, tomorrowId, weekId},
        );
        expect(
          (await todoRepo.getTasks(
            filter: TodoFilter.upcoming,
            now: refNow,
          )).map((r) => r.task.id).toSet(),
          {tomorrowId, weekId, laterId},
        );
        expect(
          (await todoRepo.getTasks(
            filter: TodoFilter.completed,
            now: refNow,
          )).map((r) => r.task.id).toSet(),
          {completedPastId},
        );
        expect(
          (await todoRepo.getTasks(
            filter: TodoFilter.all,
            now: refNow,
          )).map((r) => r.task.id).toSet(),
          {
            overdueId,
            todayId,
            tomorrowId,
            weekId,
            laterId,
            noDueId,
            completedPastId,
            cancelledPastId,
          },
        );

        // Dashboard summary: 8 total, 1 completed, 1 cancelled -> denominator 7
        final summary = await todoRepo.getDashboardSummary(refNow);
        expect(summary.totalCount, 8);
        expect(summary.completedCount, 1);
        expect(summary.overdueCount, 1);
        expect(summary.dueTodayCount, 1);
        expect(summary.inProgressCount, 1);
        expect(summary.upcomingCount, 3);
        expect(summary.totalActiveCount, 6);
        expect(summary.completionRatio, closeTo(1 / 7, 1e-9));
      },
    );
  });

  group('Todo Local Notifications & Router Payload Resolution', () {
    late AppDatabase db;
    late TodoRepository todoRepo;
    late _FakeTodoBridge bridge;
    late _FakeTodoNotificationAdapter adapter;
    late NotificationService notifications;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      todoRepo = TodoRepository(db);
      bridge = _FakeTodoBridge();
      adapter = _FakeTodoNotificationAdapter();
      notifications = NotificationService(
        db,
        nativeBridge: bridge,
        adapter: adapter,
      );
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'Scenario 10-12: Exact (10000+), upcoming (11000+), overdue (12000+), duplicate prevention, and completed/cancelled cancellation',
      () async {
        final refNow = DateTime(2026, 5, 10, 8, 0);

        final activeUpcomingId = await todoRepo.createTask(
          title: 'Submit tax form',
          dueDate: DateTime(2026, 5, 10, 14, 0),
          reminderAt: DateTime(2026, 5, 10, 10, 0),
        );
        final activeUpcomingTask = (await todoRepo.getTaskById(
          activeUpcomingId,
        ))!;
        final slot1 = activeUpcomingId % 900;

        await notifications.scheduleTaskReminders(
          activeUpcomingTask,
          isArabic: false,
          nowOverride: refNow,
        );
        expect(adapter.cancelledIds, [
          10000 + slot1,
          11000 + slot1,
          12000 + slot1,
        ]);
        expect(adapter.scheduled.map((c) => c.id).toSet(), {
          10000 + slot1,
          11000 + slot1,
        });
        expect(
          adapter.scheduled.every(
            (c) => c.payload == '/todo/$activeUpcomingId',
          ),
          isTrue,
        );
        expect(
          adapter.scheduled
              .firstWhere((c) => c.id == 10000 + slot1)
              .scheduledDate,
          tz.TZDateTime(tz.UTC, 2026, 5, 10, 10, 0),
        );
        expect(
          adapter.scheduled
              .firstWhere((c) => c.id == 11000 + slot1)
              .scheduledDate,
          tz.TZDateTime(tz.UTC, 2026, 5, 10, 13, 0), // 60m lead default
        );

        // Rescheduling prevents duplicates by cancelling prior 3 IDs first.
        adapter.cancelledIds.clear();
        await notifications.scheduleTaskReminders(
          activeUpcomingTask,
          isArabic: true,
          nowOverride: refNow,
        );
        expect(adapter.cancelledIds, [
          10000 + slot1,
          11000 + slot1,
          12000 + slot1,
        ]);
        expect(adapter.scheduled, hasLength(2));

        // Overdue task schedules daily overdue notification (base 12000)
        final overdueId = await todoRepo.createTask(
          title: 'Call dentist',
          dueDate: DateTime(2026, 5, 8, 10, 0),
        );
        final overdueTask = (await todoRepo.getTaskById(overdueId))!;
        final slot2 = overdueId % 900;
        await notifications.scheduleTaskReminders(
          overdueTask,
          isArabic: true,
          nowOverride: refNow,
        );
        final overdueCall = adapter.scheduled.firstWhere(
          (c) => c.id == 12000 + slot2,
        );
        expect(overdueCall.payload, '/todo/$overdueId');
        expect(overdueCall.matchDateTimeComponents, DateTimeComponents.time);
        expect(
          overdueCall.scheduledDate,
          tz.TZDateTime(tz.UTC, 2026, 5, 10, 9, 0),
        );

        // Completed task cancels reminders and NEVER schedules notifications
        adapter.scheduled.clear();
        adapter.cancelledIds.clear();
        await todoRepo.completeTask(activeUpcomingId);
        final completedTask = (await todoRepo.getTaskById(activeUpcomingId))!;
        await notifications.scheduleTaskReminders(
          completedTask,
          isArabic: false,
          nowOverride: refNow,
        );
        expect(adapter.cancelledIds, [
          10000 + slot1,
          11000 + slot1,
          12000 + slot1,
        ]);
        expect(adapter.scheduled, isEmpty);

        // Cancelled task cancels reminders and NEVER schedules notifications
        adapter.cancelledIds.clear();
        await todoRepo.setTaskStatus(overdueId, TodoStatus.cancelled);
        final cancelledTask = (await todoRepo.getTaskById(overdueId))!;
        await notifications.scheduleTaskReminders(
          cancelledTask,
          isArabic: false,
          nowOverride: refNow,
        );
        expect(adapter.cancelledIds, [
          10000 + slot2,
          11000 + slot2,
          12000 + slot2,
        ]);
        expect(adapter.scheduled, isEmpty);

        // Direct cancelTaskReminders cancels all 3 deterministic IDs
        adapter.cancelledIds.clear();
        await notifications.cancelTaskReminders(42);
        expect(adapter.cancelledIds, [10042, 11042, 12042]);
      },
    );

    test(
      'Scenario 13: Notification tap payload /todo/<id> resolves cleanly in appRouterProvider',
      () async {
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        try {
          final router = container.read(appRouterProvider);
          for (final path in [
            '/todo',
            '/todo/new',
            '/todo/categories',
            '/todo/settings',
            '/todo/42',
            '/todo/42/edit',
          ]) {
            final match = router.configuration.findMatch(Uri.parse(path));
            expect(
              match.isNotEmpty,
              isTrue,
              reason: 'Route $path must resolve cleanly',
            );
          }
        } finally {
          container.dispose();
        }
      },
    );

    test(
      'Scenario 14 & 15: Permission-denied tolerance (SDK 33+) and rescheduleAllRules respects TodoNotificationSettings',
      () async {
        final soonDue = DateTime.now().add(const Duration(days: 2));
        final soonReminder = DateTime.now().add(const Duration(hours: 3));
        final activeId = await todoRepo.createTask(
          title: 'Active reminder task',
          dueDate: soonDue,
          reminderAt: soonReminder,
        );
        final completedId = await todoRepo.createTask(
          title: 'Completed task',
          status: TodoStatus.completed,
          dueDate: soonDue,
          reminderAt: soonReminder,
        );
        final overdueId = await todoRepo.createTask(
          title: 'Overdue task',
          dueDate: DateTime.now().subtract(const Duration(days: 2)),
        );

        // Default settings: all enabled -> schedules active exact + upcoming + overdue
        await notifications.rescheduleAllRules(isArabic: false);
        final todoCalls = adapter.scheduled
            .where((c) => c.payload.startsWith('/todo/'))
            .toList();
        expect(todoCalls.map((c) => c.id).toSet(), {
          10000 + (activeId % 900),
          11000 + (activeId % 900),
          12000 + (overdueId % 900),
        });
        expect(
          todoCalls.any((c) => c.payload == '/todo/$completedId'),
          isFalse,
        );

        // Disable upcoming & overdue only -> only exact reminder scheduled
        await todoRepo.updateNotificationSettings(
          upcomingEnabled: false,
          overdueEnabled: false,
        );
        await notifications.rescheduleAllRules(isArabic: false);
        final exactOnly = adapter.scheduled
            .where((c) => c.payload.startsWith('/todo/'))
            .toList();
        expect(exactOnly.map((c) => c.id).toSet(), {10000 + (activeId % 900)});

        // Master switch off -> zero Todo notifications
        await todoRepo.updateNotificationSettings(remindersEnabled: false);
        await notifications.rescheduleAllRules(isArabic: false);
        expect(
          adapter.scheduled.where((c) => c.payload.startsWith('/todo/')),
          isEmpty,
        );

        // SDK 33+ permission denied -> no exception, zero notifications scheduled
        await todoRepo.updateNotificationSettings(
          remindersEnabled: true,
          upcomingEnabled: true,
          overdueEnabled: true,
        );
        bridge.sdkInt = 34;
        bridge.notificationGranted = false;
        final activeTask = (await todoRepo.getTaskById(activeId))!;
        await expectLater(
          notifications.scheduleTaskReminders(activeTask, isArabic: true),
          completes,
        );
        await expectLater(
          notifications.rescheduleAllRules(isArabic: true),
          completes,
        );
        expect(adapter.scheduled, isEmpty);
      },
    );
  });

  group(
    'Todo Persistence, Real v3→v4 Migration, Backup/Restore & Financial Isolation',
    () {
      test(
        'Scenario 16: Temp-file SQLite persistence across AppDatabase close and reopen',
        () async {
          final tempDir = await Directory.systemTemp.createTemp(
            'wm_todo_persist_',
          );
          final dbFile = File(p.join(tempDir.path, 'whatmash_todo.db'));
          final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
          driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

          try {
            final db1 = AppDatabase.forTesting(NativeDatabase(dbFile));
            final repo1 = TodoRepository(db1);
            final catId = await repo1.createCategory(
              nameAr: 'مشروع',
              nameTr: 'Proje',
              iconName: 'build',
              colorHex: '#0D9488',
            );
            final due = DateTime(2026, 7, 1, 16, 0);
            final reminder = DateTime(2026, 7, 1, 15, 0);
            final taskId = await repo1.createTask(
              title: 'Persist across restart',
              description: 'Full field check',
              categoryId: catId,
              priority: TodoPriority.high,
              dueDate: due,
              reminderAt: reminder,
              notes: 'Do not lose me',
            );
            await repo1.addCustomTemplate(
              const TodoTemplateItem(
                id: 'tpl_persist',
                categoryKey: 'work',
                titleAr: 'قالب دائم',
                titleTr: 'Kalıcı şablon',
              ),
            );
            await repo1.updateNotificationSettings(
              upcomingMinutesBefore: 30,
              overdueNotifyHour: 11,
              overdueNotifyMinute: 15,
            );
            await db1.close();

            final db2 = AppDatabase.forTesting(NativeDatabase(dbFile));
            try {
              final repo2 = TodoRepository(db2);
              final cat = (await repo2.getCategoryById(catId))!;
              expect(cat.nameAr, 'مشروع');
              expect(cat.iconName, 'build');

              final task = (await repo2.getTaskById(taskId))!;
              expect(task.title, 'Persist across restart');
              expect(task.description, 'Full field check');
              expect(task.categoryId, catId);
              expect(task.priority, 'high');
              expect(task.dueDate, due);
              expect(task.reminderAt, reminder);
              expect(task.notes, 'Do not lose me');

              final templates = await repo2.getCustomTemplates();
              expect(templates, hasLength(1));
              expect(templates.single.id, 'tpl_persist');

              final settings = await repo2.getNotificationSettings();
              expect(settings.upcomingMinutesBefore, 30);
              expect(settings.overdueNotifyHour, 11);
              expect(settings.overdueNotifyMinute, 15);
            } finally {
              await db2.close();
            }
          } finally {
            driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
            await tempDir.delete(recursive: true);
          }
        },
      );

      test(
        'Scenario 17: Real temp-file v3 → v4 SQLite migration preserves all 23 v3 tables, financial data, and statement imports while seeding Todo defaults',
        () async {
          final tempDir = await Directory.systemTemp.createTemp('wm_v3_to_v4_');
          final dbFile = File(p.join(tempDir.path, 'whatmash_v3.db'));
          final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
          driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

          try {
            final epoch =
                DateTime(2026, 3, 1, 10, 0).millisecondsSinceEpoch ~/ 1000;
            final rawExecutor = NativeDatabase(
              dbFile,
              setup: (rawDb) {
                rawDb.execute('PRAGMA foreign_keys = ON;');
                rawDb.execute('''
              CREATE TABLE banks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                type TEXT NOT NULL DEFAULT 'bank',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                icon_name TEXT NOT NULL DEFAULT 'account_balance',
                notes TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE accounts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                bank_id INTEGER NOT NULL REFERENCES banks(id),
                name TEXT NOT NULL,
                account_type TEXT NOT NULL DEFAULT 'current',
                currency TEXT NOT NULL,
                opening_balance_minor INTEGER NOT NULL DEFAULT 0,
                masked_account_number TEXT,
                account_identifier TEXT,
                description TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name_ar TEXT NOT NULL,
                name_tr TEXT NOT NULL,
                custom_name TEXT,
                kind TEXT NOT NULL DEFAULT 'expense',
                icon_name TEXT NOT NULL DEFAULT 'category',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                description TEXT,
                monthly_budget_minor INTEGER,
                budget_currency TEXT NOT NULL DEFAULT 'TRY',
                sort_order INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                is_system INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE transactions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                type TEXT NOT NULL,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                date INTEGER NOT NULL,
                notes TEXT,
                reference TEXT,
                source TEXT NOT NULL DEFAULT 'manual',
                dedupe_key TEXT UNIQUE,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE transfers (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_account_id INTEGER NOT NULL REFERENCES accounts(id),
                destination_account_id INTEGER NOT NULL REFERENCES accounts(id),
                source_amount_minor INTEGER NOT NULL,
                source_currency TEXT NOT NULL,
                destination_amount_minor INTEGER NOT NULL,
                destination_currency TEXT NOT NULL,
                exchange_rate REAL,
                description TEXT NOT NULL DEFAULT '',
                date INTEGER NOT NULL,
                notes TEXT,
                reference TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                counterparty TEXT NOT NULL,
                principal_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                direction TEXT NOT NULL,
                created_date INTEGER NOT NULL,
                due_date INTEGER,
                description TEXT NOT NULL DEFAULT '',
                linked_account_id INTEGER REFERENCES accounts(id),
                status TEXT NOT NULL DEFAULT 'active',
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debt_installments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,
                installment_number INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                paid_minor INTEGER NOT NULL DEFAULT 0,
                due_date INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                paid_at INTEGER,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debt_payments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,
                installment_id INTEGER REFERENCES debt_installments(id),
                account_id INTEGER REFERENCES accounts(id),
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                payment_date INTEGER NOT NULL,
                payment_kind TEXT NOT NULL DEFAULT 'cash_payment',
                cash_transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT UNIQUE,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE notification_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rule_type TEXT NOT NULL,
                title TEXT NOT NULL,
                hour INTEGER NOT NULL DEFAULT 21,
                minute INTEGER NOT NULL DEFAULT 0,
                day_of_month INTEGER,
                days_before_due INTEGER,
                is_enabled INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE monitored_bank_senders (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_type TEXT NOT NULL,
                sender_name TEXT NOT NULL,
                sender_identifier TEXT NOT NULL,
                bank_id INTEGER REFERENCES banks(id),
                account_id INTEGER REFERENCES accounts(id),
                is_enabled INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE pending_bank_suggestions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_type TEXT NOT NULL,
                sender_identifier TEXT NOT NULL,
                sender_rule_id INTEGER REFERENCES monitored_bank_senders(id),
                bank_id INTEGER REFERENCES banks(id),
                account_id INTEGER REFERENCES accounts(id),
                suggested_direction TEXT NOT NULL DEFAULT 'unknown',
                amount_minor INTEGER,
                currency TEXT,
                snippet TEXT NOT NULL,
                content_hash TEXT NOT NULL UNIQUE,
                received_at INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                resolved_transaction_id INTEGER REFERENCES transactions(id),
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE app_settings (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL,
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE database_migrations (
                version INTEGER PRIMARY KEY NOT NULL,
                description TEXT NOT NULL,
                applied_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_income_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_expense_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_occurrences (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rule_kind TEXT NOT NULL,
                rule_id INTEGER NOT NULL,
                scheduled_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                status TEXT NOT NULL DEFAULT 'pending',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                resolved_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscriptions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                billing_frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                start_date INTEGER NOT NULL,
                next_billing_date INTEGER NOT NULL,
                cancellation_date INTEGER,
                account_id INTEGER REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                status TEXT NOT NULL DEFAULT 'active',
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                reminder_enabled INTEGER NOT NULL DEFAULT 1,
                reminder_days_before INTEGER NOT NULL DEFAULT 2,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscription_billing_periods (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                subscription_id INTEGER NOT NULL REFERENCES subscriptions(id) ON DELETE CASCADE,
                period_start INTEGER NOT NULL,
                period_end INTEGER NOT NULL,
                due_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'upcoming',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                paid_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_batches (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                status TEXT NOT NULL DEFAULT 'staging',
                total_files INTEGER NOT NULL DEFAULT 0,
                total_rows INTEGER NOT NULL DEFAULT 0,
                committed_rows INTEGER NOT NULL DEFAULT 0,
                skipped_rows INTEGER NOT NULL DEFAULT 0,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_files (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id INTEGER NOT NULL REFERENCES statement_import_batches(id) ON DELETE CASCADE,
                file_name TEXT NOT NULL,
                file_format TEXT NOT NULL,
                file_sha256 TEXT NOT NULL,
                selected_bank_id INTEGER REFERENCES banks(id),
                selected_account_id INTEGER REFERENCES accounts(id),
                selected_currency TEXT,
                parser_name TEXT NOT NULL,
                parser_confidence REAL NOT NULL DEFAULT 0.0,
                unsupported_fields_json TEXT NOT NULL DEFAULT '[]',
                detected_account_identifier TEXT,
                account_identity_status TEXT NOT NULL DEFAULT 'unmapped',
                detected_currency TEXT,
                period_start INTEGER,
                period_end INTEGER,
                reported_opening_balance_minor INTEGER,
                reported_closing_balance_minor INTEGER,
                raw_headers_json TEXT NOT NULL DEFAULT '[]',
                column_mapping_json TEXT,
                section_label TEXT,
                status TEXT NOT NULL DEFAULT 'pending_mapping',
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_rows (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                file_id INTEGER NOT NULL REFERENCES statement_import_files(id) ON DELETE CASCADE,
                row_index INTEGER NOT NULL,
                transaction_date INTEGER,
                posting_date INTEGER,
                raw_description TEXT NOT NULL DEFAULT '',
                normalized_description TEXT NOT NULL DEFAULT '',
                reference_id TEXT,
                counterparty TEXT,
                credit_minor INTEGER,
                debit_minor INTEGER,
                currency TEXT,
                running_balance_minor INTEGER,
                raw_row_json TEXT NOT NULL DEFAULT '{}',
                suggested_classification TEXT NOT NULL DEFAULT 'unclassified',
                user_classification TEXT,
                category_id INTEGER REFERENCES categories(id),
                duplicate_status TEXT NOT NULL DEFAULT 'none',
                duplicate_existing_tx_id INTEGER REFERENCES transactions(id),
                duplicate_decision TEXT NOT NULL DEFAULT 'pending',
                transfer_match_status TEXT NOT NULL DEFAULT 'none',
                matched_counterpart_row_id INTEGER,
                transfer_destination_account_id INTEGER REFERENCES accounts(id),
                is_reversal_or_cancelled INTEGER NOT NULL DEFAULT 0,
                is_uncertain INTEGER NOT NULL DEFAULT 0,
                uncertainty_reason TEXT,
                approval_status TEXT NOT NULL DEFAULT 'pending',
                committed_transaction_id INTEGER REFERENCES transactions(id),
                committed_transfer_id INTEGER REFERENCES transfers(id),
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_reconciliation_results (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                file_id INTEGER NOT NULL REFERENCES statement_import_files(id) ON DELETE CASCADE,
                reported_opening_minor INTEGER,
                reported_closing_minor INTEGER,
                total_credits_minor INTEGER NOT NULL DEFAULT 0,
                total_debits_minor INTEGER NOT NULL DEFAULT 0,
                expected_closing_minor INTEGER,
                difference_minor INTEGER,
                account_period_expected_minor INTEGER,
                status TEXT NOT NULL DEFAULT 'unavailable',
                suspicious_row_indices_json TEXT NOT NULL DEFAULT '[]',
                diagnostic_notes TEXT NOT NULL DEFAULT '',
                exceptional_override_confirmed INTEGER NOT NULL DEFAULT 0,
                exceptional_override_reason TEXT,
                computed_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_audit_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id INTEGER NOT NULL REFERENCES statement_import_batches(id) ON DELETE CASCADE,
                file_id INTEGER REFERENCES statement_import_files(id),
                row_id INTEGER REFERENCES statement_import_rows(id),
                event_type TEXT NOT NULL,
                details_json TEXT NOT NULL DEFAULT '{}',
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
            ''');

                // Populate all v1/v2/v3 data including TRY/USD accounts with maskedAccountNumber,
                // transactions, debt + installment, recurring rule, subscription, and statement import.
                rawDb.execute(
                  "INSERT INTO database_migrations (version, description, applied_at) VALUES (1, 'v1', $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO database_migrations (version, description, applied_at) VALUES (2, 'v2', $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO database_migrations (version, description, applied_at) VALUES (3, 'v3', $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO banks (id, name, created_at, updated_at) VALUES (1, 'Ziraat Bankası', $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, masked_account_number, account_identifier, created_at, updated_at) VALUES (1, 1, 'TL Ana', 'TRY', 100000, '****5001', 'TR000000000000000000005001', $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, masked_account_number, account_identifier, created_at, updated_at) VALUES (2, 1, 'USD Birikim', 'USD', 25000, '****5002', 'TR000000000000000000005002', $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO transactions (id, type, account_id, amount_minor, currency, description, date, created_at, updated_at) VALUES (1, 'income', 1, 500000, 'TRY', 'V3 Salary', $epoch, $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO transactions (id, type, account_id, amount_minor, currency, description, date, created_at, updated_at) VALUES (2, 'expense', 2, 5000, 'USD', 'V3 Cloud', $epoch, $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO debts (id, counterparty, principal_minor, currency, direction, created_date, linked_account_id, created_at, updated_at) VALUES (1, 'Mehmet', 200000, 'TRY', 'owed_by_me', $epoch, 1, $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO debt_installments (id, debt_id, installment_number, amount_minor, paid_minor, due_date, status, created_at, updated_at) VALUES (1, 1, 1, 100000, 0, $epoch, 'pending', $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO recurring_income_rules (id, name, amount_minor, currency, frequency, account_id, start_date, next_scheduled_date, created_at, updated_at) VALUES (1, 'V3 Recurring Salary', 500000, 'TRY', 'monthly', 1, $epoch, $epoch, $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO subscriptions (id, name, amount_minor, currency, billing_frequency, start_date, next_billing_date, account_id, created_at, updated_at) VALUES (1, 'V3 Netflix', 22999, 'TRY', 'monthly', $epoch, $epoch, 1, $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO statement_import_batches (id, status, total_files, total_rows, committed_rows, skipped_rows, notes, created_at, updated_at) VALUES (1, 'committed', 1, 1, 1, 0, 'March Ziraat import', $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO statement_import_files (id, batch_id, file_name, file_format, file_sha256, selected_bank_id, selected_account_id, selected_currency, parser_name, status, created_at, updated_at) VALUES (1, 1, 'ziraat_mar.csv', 'csv', 'abc123sha', 1, 1, 'TRY', 'ziraat_csv', 'committed', $epoch, $epoch);",
                );
                rawDb.execute(
                  "INSERT INTO statement_import_rows (id, file_id, row_index, raw_description, normalized_description, credit_minor, currency, approval_status, committed_transaction_id, created_at) VALUES (1, 1, 0, 'MAAŞ ÖDEMESİ', 'maas odemesi', 500000, 'TRY', 'approved', 1, $epoch);",
                );
                rawDb.execute('PRAGMA user_version = 3;');
              },
            );
            await rawExecutor.ensureOpen(const _V3RawUser());
            await rawExecutor.close();

            final migratedDb = AppDatabase.forTesting(NativeDatabase(dbFile));
            try {
              final uv = await migratedDb
                  .customSelect('PRAGMA user_version')
                  .get();
              expect(uv.single.read<int>('user_version'), 6);

              final migs = await migratedDb
                  .select(migratedDb.databaseMigrations)
                  .get();
              expect(migs.map((m) => m.version).toSet(), {1, 2, 3, 4, 5, 6});

              final fk = await migratedDb
                  .customSelect('PRAGMA foreign_key_check')
                  .get();
              expect(fk, isEmpty);

              // Verify ALL 10 built-in Todo categories and singleton settings row seeded.
              final todoRepo = TodoRepository(migratedDb);
              final todoCats = await todoRepo.getCategories();
              expect(todoCats, hasLength(10));
              expect(todoCats.every((c) => c.isSystem), isTrue);
              final settings = await todoRepo.getNotificationSettings();
              expect(settings.id, 1);
              expect(settings.remindersEnabled, isTrue);

              // Verify indexes exist
              final idxRows = await migratedDb
                  .customSelect(
                    "SELECT name FROM sqlite_master WHERE type = 'index'",
                  )
                  .get();
              final idxNames = idxRows
                  .map((r) => r.read<String>('name'))
                  .toSet();
              expect(
                idxNames,
                containsAll([
                  'idx_todo_tasks_status_due',
                  'idx_todo_tasks_category',
                ]),
              );

              // Verify ALL existing v3 financial records + statement import remain 100% intact.
              final bankRepo = BankAccountRepository(migratedDb);
              expect(await bankRepo.computeAccountBalanceMinor(1), 600000);
              expect(await bankRepo.computeAccountBalanceMinor(2), 20000);
              final acc1 = (await bankRepo.getAccountById(1))!;
              final acc2 = (await bankRepo.getAccountById(2))!;
              expect(acc1.maskedAccountNumber, '****5001');
              expect(acc2.maskedAccountNumber, '****5002');
              expect(
                await migratedDb.select(migratedDb.transactions).get(),
                hasLength(2),
              );
              final debt = (await DebtRepository(
                migratedDb,
              ).getDebtSummary(1))!;
              expect(debt.debt.counterparty, 'Mehmet');
              expect(debt.installments, hasLength(1));
              expect(
                await RecurringRepository(migratedDb).getIncomeRules(),
                hasLength(1),
              );
              expect(
                await SubscriptionRepository(migratedDb).getSubscriptions(),
                hasLength(1),
              );

              final batches = await migratedDb
                  .select(migratedDb.statementImportBatches)
                  .get();
              final files = await migratedDb
                  .select(migratedDb.statementImportFiles)
                  .get();
              final rows = await migratedDb
                  .select(migratedDb.statementImportRows)
                  .get();
              expect(batches, hasLength(1));
              expect(batches.single.notes, 'March Ziraat import');
              expect(files, hasLength(1));
              expect(files.single.fileName, 'ziraat_mar.csv');
              expect(rows, hasLength(1));
              expect(rows.single.creditMinor, 500000);
              expect(rows.single.committedTransactionId, 1);
            } finally {
              await migratedDb.close();
            }
          } finally {
            driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
            await tempDir.delete(recursive: true);
          }
        },
      );

      test(
        'Scenario 18: Backup & Restore v4 plain/encrypted, invalid Todo validation, and legacy v1/v2/v3 compatibility',
        () async {
          final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
          driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
          final srcDb = AppDatabase.forTesting(NativeDatabase.memory());
          final dstPlain = AppDatabase.forTesting(NativeDatabase.memory());
          final dstEnc = AppDatabase.forTesting(NativeDatabase.memory());

          try {
            final bankRepo = BankAccountRepository(srcDb);
            final txRepo = TransactionRepository(srcDb);
            final todoRepo = TodoRepository(srcDb);

            final bankId = await bankRepo.createBank(name: 'VakıfBank');
            final accId = await bankRepo.createAccount(
              bankId: bankId,
              name: 'TL Main',
              currency: CurrencyCode.tryCurrency,
              openingBalanceMinor: 200000,
            );
            await txRepo.addIncome(
              accountId: accId,
              amountMinor: 100000,
              currency: CurrencyCode.tryCurrency,
              date: DateTime.utc(2026, 4, 1),
              description: 'Bonus',
            );

            final customCatId = await todoRepo.createCategory(
              nameAr: 'صيانة',
              nameTr: 'Bakım',
              iconName: 'build',
              colorHex: '#DC2626',
            );
            final taskId = await todoRepo.createTask(
              title: 'Service car',
              description: 'Oil change',
              categoryId: customCatId,
              priority: TodoPriority.high,
              dueDate: DateTime.utc(2026, 4, 20, 9, 0),
              reminderAt: DateTime.utc(2026, 4, 20, 8, 0),
              notes: 'Bring warranty card',
            );
            await todoRepo.addCustomTemplate(
              const TodoTemplateItem(
                id: 'tpl_car',
                categoryKey: 'personal',
                titleAr: 'صيانة السيارة',
                titleTr: 'Araç bakımı',
                defaultPriority: 'high',
              ),
            );
            await todoRepo.updateNotificationSettings(
              upcomingMinutesBefore: 45,
              overdueNotifyHour: 10,
              overdueNotifyMinute: 30,
            );

            final backupSvc = BackupService(srcDb);
            final plainJson = await backupSvc.exportToJsonString();
            final plainRoot = jsonDecode(plainJson) as Map<String, dynamic>;
            expect(plainRoot['schemaVersion'], 6);

            // Plain v4 restore
            await BackupService(dstPlain).restoreFromRawString(plainJson);
            final plainTodo = TodoRepository(dstPlain);
            expect(
              await BankAccountRepository(
                dstPlain,
              ).computeAccountBalanceMinor(accId),
              300000,
            );
            expect(
              (await plainTodo.getCategoryById(customCatId))!.nameAr,
              'صيانة',
            );
            final plainTask = (await plainTodo.getTaskById(taskId))!;
            expect(plainTask.title, 'Service car');
            expect(plainTask.priority, 'high');
            expect((await plainTodo.getCustomTemplates()).single.id, 'tpl_car');
            expect(
              (await plainTodo.getNotificationSettings()).upcomingMinutesBefore,
              45,
            );

            // AES-256-GCM encrypted v4 restore
            const pwd = 'TodoBackup#Password2026';
            final encJson = await backupSvc.exportToJsonString(password: pwd);
            await BackupService(
              dstEnc,
            ).restoreFromRawString(encJson, password: pwd);
            final encTodo = TodoRepository(dstEnc);
            expect(
              await BankAccountRepository(
                dstEnc,
              ).computeAccountBalanceMinor(accId),
              300000,
            );
            expect((await encTodo.getTaskById(taskId))!.title, 'Service car');
            expect((await encTodo.getCustomTemplates()).single.id, 'tpl_car');

            // Helper to mutate a valid v4 backup JSON with a recomputed checksum
            String mutateTodoTask(
              void Function(Map<String, dynamic> task) mutator,
            ) {
              final root = jsonDecode(plainJson) as Map<String, dynamic>;
              final rawData = root['data'] as Map<String, dynamic>;
              final data = rawData.map(
                (k, v) => MapEntry(
                  k,
                  (v as List)
                      .map((e) => Map<String, dynamic>.from(e as Map))
                      .toList(),
                ),
              );
              mutator(data['todo_tasks']!.first);
              root['data'] = data;
              root['checksum'] = _sha256Checksum(data);
              return jsonEncode(root);
            }

            final validator = BackupService(dstPlain);
            await expectLater(
              () => validator.validateAndDecodeBackup(
                mutateTodoTask((t) => t['title'] = '   '),
              ),
              throwsA(isA<BackupException>()),
            );
            await expectLater(
              () => validator.validateAndDecodeBackup(
                mutateTodoTask((t) => t['priority'] = 'urgent'),
              ),
              throwsA(isA<BackupException>()),
            );
            await expectLater(
              () => validator.validateAndDecodeBackup(
                mutateTodoTask((t) => t['status'] = 'archived'),
              ),
              throwsA(isA<BackupException>()),
            );
            await expectLater(
              () => validator.validateAndDecodeBackup(
                mutateTodoTask((t) => t['categoryId'] = 99999),
              ),
              throwsA(isA<BackupException>()),
            );

            // Legacy v1, v2, and v3 backups restore cleanly into v4 DB
            final ts = DateTime(2026, 2, 10, 12, 0).toUtc().toIso8601String();
            final baseV1 = <String, List<Map<String, dynamic>>>{
              'banks': [
                {
                  'id': 1,
                  'name': 'Ziraat',
                  'type': 'bank',
                  'colorHex': '#0F766E',
                  'iconName': 'account_balance',
                  'notes': null,
                  'isActive': true,
                  'createdAt': ts,
                  'updatedAt': ts,
                },
              ],
              'accounts': [
                {
                  'id': 1,
                  'bankId': 1,
                  'name': 'TL',
                  'accountType': 'current',
                  'currency': 'TRY',
                  'openingBalanceMinor': 150000,
                  'description': null,
                  'isActive': true,
                  'createdAt': ts,
                  'updatedAt': ts,
                },
              ],
              'categories': [],
              'transactions': [],
              'transfers': [],
              'debts': [],
              'debt_installments': [],
              'debt_payments': [],
              'notification_rules': [],
              'monitored_bank_senders': [],
              'pending_bank_suggestions': [],
              'app_settings': [],
            };
            final v2Data = <String, List<Map<String, dynamic>>>{
              ...baseV1,
              'recurring_income_rules': [],
              'recurring_expense_rules': [],
              'recurring_occurrences': [],
              'subscriptions': [],
              'subscription_billing_periods': [],
            };
            final v3Data = <String, List<Map<String, dynamic>>>{
              ...v2Data,
              'statement_import_batches': [],
              'statement_import_files': [],
              'statement_import_rows': [],
              'statement_reconciliation_results': [],
              'statement_import_audit_logs': [],
            };

            for (final entry in [
              (version: 1, data: baseV1),
              (version: 2, data: v2Data),
              (version: 3, data: v3Data),
            ]) {
              final legacyRaw = jsonEncode({
                'format': BackupService.plainFormat,
                'schemaVersion': entry.version,
                'exportedAt': ts,
                'checksum': _sha256Checksum(entry.data),
                'data': entry.data,
              });
              final legacyDst = AppDatabase.forTesting(NativeDatabase.memory());
              try {
                await BackupService(legacyDst).restoreFromRawString(legacyRaw);
                expect(
                  await BankAccountRepository(
                    legacyDst,
                  ).computeAccountBalanceMinor(1),
                  150000,
                );
                expect(await TodoRepository(legacyDst).getTasks(), isEmpty);
              } finally {
                await legacyDst.close();
              }
            }
          } finally {
            driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
            await srcDb.close();
            await dstPlain.close();
            await dstEnc.close();
          }
        },
      );

      test(
        'Scenario 19: Complete financial isolation — Todo operations never mutate financial tables or balances',
        () async {
          final db = AppDatabase.forTesting(NativeDatabase.memory());
          try {
            final bankRepo = BankAccountRepository(db);
            final txRepo = TransactionRepository(db);
            final debtRepo = DebtRepository(db);
            final recRepo = RecurringRepository(db);
            final subRepo = SubscriptionRepository(db);
            final todoRepo = TodoRepository(db);

            final bankId = await bankRepo.createBank(name: 'Yapı Kredi');
            final tryAcc = await bankRepo.createAccount(
              bankId: bankId,
              name: 'TL Account',
              currency: CurrencyCode.tryCurrency,
              openingBalanceMinor: 500000,
            );
            await txRepo.addIncome(
              accountId: tryAcc,
              amountMinor: 250000,
              currency: CurrencyCode.tryCurrency,
              date: DateTime(2026, 4, 1),
              description: 'Salary',
            );
            await debtRepo.createDebt(
              counterparty: 'Ali',
              principalMinor: 100000,
              currency: CurrencyCode.tryCurrency,
              direction: 'owed_by_me',
              createdDate: DateTime(2026, 4, 1),
            );
            await recRepo.createIncomeRule(
              name: 'Monthly stipend',
              amountMinor: 50000,
              currency: CurrencyCode.tryCurrency,
              frequency: 'monthly',
              accountId: tryAcc,
              startDate: DateTime(2026, 4, 1),
            );
            await subRepo.createSubscription(
              name: 'Spotify',
              amountMinor: 5999,
              currency: CurrencyCode.tryCurrency,
              billingFrequency: 'monthly',
              startDate: DateTime(2026, 4, 1),
              accountId: tryAcc,
            );
            await db
                .into(db.statementImportBatches)
                .insert(StatementImportBatchesCompanion.insert());

            // Snapshot financial state BEFORE Todo operations
            final balanceBefore = await bankRepo.computeAccountBalanceMinor(
              tryAcc,
            );
            final txsBefore = await db.select(db.transactions).get();
            final debtsBefore = await db.select(db.debts).get();
            final recBefore = await db.select(db.recurringIncomeRules).get();
            final subsBefore = await db.select(db.subscriptions).get();
            final batchesBefore = await db
                .select(db.statementImportBatches)
                .get();

            // Perform heavy Todo lifecycle operations
            final catId = await todoRepo.createCategory(
              nameAr: 'اختبار',
              nameTr: 'Test',
            );
            final taskId = await todoRepo.createTask(
              title: 'Pay electricity bill (reminder only)',
              categoryId: catId,
              priority: TodoPriority.high,
              dueDate: DateTime(2026, 4, 15),
            );
            await todoRepo.updateTask(id: taskId, title: 'Edited reminder');
            await todoRepo.setTaskStatus(taskId, TodoStatus.inProgress);
            await todoRepo.postponeTask(taskId, DateTime(2026, 4, 20));
            await todoRepo.completeTask(taskId);
            await todoRepo.reopenTask(taskId);
            await todoRepo.deleteTask(taskId);
            await todoRepo.deleteCategory(catId);

            // Assert ALL financial records & balances are 100% unchanged
            expect(
              await bankRepo.computeAccountBalanceMinor(tryAcc),
              balanceBefore,
            );
            expect(await db.select(db.transactions).get(), txsBefore);
            expect(await db.select(db.debts).get(), debtsBefore);
            expect(await db.select(db.recurringIncomeRules).get(), recBefore);
            expect(await db.select(db.subscriptions).get(), subsBefore);
            expect(
              await db.select(db.statementImportBatches).get(),
              batchesBefore,
            );
          } finally {
            await db.close();
          }
        },
      );
    },
  );
}
