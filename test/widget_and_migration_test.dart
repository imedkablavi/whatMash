import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart'
    show OpeningDetails, QueryExecutorUser, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:timezone/timezone.dart' as tz;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/providers/app_providers.dart';
import 'package:whatmash/router/app_router.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/native_bridge_service.dart';
import 'package:whatmash/services/notification_service.dart';
import 'package:whatmash/services/widget_sync_service.dart';

class _FakeWidgetBridge extends NativeBridgeService {
  final List<Map<String, dynamic>> pushedSnapshots = [];
  bool notificationGranted = true;
  bool exactAlarmAllowed = true;
  int sdkInt = 34;

  @override
  Future<bool> updateWidgetSnapshot(Map<String, dynamic> snapshot) async {
    pushedSnapshots.add(Map<String, dynamic>.from(snapshot));
    return true;
  }

  @override
  Future<String> getDeviceTimezone() async => 'UTC';

  @override
  Future<bool> isNotificationPermissionGranted() async => notificationGranted;

  @override
  Future<bool> canScheduleExactAlarms() async => exactAlarmAllowed;

  @override
  Future<int> getAndroidSdkInt() async => sdkInt;
}

class _ScheduledCall {
  const _ScheduledCall({
    required this.id,
    required this.title,
    required this.body,
    required this.channelId,
    required this.payload,
  });

  final int id;
  final String title;
  final String body;
  final String channelId;
  final String payload;
}

class _FakeNotificationAdapter implements NotificationClientAdapter {
  final List<_ScheduledCall> scheduled = [];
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
      _ScheduledCall(
        id: id,
        title: title,
        body: body,
        channelId: channelId,
        payload: payload,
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

dynamic _canonicalize(dynamic value) {
  if (value is Map) {
    final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
    return {for (final k in sortedKeys) k: _canonicalize(value[k])};
  }
  if (value is List) return value.map(_canonicalize).toList();
  return value;
}

class _V1RawUser implements QueryExecutorUser {
  const _V1RawUser();

  @override
  int get schemaVersion => 1;

  @override
  Future<void> beforeOpen(dynamic executor, OpeningDetails details) async {}
}

String _sha256Checksum(Map<String, List<Map<String, dynamic>>> data) {
  return crypto.sha256
      .convert(utf8.encode(jsonEncode(_canonicalize(data))))
      .toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Widget Snapshot & Privacy Contract', () {
    late AppDatabase db;
    late _FakeWidgetBridge bridge;
    late WidgetSyncService widgetSync;
    late BankAccountRepository bankRepo;
    late TransactionRepository txRepo;
    late DebtRepository debtRepo;
    late RecurringRepository recurringRepo;
    late SubscriptionRepository subRepo;

    late int bankId;
    late int tryAcc;
    late int tryAcc2;
    late int usdAcc;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      bridge = _FakeWidgetBridge();
      widgetSync = WidgetSyncService(db, nativeBridge: bridge);
      bankRepo = BankAccountRepository(db);
      txRepo = TransactionRepository(db);
      debtRepo = DebtRepository(db);
      recurringRepo = RecurringRepository(db);
      subRepo = SubscriptionRepository(db);

      bankId = await bankRepo.createBank(name: 'Ziraat TR001234567890');
      tryAcc = await bankRepo.createAccount(
        bankId: bankId,
        name: 'IBAN-SECRET-1234',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 100000,
      );
      tryAcc2 = await bankRepo.createAccount(
        bankId: bankId,
        name: 'Savings TL',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 0,
      );
      usdAcc = await bankRepo.createAccount(
        bankId: bankId,
        name: 'USD-SECRET-9999',
        currency: CurrencyCode.usd,
        openingBalanceMinor: 0,
      );
    });

    tearDown(() async {
      widgetSync.dispose();
      await db.close();
    });

    test(
      'WidgetSnapshot contains exact 13 pre-formatted keys with zero raw transactions, account numbers, or SMS text',
      () async {
        await txRepo.addIncome(
          accountId: tryAcc,
          amountMinor: 1450000, // ₺14,500.00
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 10),
          description: 'SECRET_SMS_TEXT_SALARY',
          notes: 'CONFIDENTIAL_NOTE',
        );
        await txRepo.addExpense(
          accountId: usdAcc,
          amountMinor: 2550, // $25.50
          currency: CurrencyCode.usd,
          date: DateTime(2026, 3, 11),
          description: 'RAW_MERCHANT_DESCRIPTION',
        );
        await subRepo.createSubscription(
          name: 'Hosting',
          amountMinor: 120000, // ₺1,200/yr -> ₺100.00/mo
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'annual',
          startDate: DateTime(2026, 1, 1),
          accountId: tryAcc,
        );
        await subRepo.createSubscription(
          name: 'iCloud',
          amountMinor: 299, // $2.99/mo
          currency: CurrencyCode.usd,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: usdAcc,
        );

        // Transfer & debt repayment MUST be excluded from widget income/outcome
        await txRepo.addTransfer(
          sourceAccountId: tryAcc,
          destinationAccountId: tryAcc2,
          sourceAmountMinor: 50000,
          destinationAmountMinor: 50000,
          date: DateTime(2026, 3, 12),
        );
        final debtId = await debtRepo.createDebt(
          counterparty: 'SECRET_PERSON',
          principalMinor: 20000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 3, 1),
          linkedAccountId: tryAcc,
        );
        await debtRepo.recordPayment(
          debtId: debtId,
          amountMinor: 10000,
          accountId: tryAcc,
          paymentDate: DateTime(2026, 3, 12),
        );

        final snapshot = await widgetSync.buildSnapshot(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
          periodLabel: '2026-03',
          localeCode: 'tr',
          updatedAt: DateTime(2026, 3, 15, 9, 5),
        );
        final map = snapshot.toMap();

        expect(map.keys.toSet(), {
          'hasData',
          'locale',
          'periodLabel',
          'incomeTry',
          'incomeUsd',
          'hasIncomeUsd',
          'outcomeTry',
          'outcomeUsd',
          'hasOutcomeUsd',
          'subscriptionsTry',
          'subscriptionsUsd',
          'hasSubscriptionsUsd',
          'updatedAtLabel',
        });
        expect(map['hasData'], isTrue);
        expect(map['locale'], 'tr');
        expect(map['periodLabel'], '2026-03');
        expect(map['incomeTry'], '₺14,500.00');
        expect(map['incomeUsd'], r'$0.00');
        expect(map['hasIncomeUsd'], isFalse);
        expect(map['outcomeTry'], '₺0.00');
        expect(map['outcomeUsd'], r'$25.50');
        expect(map['hasOutcomeUsd'], isTrue);
        expect(map['subscriptionsTry'], '₺100.00');
        expect(map['subscriptionsUsd'], r'$2.99');
        expect(map['hasSubscriptionsUsd'], isTrue);
        expect(map['updatedAtLabel'], '09:05');

        final serialized = jsonEncode(map);
        expect(serialized, isNot(contains('IBAN-SECRET-1234')));
        expect(serialized, isNot(contains('USD-SECRET-9999')));
        expect(serialized, isNot(contains('TR001234567890')));
        expect(serialized, isNot(contains('SECRET_SMS_TEXT_SALARY')));
        expect(serialized, isNot(contains('CONFIDENTIAL_NOTE')));
        expect(serialized, isNot(contains('RAW_MERCHANT_DESCRIPTION')));
        expect(serialized, isNot(contains('SECRET_PERSON')));
      },
    );

    test(
      'Widget sync updates after confirmed tx, recurring posting, subscription payment, and backup restore',
      () async {
        final start = DateTime(2026, 3, 1);
        final end = DateTime(2026, 3, 31, 23, 59, 59);

        // 1. Confirmed transaction
        await txRepo.addIncome(
          accountId: tryAcc,
          amountMinor: 200000, // ₺2,000.00
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 3, 2),
        );
        await widgetSync.syncSnapshot(
          start: start,
          end: end,
          periodLabel: '2026-03',
          localeCode: 'ar',
        );
        expect(bridge.pushedSnapshots.last['incomeTry'], '₺2,000.00');

        // 2. Recurring auto income posting
        await recurringRepo.createIncomeRule(
          name: 'Salary',
          amountMinor: 1450000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: tryAcc,
          recordingMode: 'automatic',
          startDate: DateTime(2026, 3, 1),
        );
        await recurringRepo.processDueOccurrences(now: DateTime(2026, 3, 10));
        await widgetSync.syncSnapshot(
          start: start,
          end: end,
          periodLabel: '2026-03',
          localeCode: 'ar',
        );
        expect(bridge.pushedSnapshots.last['incomeTry'], '₺16,500.00');

        // 3. Subscription payment
        final subId = await subRepo.createSubscription(
          name: 'Netflix',
          amountMinor: 20000,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 3, 1),
          accountId: tryAcc,
        );
        await subRepo.processDueBillingPeriods(now: DateTime(2026, 3, 10));
        final unpaid = (await subRepo.getBillingHistory(
          subscriptionId: subId,
        )).firstWhere((p) => p.status == 'unpaid');
        await subRepo.markPeriodPaid(
          unpaid.id,
          accountId: tryAcc,
          paidAt: DateTime(2026, 3, 10),
        );
        await widgetSync.syncSnapshot(
          start: start,
          end: end,
          periodLabel: '2026-03',
          localeCode: 'ar',
        );
        expect(bridge.pushedSnapshots.last['outcomeTry'], '₺200.00');
        expect(bridge.pushedSnapshots.last['subscriptionsTry'], '₺200.00');

        // 4. Backup restore into fresh DB + widget sync
        final backupJson = await BackupService(db).exportToJsonString();
        final restoredDb = AppDatabase.forTesting(NativeDatabase.memory());
        try {
          await BackupService(restoredDb).restoreFromRawString(backupJson);
          final restoredBridge = _FakeWidgetBridge();
          final restoredSync = WidgetSyncService(
            restoredDb,
            nativeBridge: restoredBridge,
          );
          await restoredSync.syncSnapshot(
            start: start,
            end: end,
            periodLabel: '2026-03',
            localeCode: 'ar',
          );
          restoredSync.dispose();
          expect(
            restoredBridge.pushedSnapshots.last['incomeTry'],
            '₺16,500.00',
          );
          expect(restoredBridge.pushedSnapshots.last['outcomeTry'], '₺200.00');
          expect(
            restoredBridge.pushedSnapshots.last['subscriptionsTry'],
            '₺200.00',
          );
        } finally {
          await restoredDb.close();
        }
      },
    );

    test(
      'scheduleSync debounces multiple rapid updates into a single bridge push',
      () async {
        final start = DateTime(2026, 3, 1);
        final end = DateTime(2026, 3, 31);
        for (var i = 0; i < 4; i++) {
          widgetSync.scheduleSync(
            start: start,
            end: end,
            periodLabel: '2026-03',
            localeCode: 'tr',
            delay: const Duration(milliseconds: 50),
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 180));
        expect(bridge.pushedSnapshots.length, 1);
      },
    );
  });

  group('Widget Deep-Link Navigation Contract', () {
    const methodChannel = MethodChannel('com.whatmash.app/native');
    const navEventChannel = MethodChannel('com.whatmash.app/navigation');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(navEventChannel, null);
    });

    test(
      'consumeInitialRoute and navigationRouteStream map cleanly to /income, /expenses, /subscriptions',
      () async {
        final queuedInitial = ['/income', '/expenses', '/subscriptions'];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(methodChannel, (call) async {
              if (call.method == 'consumeInitialRoute') {
                return queuedInitial.isEmpty ? null : queuedInitial.removeAt(0);
              }
              return null;
            });

        final bridge = NativeBridgeService();
        expect(await bridge.consumeInitialRoute(), '/income');
        expect(await bridge.consumeInitialRoute(), '/expenses');
        expect(await bridge.consumeInitialRoute(), '/subscriptions');
        expect(await bridge.consumeInitialRoute(), isNull);

        // Stream contract for warm resume navigation
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(navEventChannel, (call) async {
              if (call.method == 'listen') {
                final messenger = TestDefaultBinaryMessengerBinding
                    .instance
                    .defaultBinaryMessenger;
                const codec = StandardMethodCodec();
                for (final route in [
                  '/income',
                  '/expenses',
                  '/subscriptions',
                ]) {
                  await messenger.handlePlatformMessage(
                    navEventChannel.name,
                    codec.encodeSuccessEnvelope(route),
                    (_) {},
                  );
                }
                return null;
              }
              return null;
            });

        final received = await bridge.navigationRouteStream.take(3).toList();
        expect(received, ['/income', '/expenses', '/subscriptions']);

        // Verify GoRouter configuration contains matching routes
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        try {
          final router = container.read(appRouterProvider);
          for (final path in ['/income', '/expenses', '/subscriptions']) {
            final match = router.configuration.findMatch(Uri.parse(path));
            expect(match.isNotEmpty, isTrue, reason: 'Route $path must exist');
          }
        } finally {
          container.dispose();
          await db.close();
        }
      },
    );
  });

  group('Real SQLite v1 → v2 Schema Migration (Temp File)', () {
    test(
      'Upgrades a real v1 SQLite file to v2, preserves all v1 rows and balances, and enables all 5 new v2 tables',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('wm_v1_to_v2_');
        final dbFile = File(p.join(tempDir.path, 'whatmash_v1.db'));
        final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

        try {
          final epoch =
              DateTime(2026, 2, 1, 10, 0).millisecondsSinceEpoch ~/ 1000;

          // Step 1: Create raw v1 SQLite file with ALL 13 v1 tables & PRAGMA user_version = 1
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
            ''');
              rawDb.execute('''
              CREATE TABLE accounts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                bank_id INTEGER NOT NULL REFERENCES banks(id),
                name TEXT NOT NULL,
                account_type TEXT NOT NULL DEFAULT 'current',
                currency TEXT NOT NULL,
                opening_balance_minor INTEGER NOT NULL DEFAULT 0,
                description TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
            ''');
              rawDb.execute('''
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
            ''');
              rawDb.execute('''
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
            ''');
              rawDb.execute('''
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
            ''');
              rawDb.execute('''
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
            ''');
              rawDb.execute('''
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
            ''');
              rawDb.execute('''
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
            ''');
              rawDb.execute('''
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
            ''');
              rawDb.execute('''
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
            ''');
              rawDb.execute('''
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
            ''');
              rawDb.execute('''
              CREATE TABLE app_settings (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL,
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
            ''');
              rawDb.execute('''
              CREATE TABLE database_migrations (
                version INTEGER PRIMARY KEY NOT NULL,
                description TEXT NOT NULL,
                applied_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
            ''');

              // Seed real v1 user records
              rawDb.execute(
                "INSERT INTO database_migrations (version, description, applied_at) VALUES (1, 'Initial WhatMash normalized schema', $epoch);",
              );
              rawDb.execute(
                "INSERT INTO app_settings (key, value, updated_at) VALUES ('locale', 'tr', $epoch);",
              );
              rawDb.execute(
                "INSERT INTO banks (id, name, type, created_at, updated_at) VALUES (1, 'Ziraat Bankası', 'bank', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, created_at, updated_at) VALUES (1, 1, 'Vadesiz TL', 'TRY', 100000, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, created_at, updated_at) VALUES (2, 1, 'Dolar Hesabı', 'USD', 50000, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO categories (id, name_ar, name_tr, kind, is_system, created_at, updated_at) VALUES (1, 'الراتب', 'Maaş', 'income', 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO categories (id, name_ar, name_tr, kind, is_system, created_at, updated_at) VALUES (2, 'الطعام', 'Yemek', 'expense', 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, category_id, amount_minor, currency, description, date, source, created_at, updated_at) VALUES (1, 'income', 1, 1, 1450000, 'TRY', 'V1 Salary', $epoch, 'manual', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, category_id, amount_minor, currency, description, date, source, created_at, updated_at) VALUES (2, 'expense', 1, 2, 12550, 'TRY', 'V1 Groceries', $epoch, 'manual', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO debts (id, counterparty, principal_minor, currency, direction, created_date, linked_account_id, status, created_at, updated_at) VALUES (1, 'Ahmet', 300000, 'TRY', 'owed_by_me', $epoch, 1, 'active', $epoch, $epoch);",
              );
              rawDb.execute('PRAGMA user_version = 1;');
            },
          );
          // Open raw executor with schemaVersion=1 user so setup executes and
          // PRAGMA user_version remains 1 without triggering AppDatabase v2 upgrade.
          await rawExecutor.ensureOpen(const _V1RawUser());
          await rawExecutor.close();

          // Step 2: Reopen the real v1 SQLite file using AppDatabase (schemaVersion 4)
          final migratedDb = AppDatabase.forTesting(NativeDatabase(dbFile));
          try {
            // Force migration execution
            final userVersionRows = await migratedDb
                .customSelect('PRAGMA user_version')
                .get();
            expect(userVersionRows.single.read<int>('user_version'), 6);

            // database_migrations MUST contain v1 through v6
            final migrations = await migratedDb
                .select(migratedDb.databaseMigrations)
                .get();
            expect(migrations.map((m) => m.version).toSet(), {
              1,
              2,
              3,
              4,
              5,
              6,
            });

            // Foreign key integrity check passes
            final fkIssues = await migratedDb
                .customSelect('PRAGMA foreign_key_check')
                .get();
            expect(fkIssues, isEmpty);

            // Verify ALL v1 user data is preserved intact
            final settings = await migratedDb
                .select(migratedDb.appSettings)
                .get();
            expect(settings.single.key, 'locale');
            expect(settings.single.value, 'tr');

            final bankRepo = BankAccountRepository(migratedDb);
            final txRepo = TransactionRepository(migratedDb);
            final debtRepo = DebtRepository(migratedDb);

            final banks = await bankRepo.getBanks();
            expect(banks, hasLength(1));
            expect(banks.single.name, 'Ziraat Bankası');

            // Exact balance: opening 100000 + income 1450000 - expense 12550 = 1537450
            expect(await bankRepo.computeAccountBalanceMinor(1), 1537450);
            expect(await bankRepo.computeAccountBalanceMinor(2), 50000);

            final txs = await txRepo.getTransactions();
            expect(txs, hasLength(2));

            final debtSummary = (await debtRepo.getDebtSummary(1))!;
            expect(debtSummary.debt.counterparty, 'Ahmet');
            expect(debtSummary.remainingMinor, 300000);

            // Verify ALL 5 new v2 tables exist and accept inserts cleanly
            final tablesRows = await migratedDb
                .customSelect(
                  "SELECT name FROM sqlite_master WHERE type = 'table'",
                )
                .get();
            final tableNames = tablesRows
                .map((r) => r.read<String>('name'))
                .toSet();
            expect(
              tableNames,
              containsAll([
                'recurring_income_rules',
                'recurring_expense_rules',
                'recurring_occurrences',
                'subscriptions',
                'subscription_billing_periods',
              ]),
            );

            final recRepo = RecurringRepository(migratedDb);
            final subRepo = SubscriptionRepository(migratedDb);

            await recRepo.createIncomeRule(
              name: 'Post-Migration Salary',
              amountMinor: 1450000,
              currency: CurrencyCode.tryCurrency,
              frequency: 'monthly',
              dayOfMonth: 1,
              accountId: 1,
              categoryId: 1,
              recordingMode: 'automatic',
              startDate: DateTime(2026, 3, 1),
            );
            await recRepo.createExpenseRule(
              name: 'Post-Migration Rent',
              amountMinor: 800000,
              currency: CurrencyCode.tryCurrency,
              frequency: 'monthly',
              dayOfMonth: 5,
              accountId: 1,
              categoryId: 2,
              recordingMode: 'confirmation',
              startDate: DateTime(2026, 3, 5),
            );
            final recResult = await recRepo.processDueOccurrences(
              now: DateTime(2026, 3, 10),
            );
            expect(recResult, (autoPosted: 1, pendingCreated: 1));
            expect(await recRepo.getOccurrences(), hasLength(2));

            final subId = await subRepo.createSubscription(
              name: 'Post-Migration Netflix',
              amountMinor: 22999,
              currency: CurrencyCode.tryCurrency,
              billingFrequency: 'monthly',
              startDate: DateTime(2026, 3, 1),
              accountId: 1,
            );
            await subRepo.processDueBillingPeriods(now: DateTime(2026, 3, 10));
            expect(
              await subRepo.getBillingHistory(subscriptionId: subId),
              isNotEmpty,
            );

            // Exact migrated balance after new v2 auto income: 1537450 + 1450000 = 2987450
            expect(await bankRepo.computeAccountBalanceMinor(1), 2987450);
          } finally {
            await migratedDb.close();
          }
        } finally {
          driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
          await tempDir.delete(recursive: true);
        }
      },
    );
  });

  group('Backup & Restore Compatibility (v2 Plain, Encrypted, & v1 Legacy)', () {
    late AppDatabase srcDb;
    late AppDatabase dstDb;

    setUp(() async {
      srcDb = AppDatabase.forTesting(NativeDatabase.memory());
      dstDb = AppDatabase.forTesting(NativeDatabase.memory());
    });

    tearDown(() async {
      await srcDb.close();
      await dstDb.close();
    });

    Future<({int tryAcc, int usdAcc})> seedV2Data(AppDatabase db) async {
      final bankRepo = BankAccountRepository(db);
      final recRepo = RecurringRepository(db);
      final subRepo = SubscriptionRepository(db);

      final bankId = await bankRepo.createBank(name: 'Yapı Kredi');
      final tryAcc = await bankRepo.createAccount(
        bankId: bankId,
        name: 'TL Main',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 100000,
      );
      final usdAcc = await bankRepo.createAccount(
        bankId: bankId,
        name: 'USD Main',
        currency: CurrencyCode.usd,
        openingBalanceMinor: 20000,
      );

      await recRepo.createIncomeRule(
        name: 'Salary',
        amountMinor: 1450000,
        currency: CurrencyCode.tryCurrency,
        frequency: 'monthly',
        dayOfMonth: 1,
        accountId: tryAcc,
        recordingMode: 'automatic',
        startDate: DateTime(2026, 3, 1),
      );
      await recRepo.createExpenseRule(
        name: 'Rent',
        amountMinor: 800000,
        currency: CurrencyCode.tryCurrency,
        frequency: 'monthly',
        dayOfMonth: 5,
        accountId: tryAcc,
        recordingMode: 'confirmation',
        startDate: DateTime(2026, 3, 5),
      );
      await recRepo.processDueOccurrences(now: DateTime(2026, 3, 10));

      final subId = await subRepo.createSubscription(
        name: 'Hosting',
        amountMinor: 120000,
        currency: CurrencyCode.tryCurrency,
        billingFrequency: 'annual',
        startDate: DateTime(2026, 3, 1),
        accountId: tryAcc,
      );
      await subRepo.createSubscription(
        name: 'iCloud',
        amountMinor: 299,
        currency: CurrencyCode.usd,
        billingFrequency: 'monthly',
        startDate: DateTime(2026, 3, 1),
        accountId: usdAcc,
      );
      await subRepo.processDueBillingPeriods(now: DateTime(2026, 3, 10));
      final hostingUnpaid = (await subRepo.getBillingHistory(
        subscriptionId: subId,
      )).firstWhere((p) => p.status == 'unpaid');
      await subRepo.markPeriodPaid(
        hostingUnpaid.id,
        accountId: tryAcc,
        paidAt: DateTime(2026, 3, 10),
      );

      return (tryAcc: tryAcc, usdAcc: usdAcc);
    }

    test(
      'Plain v2 backup and restore preserves all recurring rules, occurrences, subscriptions, billing periods, and exact balances',
      () async {
        final ids = await seedV2Data(srcDb);
        final expectedTryBalance = await BankAccountRepository(
          srcDb,
        ).computeAccountBalanceMinor(ids.tryAcc);
        final expectedUsdBalance = await BankAccountRepository(
          srcDb,
        ).computeAccountBalanceMinor(ids.usdAcc);
        expect(expectedTryBalance, 100000 + 1450000 - 120000);
        expect(expectedUsdBalance, 20000);

        final json = await BackupService(srcDb).exportToJsonString();
        await BackupService(dstDb).restoreFromRawString(json);

        final dstRec = RecurringRepository(dstDb);
        final dstSub = SubscriptionRepository(dstDb);
        final dstBank = BankAccountRepository(dstDb);

        expect(await dstRec.getIncomeRules(), hasLength(1));
        expect(await dstRec.getExpenseRules(), hasLength(1));
        expect(await dstRec.getOccurrences(), hasLength(2));
        expect(await dstSub.getSubscriptions(), hasLength(2));
        expect(
          await dstSub.getBillingHistory(),
          hasLength(
            await SubscriptionRepository(
              srcDb,
            ).getBillingHistory().then((v) => v.length),
          ),
        );

        expect(
          await dstBank.computeAccountBalanceMinor(ids.tryAcc),
          expectedTryBalance,
        );
        expect(
          await dstBank.computeAccountBalanceMinor(ids.usdAcc),
          expectedUsdBalance,
        );
      },
    );

    test(
      'AES-256-GCM encrypted v2 backup/restore preserves all v2 data and rejects wrong password',
      () async {
        final ids = await seedV2Data(srcDb);
        const password = 'WhatMash#Strong2026';

        final encrypted = await BackupService(
          srcDb,
        ).exportToJsonString(password: password);
        expect(encrypted, contains(BackupService.encryptedFormat));
        expect(encrypted, isNot(contains('Hosting')));

        await expectLater(
          () => BackupService(
            dstDb,
          ).restoreFromRawString(encrypted, password: 'wrong-password'),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              'decryption_failed',
            ),
          ),
        );

        await BackupService(
          dstDb,
        ).restoreFromRawString(encrypted, password: password);

        final dstRec = RecurringRepository(dstDb);
        final dstSub = SubscriptionRepository(dstDb);
        final dstBank = BankAccountRepository(dstDb);

        expect(await dstRec.getIncomeRules(), hasLength(1));
        expect(await dstRec.getExpenseRules(), hasLength(1));
        expect(await dstRec.getOccurrences(), hasLength(2));
        expect(await dstSub.getSubscriptions(), hasLength(2));
        expect(
          await dstBank.computeAccountBalanceMinor(ids.tryAcc),
          100000 + 1450000 - 120000,
        );
        expect(await dstBank.computeAccountBalanceMinor(ids.usdAcc), 20000);
      },
    );

    test(
      'Backward-compatible v1 backup (missing all 5 v2 table keys, valid v1 checksum) restores cleanly into v2 DB',
      () async {
        final ts = DateTime(2026, 2, 10, 12, 0).toUtc().toIso8601String();
        final v1Data = <String, List<Map<String, dynamic>>>{
          'banks': [
            {
              'id': 1,
              'name': 'Ziraat Bankası',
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
              'name': 'TL Account',
              'accountType': 'current',
              'currency': 'TRY',
              'openingBalanceMinor': 50000,
              'description': null,
              'isActive': true,
              'createdAt': ts,
              'updatedAt': ts,
            },
          ],
          'categories': [
            {
              'id': 1,
              'nameAr': 'الراتب',
              'nameTr': 'Maaş',
              'customName': null,
              'kind': 'income',
              'iconName': 'payments',
              'colorHex': '#15803D',
              'description': null,
              'monthlyBudgetMinor': null,
              'budgetCurrency': 'TRY',
              'sortOrder': 1,
              'isArchived': false,
              'isSystem': true,
              'createdAt': ts,
              'updatedAt': ts,
            },
          ],
          'transactions': [
            {
              'id': 1,
              'type': 'income',
              'accountId': 1,
              'categoryId': 1,
              'amountMinor': 1450000,
              'currency': 'TRY',
              'description': 'Legacy v1 salary',
              'date': ts,
              'notes': null,
              'reference': null,
              'source': 'manual',
              'dedupeKey': null,
              'createdAt': ts,
              'updatedAt': ts,
            },
          ],
          'transfers': [],
          'debts': [],
          'debt_installments': [],
          'debt_payments': [],
          'notification_rules': [],
          'monitored_bank_senders': [],
          'pending_bank_suggestions': [],
          'app_settings': [
            {'key': 'locale', 'value': 'ar', 'updatedAt': ts},
          ],
        };

        final v1Payload = jsonEncode({
          'format': BackupService.plainFormat,
          'schemaVersion': 1,
          'exportedAt': ts,
          'checksum': _sha256Checksum(v1Data),
          'data': v1Data,
        });

        await BackupService(dstDb).restoreFromRawString(v1Payload);

        final dstBank = BankAccountRepository(dstDb);
        final dstRec = RecurringRepository(dstDb);
        final dstSub = SubscriptionRepository(dstDb);

        expect(await dstBank.computeAccountBalanceMinor(1), 1500000);
        expect(await dstRec.getIncomeRules(), isEmpty);
        expect(await dstRec.getExpenseRules(), isEmpty);
        expect(await dstRec.getOccurrences(), isEmpty);
        expect(await dstSub.getSubscriptions(), isEmpty);
        expect(await dstSub.getBillingHistory(), isEmpty);
      },
    );
  });

  group('Notification Reminders for Recurring & Subscriptions', () {
    late AppDatabase db;
    late _FakeWidgetBridge bridge;
    late _FakeNotificationAdapter adapter;
    late NotificationService service;
    late BankAccountRepository bankRepo;
    late RecurringRepository recRepo;
    late SubscriptionRepository subRepo;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      bridge = _FakeWidgetBridge();
      adapter = _FakeNotificationAdapter();
      service = NotificationService(db, nativeBridge: bridge, adapter: adapter);
      bankRepo = BankAccountRepository(db);
      recRepo = RecurringRepository(db);
      subRepo = SubscriptionRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'rescheduleAllRules schedules recurring income (6000+), recurring expense (7000+), and subscription (8000+) reminders cleanly',
      () async {
        final bankId = await bankRepo.createBank(name: 'Ziraat');
        final accId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'TL',
          currency: CurrencyCode.tryCurrency,
        );

        final soon = DateTime.now().add(const Duration(days: 5));
        final incId = await recRepo.createIncomeRule(
          name: 'Salary',
          amountMinor: 1450000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: accId,
          startDate: soon,
        );
        final pausedInc = await recRepo.createIncomeRule(
          name: 'Paused Salary',
          amountMinor: 500000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: accId,
          startDate: soon,
        );
        await recRepo.setIncomeRuleStatus(pausedInc, 'paused');

        final expId = await recRepo.createExpenseRule(
          name: 'Rent',
          amountMinor: 800000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: accId,
          startDate: soon,
        );

        final subId = await subRepo.createSubscription(
          name: 'Netflix',
          amountMinor: 22999,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: soon,
          accountId: accId,
          reminderEnabled: true,
          reminderDaysBefore: 2,
        );
        await subRepo.createSubscription(
          name: 'Muted Sub',
          amountMinor: 9900,
          currency: CurrencyCode.tryCurrency,
          billingFrequency: 'monthly',
          startDate: soon,
          accountId: accId,
          reminderEnabled: false,
        );

        await service.rescheduleAllRules(isArabic: false);

        final incCalls = adapter.scheduled
            .where((c) => c.payload == '/income')
            .toList();
        final expCalls = adapter.scheduled
            .where((c) => c.payload == '/expenses')
            .toList();
        final subCalls = adapter.scheduled
            .where((c) => c.payload == '/subscriptions')
            .toList();

        expect(incCalls, hasLength(1));
        expect(incCalls.single.id, 6000 + (incId % 1000));
        expect(incCalls.single.body, contains('Salary'));

        expect(expCalls, hasLength(1));
        expect(expCalls.single.id, 7000 + (expId % 1000));
        expect(expCalls.single.body, contains('Rent'));

        expect(subCalls, hasLength(1));
        expect(subCalls.single.id, 8000 + (subId % 1000));
        expect(subCalls.single.body, contains('Netflix'));

        // Permission denied on Android SDK >= 33 -> does not crash, schedules nothing
        bridge.sdkInt = 34;
        bridge.notificationGranted = false;
        await service.rescheduleAllRules(isArabic: true);
        expect(adapter.scheduled, isEmpty);
      },
    );
  });
}
