import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'tables.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [
    Banks,
    Accounts,
    Categories,
    Transactions,
    Transfers,
    Debts,
    DebtInstallments,
    DebtPayments,
    NotificationRules,
    MonitoredBankSenders,
    PendingBankSuggestions,
    AppSettings,
    DatabaseMigrations,
    RecurringIncomeRules,
    RecurringExpenseRules,
    RecurringOccurrences,
    Subscriptions,
    SubscriptionBillingPeriods,
    StatementImportBatches,
    StatementImportFiles,
    StatementImportRows,
    StatementReconciliationResults,
    StatementImportAuditLogs,
    TodoCategories,
    TodoTasks,
    TodoNotificationSettings,
    Budgets,
    BudgetPeriods,
    CalendarEvents,
    SavingsGoals,
    SavingsContributions,
    ReceiptAttachments,
    TransactionAllocations,
    MonthlyReviewSnapshots,
    ExchangeRates,
    DiagnosticSessionLogs,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(_openConnection());

  AppDatabase.forTesting(super.e);

  @override
  int get schemaVersion => 6;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
      await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_transactions_date_type ON transactions (date, type)',
      );
      await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_transactions_account_date ON transactions (account_id, date)',
      );
      await _recordMigration(1, 'Initial WhatMash normalized schema');
      await _recordMigration(
        2,
        'Added recurring income/expense rules, occurrences, and subscriptions',
      );
      await _recordMigration(
        3,
        'Added account identifiers and isolated statement import staging/reconciliation tables',
      );
      await _recordMigration(
        4,
        'Added Todo categories, tasks, and notification settings tables',
      );
      await _recordMigration(
        5,
        'Added budgets, calendar events, savings goals, receipts, split allocations, and monthly review snapshots',
      );
      await _recordMigration(
        6,
        'Added opening balance anchors, account archive/reconciliation fields, transaction void/reversal, statement rollback/chain metadata, exchange rates, and diagnostic audit logs',
      );
      await _seedDefaults();
      await _seedTodoDefaults();
    },
    onUpgrade: (Migrator m, int from, int to) async {
      await runMigrations(m, from, to);
    },
    beforeOpen: (OpeningDetails details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('PRAGMA journal_mode = WAL');
    },
  );

  /// Explicit testable migration runner for schema evolution.
  Future<void> runMigrations(Migrator m, int from, int to) async {
    for (var version = from + 1; version <= to; version++) {
      if (version == 2) {
        await m.createTable(recurringIncomeRules);
        await m.createTable(recurringExpenseRules);
        await m.createTable(recurringOccurrences);
        await m.createTable(subscriptions);
        await m.createTable(subscriptionBillingPeriods);
        await _recordMigration(
          2,
          'Added recurring income/expense rules, occurrences, and subscriptions',
        );
      } else if (version == 3) {
        await m.addColumn(accounts, accounts.maskedAccountNumber);
        await m.addColumn(accounts, accounts.accountIdentifier);
        await m.createTable(statementImportBatches);
        await m.createTable(statementImportFiles);
        await m.createTable(statementImportRows);
        await m.createTable(statementReconciliationResults);
        await m.createTable(statementImportAuditLogs);
        await _recordMigration(
          3,
          'Added account identifiers and isolated statement import staging/reconciliation tables',
        );
      } else if (version == 4) {
        await m.createTable(todoCategories);
        await m.createTable(todoTasks);
        await m.createTable(todoNotificationSettings);
        await m.createIndex(idxTodoTasksStatusDue);
        await m.createIndex(idxTodoTasksCategory);
        await _seedTodoDefaults();
        await _recordMigration(
          4,
          'Added Todo categories, tasks, and notification settings tables',
        );
      } else if (version == 5) {
        await m.createTable(budgets);
        await m.createTable(budgetPeriods);
        await m.createTable(calendarEvents);
        await m.createTable(savingsGoals);
        await m.createTable(savingsContributions);
        await m.createTable(receiptAttachments);
        await m.createTable(transactionAllocations);
        await m.createTable(monthlyReviewSnapshots);
        await m.createIndex(idxBudgetsActiveCurr);
        await m.createIndex(idxBudgetPeriodsYm);
        await m.createIndex(idxCalendarEventsStart);
        await m.createIndex(idxSavingsGoalsStatusCurr);
        await m.createIndex(idxSavingsContribGoalDate);
        await m.createIndex(idxReceiptsTx);
        await m.createIndex(idxReceiptsCatDate);
        await m.createIndex(idxAllocationsTx);
        await m.createIndex(idxAllocationsCat);
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_transactions_date_type ON transactions (date, type)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_transactions_account_date ON transactions (account_id, date)',
        );
        await _recordMigration(
          5,
          'Added budgets, calendar events, savings goals, receipts, split allocations, and monthly review snapshots',
        );
      } else if (version == 6) {
        await _addColumnIfMissing(m, accounts, accounts.openingBalanceDate);
        await _addColumnIfMissing(m, accounts, accounts.openingBalanceSource);
        await _addColumnIfMissing(m, accounts, accounts.lastReconciledAt);
        await _addColumnIfMissing(
          m,
          accounts,
          accounts.lastStatementBalanceMinor,
        );
        await _addColumnIfMissing(
          m,
          accounts,
          accounts.lastStatementBalanceDate,
        );
        await _addColumnIfMissing(m, accounts, accounts.isArchived);
        await _addColumnIfMissing(m, transactions, transactions.isVoided);
        await _addColumnIfMissing(m, transactions, transactions.voidedAt);
        await _addColumnIfMissing(m, transactions, transactions.voidReason);
        await _addColumnIfMissing(
          m,
          transactions,
          transactions.reversalOfTransactionId,
        );
        await _addColumnIfMissing(
          m,
          statementImportFiles,
          statementImportFiles.openingBalanceProvenance,
        );
        await _addColumnIfMissing(
          m,
          statementImportFiles,
          statementImportFiles.inferredOpeningBalanceDate,
        );
        await _addColumnIfMissing(
          m,
          statementImportFiles,
          statementImportFiles.chainMismatchCount,
        );
        await _addColumnIfMissing(
          m,
          statementImportFiles,
          statementImportFiles.rolledBackAt,
        );
        await m.createTable(exchangeRates);
        await m.createTable(diagnosticSessionLogs);
        await m.createIndex(idxExchangeRatesPairPub);
        await m.createIndex(idxDiagLogsSessionCreated);
        await _recordMigration(
          6,
          'Added opening balance anchors, account archive/reconciliation fields, transaction void/reversal, statement rollback/chain metadata, exchange rates, and diagnostic audit logs',
        );
      } else {
        await _recordMigration(version, 'Migrated schema to version $version');
      }
    }
  }

  /// Idempotently adds [column] to [table] so sequential upgrades from v1/v2/v3
  /// (where `createTable` already used latest columns) never fail with
  /// duplicate-column errors.
  Future<void> _addColumnIfMissing(
    Migrator m,
    TableInfo table,
    GeneratedColumn column,
  ) async {
    final rows = await customSelect(
      'PRAGMA table_info("${table.actualTableName}")',
    ).get();
    final existing = rows.map((r) => r.read<String>('name')).toSet();
    if (!existing.contains(column.name)) {
      await m.addColumn(table, column);
    }
  }

  Future<void> _recordMigration(int version, String description) async {
    await into(databaseMigrations).insert(
      DatabaseMigrationsCompanion.insert(
        version: Value(version),
        description: description,
      ),
      mode: InsertMode.insertOrReplace,
    );
  }

  Future<void> _seedDefaults() async {
    final now = DateTime.now();

    final defaultExpenseGroups = <CategoriesCompanion>[
      _cat('المنزل', 'Ev / Hane', 'home', '#0F766E', 1, 'expense', now),
      _cat('شخصي', 'Kişisel', 'person', '#0284C7', 2, 'expense', now),
      _cat('التسوق', 'Alışveriş', 'shopping_bag', '#7C3AED', 3, 'expense', now),
      _cat(
        'المواصلات',
        'Ulaşım',
        'directions_car',
        '#D97706',
        4,
        'expense',
        now,
      ),
      _cat('الطعام', 'Yemek', 'restaurant', '#DC2626', 5, 'expense', now),
      _cat(
        'الفواتير',
        'Faturalar',
        'receipt_long',
        '#4338CA',
        6,
        'expense',
        now,
      ),
      _cat('الصحة', 'Sağlık', 'local_hospital', '#059669', 7, 'expense', now),
      _cat('التعليم', 'Eğitim', 'school', '#2563EB', 8, 'expense', now),
      _cat('الترفيه', 'Eğlence', 'movie', '#DB2777', 9, 'expense', now),
      _cat('أخرى', 'Diğer', 'more_horiz', '#64748B', 10, 'expense', now),
    ];

    final defaultIncomeCategories = <CategoriesCompanion>[
      _cat('الراتب', 'Maaş', 'payments', '#15803D', 1, 'income', now),
      _cat('عمل حر', 'Serbest Çalışma', 'work', '#0D9488', 2, 'income', now),
      _cat(
        'دخل شخصي',
        'Kişisel Gelir',
        'account_balance_wallet',
        '#0284C7',
        3,
        'income',
        now,
      ),
      _cat(
        'مقبوضات أخرى',
        'Diğer Gelirler',
        'add_circle_outline',
        '#64748B',
        4,
        'income',
        now,
      ),
    ];

    await batch((b) {
      b.insertAll(categories, [
        ...defaultExpenseGroups,
        ...defaultIncomeCategories,
      ]);
      b.insertAll(notificationRules, [
        NotificationRulesCompanion.insert(
          ruleType: 'daily',
          title: 'Daily Expense Check-in',
          hour: const Value(21),
          minute: const Value(0),
          isEnabled: const Value(true),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
        NotificationRulesCompanion.insert(
          ruleType: 'monthly',
          title: 'Monthly Review - Day 1',
          hour: const Value(10),
          minute: const Value(0),
          dayOfMonth: const Value(1),
          isEnabled: const Value(true),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
        NotificationRulesCompanion.insert(
          ruleType: 'monthly',
          title: 'Monthly Review - Day 15',
          hour: const Value(10),
          minute: const Value(0),
          dayOfMonth: const Value(15),
          isEnabled: const Value(true),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
        NotificationRulesCompanion.insert(
          ruleType: 'monthly',
          title: 'Monthly Review - Day 30',
          hour: const Value(10),
          minute: const Value(0),
          dayOfMonth: const Value(30),
          isEnabled: const Value(true),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
        NotificationRulesCompanion.insert(
          ruleType: 'debt_reminder',
          title: 'Upcoming Debt / Installment Reminder',
          hour: const Value(9),
          minute: const Value(30),
          daysBeforeDue: const Value(2),
          isEnabled: const Value(true),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      ]);
      b.insertAll(appSettings, [
        AppSettingsCompanion.insert(
          key: 'locale',
          value: 'ar',
          updatedAt: Value(now),
        ),
        AppSettingsCompanion.insert(
          key: 'theme_mode',
          value: 'system',
          updatedAt: Value(now),
        ),
        AppSettingsCompanion.insert(
          key: 'sms_monitoring_enabled',
          value: 'false',
          updatedAt: Value(now),
        ),
        AppSettingsCompanion.insert(
          key: 'notification_monitoring_enabled',
          value: 'false',
          updatedAt: Value(now),
        ),
      ]);
    });
  }

  CategoriesCompanion _cat(
    String nameAr,
    String nameTr,
    String icon,
    String color,
    int order,
    String kind,
    DateTime now,
  ) {
    return CategoriesCompanion.insert(
      nameAr: nameAr,
      nameTr: nameTr,
      kind: Value(kind),
      iconName: Value(icon),
      colorHex: Value(color),
      sortOrder: Value(order),
      isSystem: const Value(true),
      createdAt: Value(now),
      updatedAt: Value(now),
    );
  }

  /// Idempotently seeds the 10 built-in Todo categories and singleton settings.
  Future<void> _seedTodoDefaults() async {
    final now = DateTime.now();
    final existingCats = await select(todoCategories).get();
    if (existingCats.isEmpty) {
      await batch((b) {
        b.insertAll(todoCategories, [
          _todoCat('برمجة', 'Programlama', 'code', '#0284C7', 1, now),
          _todoCat('دراسة', 'Ders Çalışma', 'school', '#7C3AED', 2, now),
          _todoCat('تنظيف', 'Temizlik', 'cleaning_services', '#0D9488', 3, now),
          _todoCat('عمل', 'İş', 'work', '#4338CA', 4, now),
          _todoCat('رياضة', 'Spor', 'fitness_center', '#15803D', 5, now),
          _todoCat('تسوق', 'Alışveriş', 'shopping_bag', '#D97706', 6, now),
          _todoCat('قراءة', 'Okuma', 'menu_book', '#059669', 7, now),
          _todoCat('شخصي', 'Kişisel', 'person', '#0F766E', 8, now),
          _todoCat('مواعيد', 'Randevular', 'event', '#DC2626', 9, now),
          _todoCat('أخرى', 'Diğer', 'more_horiz', '#64748B', 10, now),
        ]);
      });
    }

    final existingSettings = await (select(
      todoNotificationSettings,
    )..where((s) => s.id.equals(1))).getSingleOrNull();
    if (existingSettings == null) {
      await into(todoNotificationSettings).insert(
        TodoNotificationSettingsCompanion.insert(
          id: const Value(1),
          updatedAt: Value(now),
        ),
        mode: InsertMode.insertOrIgnore,
      );
    }
  }

  TodoCategoriesCompanion _todoCat(
    String nameAr,
    String nameTr,
    String icon,
    String color,
    int order,
    DateTime now,
  ) {
    return TodoCategoriesCompanion.insert(
      nameAr: nameAr,
      nameTr: nameTr,
      iconName: Value(icon),
      colorHex: Value(color),
      sortOrder: Value(order),
      isSystem: const Value(true),
      createdAt: Value(now),
      updatedAt: Value(now),
    );
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'whatmash.db'));
    return NativeDatabase.createInBackground(file);
  });
}
