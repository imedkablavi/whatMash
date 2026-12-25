import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/core/parsers/bank_message_parser.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/bank_monitoring_service.dart';
import 'package:whatmash/services/native_bridge_service.dart';
import 'package:whatmash/services/notification_service.dart';

class _ScheduledCall {
  const _ScheduledCall({
    required this.id,
    required this.title,
    required this.body,
    required this.channelId,
    required this.payload,
    required this.useExactAlarm,
    required this.scheduledDate,
  });

  final int id;
  final String title;
  final String body;
  final String channelId;
  final String payload;
  final bool useExactAlarm;
  final tz.TZDateTime scheduledDate;
}

class _FakeNotificationAdapter implements NotificationClientAdapter {
  bool initialized = false;
  int cancelAllCount = 0;
  final List<_ScheduledCall> scheduled = [];
  final List<String> immediateTitles = [];

  @override
  Future<void> initialize({
    required void Function(String payload) onTap,
  }) async {
    initialized = true;
  }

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
        useExactAlarm: useExactAlarm,
        scheduledDate: scheduledDate,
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
  }) async {
    immediateTitles.add(title);
  }
}

class _FakeNativeBridge extends NativeBridgeService {
  _FakeNativeBridge({this.smsGranted = false});

  bool notificationGranted = true;
  bool exactAlarmAllowed = true;
  int sdkInt = 34;
  bool smsGranted;
  List<Map<String, dynamic>> syncedConfigs = [];
  List<RawBankEvent> queuedEvents = [];

  @override
  Future<String> getDeviceTimezone() async => 'UTC';

  @override
  Future<bool> isNotificationPermissionGranted() async => notificationGranted;

  @override
  Future<bool> canScheduleExactAlarms() async => exactAlarmAllowed;

  @override
  Future<int> getAndroidSdkInt() async => sdkInt;

  @override
  Future<bool> isSmsPermissionGranted() async => smsGranted;

  @override
  Future<bool> requestSmsPermission() async => smsGranted;

  @override
  Future<bool> syncMonitoringConfig({
    required bool smsEnabled,
    required bool notificationEnabled,
    required List<String> allowedSmsSenders,
    required List<String> allowedNotificationPackages,
  }) async {
    syncedConfigs.add({
      'smsEnabled': smsEnabled,
      'notificationEnabled': notificationEnabled,
      'smsSenders': allowedSmsSenders,
      'packages': allowedNotificationPackages,
    });
    return true;
  }

  @override
  Future<List<RawBankEvent>> drainPendingBankEvents() async {
    final copy = List<RawBankEvent>.from(queuedEvents);
    queuedEvents.clear();
    return copy;
  }
}

void main() {
  group('Notifications & Reminders (Scenario 18)', () {
    late AppDatabase db;
    late _FakeNotificationAdapter adapter;
    late _FakeNativeBridge bridge;
    late NotificationService service;
    late DebtRepository debtRepo;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      adapter = _FakeNotificationAdapter();
      bridge = _FakeNativeBridge();
      service = NotificationService(db, nativeBridge: bridge, adapter: adapter);
      debtRepo = DebtRepository(db);
      await service.initialize();
    });

    tearDown(() async {
      await db.close();
    });

    test('Rule CRUD and custom monthly day validation', () async {
      final initialRules = await service.getRules();
      expect(initialRules.length, 5); // daily, monthly 1/15/30, debt_reminder

      final customId = await service.addCustomMonthlyRule(
        20,
        18,
        30,
        title: 'Mid-late Review',
      );
      final afterAdd = await service.getRules();
      expect(afterAdd.length, 6);
      final custom = afterAdd.firstWhere((r) => r.id == customId);
      expect(custom.dayOfMonth, 20);
      expect(custom.hour, 18);
      expect(custom.minute, 30);

      await service.updateRule(
        id: customId,
        hour: 19,
        minute: 15,
        isEnabled: false,
      );
      final updated = (await service.getRules()).firstWhere(
        (r) => r.id == customId,
      );
      expect(updated.hour, 19);
      expect(updated.minute, 15);
      expect(updated.isEnabled, isFalse);

      await service.deleteRule(customId);
      expect((await service.getRules()).length, 5);

      expect(
        () => service.addCustomMonthlyRule(32, 10, 0),
        throwsA(isA<ValidationException>()),
      );
      expect(
        () => service.addCustomMonthlyRule(10, 24, 0),
        throwsA(isA<ValidationException>()),
      );
    });

    test(
      'Schedules daily, monthly, and upcoming/overdue debt reminders',
      () async {
        final now = DateTime.now();
        await debtRepo.createDebt(
          counterparty: 'Overdue Debt',
          principalMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: now.subtract(const Duration(days: 40)),
          installmentCount: 2,
          firstInstallmentDate: now.subtract(const Duration(days: 5)),
        );

        await service.rescheduleAllRules(isArabic: true);

        expect(adapter.cancelAllCount, 1);
        // 1 daily + 3 monthly + 2 installments (1 overdue + 1 upcoming within 90 days)
        expect(adapter.scheduled.length, 6);
        expect(
          adapter.scheduled
              .where((s) => s.channelId == 'whatmash_debts')
              .length,
          2,
        );
        expect(adapter.scheduled.every((s) => s.useExactAlarm), isTrue);
        expect(adapter.scheduled.any((s) => s.title == 'قسط متأخر'), isTrue);
      },
    );

    test(
      'Handles denied permission and unavailable exact alarms gracefully',
      () async {
        // Denied notification permission on Android 13+
        bridge.sdkInt = 33;
        bridge.notificationGranted = false;
        await service.rescheduleAllRules(isArabic: false);
        expect(adapter.cancelAllCount, 1);
        expect(adapter.scheduled, isEmpty);

        // Permission granted but exact alarms unavailable -> falls back to inexact
        bridge.notificationGranted = true;
        bridge.exactAlarmAllowed = false;
        await service.rescheduleAllRules(isArabic: false);
        expect(adapter.scheduled, isNotEmpty);
        expect(adapter.scheduled.every((s) => !s.useExactAlarm), isTrue);
      },
    );
  });

  group('RawBankEvent & BankMessageParser (Scenarios 21–22)', () {
    test(
      'RawBankEvent.fromMap decodes Kotlin MonitoringStorage.kt payload keys',
      () {
        const tsMs = 1773820800000;
        final event = RawBankEvent.fromMap({
          'sourceType': 'sms',
          'senderIdentifier': 'ZIRAAT',
          'textSnippet': 'Hesabınızdan 250,50 TL harcama yapılmıştır.',
          'receivedAtMs': tsMs,
          'contentHash': 'abc123',
        });

        expect(event.sourceType, 'sms');
        expect(event.senderIdentifier, 'ZIRAAT');
        expect(event.text, 'Hesabınızdan 250,50 TL harcama yapılmıştır.');
        expect(event.receivedAt.millisecondsSinceEpoch, tsMs);
      },
    );

    test('Parses Ziraat, Yapı Kredi, VakıfBank Turkish messages accurately', () {
      final now = DateTime.utc(2026, 3, 18, 12, 0);

      final ziraat = BankMessageParser.parse(
        sender: 'ZIRAAT',
        rawText:
            'Ziraat Bankasi hesabınıza 15.000,50 TL maaş yatırıldı. Bakiye: 25.000,50 TL',
        receivedAt: now,
      );
      expect(ziraat, isNotNull);
      expect(ziraat!.isConfident, isTrue);
      expect(ziraat.suggestedDirection, 'income');
      expect(ziraat.amountMinor, 1500050);
      expect(ziraat.currency, CurrencyCode.tryCurrency);

      final ykb = BankMessageParser.parse(
        sender: 'YAPIKREDI',
        rawText:
            'Yapı Kredi kartınızla 450,75 TL harcama yapıldı. Güncel limit: 20.000,00 TL',
        receivedAt: now,
      );
      expect(ykb, isNotNull);
      expect(ykb!.isConfident, isTrue);
      expect(ykb.suggestedDirection, 'expense');
      expect(ykb.amountMinor, 45075);
      expect(ykb.currency, CurrencyCode.tryCurrency);

      final vakif = BankMessageParser.parse(
        sender: 'VAKIFBANK',
        rawText: 'VakıfBank hesabınızdan \$120.25 ödeme gerçekleşti.',
        receivedAt: now,
      );
      expect(vakif, isNotNull);
      expect(vakif!.isConfident, isTrue);
      expect(vakif.suggestedDirection, 'expense');
      expect(vakif.amountMinor, 12025);
      expect(vakif.currency, CurrencyCode.usd);
    });

    test('Parses Arabic banking messages accurately', () {
      final now = DateTime.utc(2026, 3, 18, 12, 0);

      final income = BankMessageParser.parse(
        sender: 'ZIRAAT',
        rawText:
            'تم إيداع راتب بقيمة 12500.00 TRY في حسابك. الرصيد: 30000.00 TRY',
        receivedAt: now,
      );
      expect(income, isNotNull);
      expect(income!.suggestedDirection, 'income');
      expect(income.amountMinor, 1250000);
      expect(income.currency, CurrencyCode.tryCurrency);

      final expense = BankMessageParser.parse(
        sender: 'YAPIKREDI',
        rawText: 'تم سحب مبلغ 320.50 USD مشتريات',
        receivedAt: now,
      );
      expect(expense, isNotNull);
      expect(expense!.suggestedDirection, 'expense');
      expect(expense.amountMinor, 32050);
      expect(expense.currency, CurrencyCode.usd);
    });

    test('Skips OTP/verification messages (ASCII, Turkish, and Arabic)', () {
      final now = DateTime.utc(2026, 3, 18, 12, 0);

      expect(
        BankMessageParser.parse(
          sender: 'ZIRAAT',
          rawText: 'Tek kullanimlik sifre: 482910. Kimseyle paylasmayin.',
          receivedAt: now,
        ),
        isNull,
      );
      expect(
        BankMessageParser.parse(
          sender: 'YAPIKREDI',
          rawText: 'Onay kodu 991234 OTP ile giris yapiniz.',
          receivedAt: now,
        ),
        isNull,
      );
      expect(
        BankMessageParser.parse(
          sender: 'ZIRAAT',
          rawText: 'şifre: 123456',
          receivedAt: now,
        ),
        isNull,
      );
      expect(
        BankMessageParser.parse(
          sender: 'VAKIFBANK',
          rawText: 'İşlem doğrulama kodunuz: 774411',
          receivedAt: now,
        ),
        isNull,
      );
      expect(
        BankMessageParser.parse(
          sender: 'ZIRAAT',
          rawText: 'رمز التحقق هو 999111',
          receivedAt: now,
        ),
        isNull,
      );
      expect(
        BankMessageParser.parse(
          sender: 'YAPIKREDI',
          rawText: 'كلمة مرور لمرة واحدة 222333',
          receivedAt: now,
        ),
        isNull,
      );
    });

    test('Leaves amount null when multiple ambiguous amounts exist', () {
      final now = DateTime.utc(2026, 3, 18, 12, 0);

      final ambiguous = BankMessageParser.parse(
        sender: 'VAKIFBANK',
        rawText: 'İşlem özeti: 150,00 TL ve 300,00 TL tutarlı harcama.',
        receivedAt: now,
      );
      expect(ambiguous, isNotNull);
      expect(ambiguous!.amountMinor, isNull);
      expect(ambiguous.currency, isNull);
      expect(ambiguous.isConfident, isFalse);
    });

    test('Masks IBAN and long card/account digit sequences in snippet', () {
      final now = DateTime.utc(2026, 3, 18, 12, 0);
      final parsed = BankMessageParser.parse(
        sender: 'ZIRAAT',
        rawText:
            'TR33 0006 1005 1978 6457 8413 26 hesabına kart 5400611234567890 ile 100,00 TL yatırıldı.',
        receivedAt: now,
      );
      expect(parsed, isNotNull);
      expect(parsed!.snippet, contains('TR****'));
      expect(parsed.snippet, contains('****'));
      expect(parsed.snippet, isNot(contains('5400611234567890')));
      expect(parsed.snippet, isNot(contains('1978 6457 8413 26')));
    });
  });

  group('BankMonitoringService (Scenarios 21–22)', () {
    late AppDatabase db;
    late _FakeNativeBridge bridge;
    late BankMonitoringService monitoring;
    late BankAccountRepository bankRepo;
    late TransactionRepository txRepo;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      bridge = _FakeNativeBridge(smsGranted: false);
      monitoring = BankMonitoringService(db, nativeBridge: bridge);
      bankRepo = BankAccountRepository(db);
      txRepo = TransactionRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'Monitoring is OFF by default and tolerates unavailable SMS permission',
      () async {
        expect(await monitoring.isSmsMonitoringEnabled(), isFalse);
        expect(await monitoring.isNotificationMonitoringEnabled(), isFalse);
        expect(await bridge.isSmsPermissionGranted(), isFalse);

        await monitoring.seedDefaultPresetsIfEmpty();
        final senders = await monitoring.getSenders();
        expect(senders.length, BankMonitoringService.presets.length);
        expect(senders.every((s) => !s.isEnabled), isTrue);

        await monitoring.syncConfigToNative();
        expect(bridge.syncedConfigs.last['smsEnabled'], isFalse);
        expect(bridge.syncedConfigs.last['notificationEnabled'], isFalse);
      },
    );

    test(
      'Deduplicates via contentHash, never auto-posts, approves atomically once, and rejects cleanly',
      () async {
        final bankId = await bankRepo.createBank(name: 'Ziraat Bankası');
        final accId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'Ziraat TL',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 100000,
        );
        final receivedAt = DateTime.utc(2026, 3, 18, 12, 0);

        // Ingest expense message
        final s1 = await monitoring.ingestRawEvent(
          sourceType: 'sms',
          senderIdentifier: 'ZIRAAT',
          text: 'Ziraat hesabınızdan 250,50 TL harcama yapıldı.',
          receivedAt: receivedAt,
        );
        expect(s1, isNotNull);

        // Repeat within 5-minute bucket -> deduplicated
        final dup = await monitoring.ingestRawEvent(
          sourceType: 'sms',
          senderIdentifier: 'ZIRAAT',
          text: 'Ziraat hesabınızdan 250,50 TL harcama yapıldı.',
          receivedAt: receivedAt.add(const Duration(minutes: 1)),
        );
        expect(dup, isNull);

        // Never auto-posts transaction or changes balance
        expect(await txRepo.getTransactions(), isEmpty);
        expect(await bankRepo.computeAccountBalanceMinor(accId), 100000);

        // Approve suggestion creates transaction and updates balance
        final txId = await monitoring.approveSuggestion(
          suggestionId: s1!,
          accountId: accId,
          direction: 'expense',
          amountMinor: 25050,
          currency: CurrencyCode.tryCurrency,
        );
        expect(txId, greaterThan(0));
        expect(await bankRepo.computeAccountBalanceMinor(accId), 74950);

        // Prevent double approval
        await expectLater(
          () => monitoring.approveSuggestion(
            suggestionId: s1,
            accountId: accId,
            direction: 'expense',
            amountMinor: 25050,
            currency: CurrencyCode.tryCurrency,
          ),
          throwsA(isA<DuplicateOperationException>()),
        );
        expect(await bankRepo.computeAccountBalanceMinor(accId), 74950);

        // Ingest second message and reject -> balance unchanged
        final s2 = await monitoring.ingestRawEvent(
          sourceType: 'notification',
          senderIdentifier: 'com.ziraat.ziraatmobil',
          text: 'Hesabınıza 500,00 TL yatırıldı.',
          receivedAt: receivedAt.add(const Duration(minutes: 10)),
        );
        expect(s2, isNotNull);
        await monitoring.rejectSuggestion(s2!);
        expect(await monitoring.getPendingSuggestions(), isEmpty);
        expect(await bankRepo.computeAccountBalanceMinor(accId), 74950);
      },
    );
  });
}
