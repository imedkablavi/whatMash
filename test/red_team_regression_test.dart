import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/diagnostic_error.dart';
import 'package:whatmash/core/updates/update_models.dart';
import 'package:whatmash/core/updates/update_public_key.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/lan_update_service.dart';
import 'package:whatmash/services/native_bridge_service.dart';
import 'package:whatmash/services/notification_service.dart';

class _NoopNotifAdapter implements NotificationClientAdapter {
  @override
  Future<void> initialize({
    required void Function(String payload) onTap,
  }) async {}
  @override
  Future<void> cancelAll() async {}
  @override
  Future<void> cancelNotification(int id) async {}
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
  }) async {}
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

class _StubBridge extends NativeBridgeService {
  final _events = StreamController<Map<dynamic, dynamic>>.broadcast();
  @override
  Future<InstalledAppInfo?> getInstalledAppInfo() async =>
      const InstalledAppInfo(
        packageId: UpdatePublicKey.expectedPackageId,
        versionName: '2.1.1',
        versionCode: 8,
        signingCertSha256:
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );
  @override
  Stream<Map<dynamic, dynamic>> get updateEventsStream => _events.stream;
  Future<void> close() => _events.close();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test(
    'H6: DiagnosticSanitizer redacts JSON/URL/Basic/JWT/email/card/stack/path',
    () {
      final sanitized = DiagnosticSanitizer.sanitize(
        '{"password":"MySecretPassword"} https://admin:SuperPass@192.168.1.5:8443 '
        'Basic dXNlcjpwYXNz eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdef123456 '
        'user@example.com 3782 822463 10005 #0 foo (package:whatmash/main.dart:1:1) '
        '/data/user/0/com.whatmash.app/files/whatmash.db',
      );
      expect(sanitized, isNot(contains('MySecretPassword')));
      expect(sanitized, isNot(contains('SuperPass')));
      expect(sanitized, isNot(contains('dXNlcjpwYXNz')));
      expect(sanitized, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(sanitized, isNot(contains('user@example.com')));
      expect(sanitized, isNot(contains('822463')));
      expect(sanitized, isNot(contains('whatmash.db')));
      expect(
        sanitized.length,
        lessThanOrEqualTo(DiagnosticSanitizer.maxLength),
      );
    },
  );

  test(
    'M1 & M2: exact integer formatting and leading-zero thousands guard',
    () {
      expect(
        MoneyFormatter.format(9000000000000001, CurrencyCode.tryCurrency),
        '₺90,000,000,000,000.01',
      );
      expect(
        MoneyFormatter.parseDetailed('0.123').error,
        MoneyParseError.excessPrecision,
      );
      expect(
        MoneyFormatter.parseDetailed(
          '0.123',
          allowAmbiguousThousands: true,
        ).error,
        MoneyParseError.excessPrecision,
      );
      expect(
        MoneyFormatter.parseDetailed('0.123.456').error,
        MoneyParseError.invalidGrouping,
      );
    },
  );

  test(
    'H2: late/replayed/blank install events fail closed and cannot resurrect stuck spinner',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final bridge = _StubBridge();
      final service = LanUpdateService(
        db: db,
        nativeBridge: bridge,
        notificationService: NotificationService(
          db,
          adapter: _NoopNotifAdapter(),
        ),
        backupService: BackupService(db, prefs: prefs),
        prefs: prefs,
      );
      try {
        // 1. No active install attempt (stage == error after timeout):
        //    late install_pending_user_action MUST be ignored!
        service.stateNotifier.value = const LanUpdateState(
          stage: UpdateStage.error,
          errorCode: WhatMashErrorCodes.updateInstallTimeout,
        );
        await service.handleUpdateEvent({
          'type': 'install_pending_user_action',
          'sessionId': 99,
          'attemptId': 'dead-attempt',
        });
        expect(service.state.stage, UpdateStage.error);
        expect(service.state.pendingUserAction, isFalse);

        // 2. While an attempt IS active, missing/mismatched attemptId or sessionId MUST be ignored!
        service.stateNotifier.value = const LanUpdateState(
          stage: UpdateStage.installing,
          activeInstallSessionId: 42,
          activeInstallAttemptId: 'live-attempt',
        );
        await service.handleUpdateEvent({
          'type': 'install_failed',
          'status': 8,
        });
        expect(service.state.stage, UpdateStage.installing);

        await service.handleUpdateEvent({
          'type': 'install_cancelled',
          'sessionId': 41,
          'attemptId': 'live-attempt',
        });
        expect(service.state.stage, UpdateStage.installing);

        await service.handleUpdateEvent({
          'type': 'install_failed',
          'sessionId': 42,
          'attemptId': 'other-attempt',
          'status': 8,
        });
        expect(service.state.stage, UpdateStage.installing);

        // 3. Matching attemptId & sessionId IS accepted and mapped semantically (NOT raw "8").
        await service.handleUpdateEvent({
          'type': 'install_failed',
          'sessionId': 42,
          'attemptId': 'live-attempt',
          'nativeStatusCode': 8,
          'nativeStatusName': 'STATUS_FAILURE_TIMEOUT',
          'nativeStatusMessage': 'Timed out',
        });
        expect(service.state.stage, UpdateStage.error);
        expect(
          service.state.errorCode,
          WhatMashErrorCodes.updateInstallTimeout,
        );
        expect(service.state.diagnosticError?.nativeStatusCode, 8);
        expect(service.state.diagnosticError?.retryable, isTrue);
      } finally {
        service.dispose();
        await bridge.close();
        await db.close();
      }
    },
  );
}
