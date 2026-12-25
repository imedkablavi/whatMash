import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/updates/manifest_verifier.dart';
import 'package:whatmash/core/updates/update_models.dart';
import 'package:whatmash/core/updates/update_public_key.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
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

class _MockBridge extends NativeBridgeService {
  InstalledAppInfo? installedInfo = const InstalledAppInfo(
    packageId: UpdatePublicKey.expectedPackageId,
    versionName: '2.1.0',
    versionCode: 7,
    signingCertSha256:
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  );
  ApkVerificationResult verifyResult = const ApkVerificationResult(
    valid: true,
    packageId: UpdatePublicKey.expectedPackageId,
    versionName: '2.1.1',
    versionCode: 8,
    signingCertSha256:
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    installedSigningCertSha256:
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  );
  bool installReturn = true;
  int _nextSessionId = 500;
  final _events = StreamController<Map<dynamic, dynamic>>.broadcast();

  @override
  Future<InstalledAppInfo?> getInstalledAppInfo() async => installedInfo;
  @override
  Future<bool> isOnWifi() async => true;
  @override
  Future<String?> getWifiNetworkFingerprint() async => 'wifi-test';
  @override
  Future<int> getAvailableStorageBytes() async => 500 * 1024 * 1024;
  @override
  Future<bool> isLocalNetworkPermissionGranted() async => true;
  @override
  Future<bool> canRequestPackageInstalls() async => true;
  @override
  Future<ApkVerificationResult> verifyDownloadedApk(String apkPath) async =>
      verifyResult;
  @override
  Future<bool> installApk({
    required String apkPath,
    required String versionName,
  }) async => installReturn;
  @override
  Future<ApkInstallLaunchResult> installApkWithResult({
    required String apkPath,
    required String versionName,
    String? attemptId,
  }) async {
    return ApkInstallLaunchResult(
      launched: installReturn,
      sessionId: installReturn ? _nextSessionId++ : null,
      attemptId: attemptId,
      phase: installReturn ? 'commit_session' : 'verify_archive',
    );
  }

  @override
  Stream<Map<dynamic, dynamic>> get updateEventsStream => _events.stream;
  Future<void> close() => _events.close();
}

Future<Map<String, dynamic>> _signManifest({
  required SimpleKeyPair keyPair,
  required int versionCode,
  required String versionName,
  required int apkSize,
  required String sha256,
}) async {
  final payload = <String, dynamic>{
    'apkEndpoint': '/channels/lan_dev/whatmash-$versionName+$versionCode.apk',
    'apkFileSize': apkSize,
    'apkFilename': 'whatmash-$versionName+$versionCode.apk',
    'channel': 'lan_dev',
    'changelog': 'Phase 1 retry test',
    'dbSchemaVersion': 6,
    'minCompatibleVersionCode': 1,
    'packageId': UpdatePublicKey.expectedPackageId,
    'releaseDate': '2026-12-25T12:00:00.000Z',
    'sha256': sha256,
    'versionCode': versionCode,
    'versionName': versionName,
  };
  final sig = await Ed25519().sign(
    utf8.encode(canonicalJson(payload)),
    keyPair: keyPair,
  );
  return {
    ...payload,
    'signature': base64Encode(sig.bytes),
    'signatureAlgorithm': 'Ed25519',
  };
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('P1 — LAN update retry & version state', () {
    test(
      'allows retrying same version after download fail, cancel, decline, installer fail, and version mismatch',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        final bridge = _MockBridge();
        final tempDir = await Directory.systemTemp.createTemp('wm_lan_retry_');
        final keyPair = await Ed25519().newKeyPair();
        final pubB64 = base64Encode((await keyPair.extractPublicKey()).bytes);

        final apkBytes = List<int>.filled(1024, 0x42);
        final apkSha = crypto.sha256.convert(apkBytes).toString();
        final manifestJson = await _signManifest(
          keyPair: keyPair,
          versionCode: 8,
          versionName: '2.1.1',
          apkSize: apkBytes.length,
          sha256: apkSha,
        );

        var failApkRequest = true;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((req) async {
          if (req.uri.path == '/channels/lan_dev/manifest.json') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(manifestJson));
            await req.response.close();
          } else if (req.uri.path.endsWith('.apk')) {
            if (failApkRequest) {
              req.response.statusCode = HttpStatus.internalServerError;
              await req.response.close();
              return;
            }
            req.response.headers.contentLength = apkBytes.length;
            req.response.add(apkBytes);
            await req.response.close();
          } else {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
          }
        });

        final service = LanUpdateService(
          db: db,
          nativeBridge: bridge,
          notificationService: NotificationService(
            db,
            adapter: _NoopNotifAdapter(),
          ),
          backupService: BackupService(db, prefs: prefs),
          manifestVerifier: ManifestVerifier(publicKeyBase64: pubB64),
          prefs: prefs,
          allowLoopbackForTesting: true,
          downloadDirOverride: Directory(p.join(tempDir.path, 'dl')),
          preUpdateBackupDirOverride: Directory(p.join(tempDir.path, 'bak')),
        );
        try {
          await service.saveSettings(
            const LanUpdateSettings(
              channel: UpdateChannel.lanDev,
              manualHost: '127.0.0.1',
              manualUseHttp: true,
            ).copyWith(manualPort: server.port),
          );

          // 1. Manifest valid, download fails -> retry MUST still see v8.
          final m1 = await service.checkForUpdate();
          expect(m1, isNotNull);
          expect(m1!.versionCode, 8);
          expect(service.state.settings.highestInstalledVersionCode, 0);
          expect(service.state.settings.pendingVersionCode, 8);
          expect(await service.downloadAndVerifyUpdate(m1), isNull);
          expect(service.state.stage, UpdateStage.error);

          // 2. Retry same release -> download now succeeds!
          failApkRequest = false;
          final m2 = await service.checkForUpdate();
          expect(m2, isNotNull);
          expect(m2!.versionCode, 8);
          final downloadedPath = await service.downloadAndVerifyUpdate(m2);
          expect(downloadedPath, isNotNull);
          expect(service.state.stage, UpdateStage.readyToInstall);

          // 3. User declines installer -> retry still works!
          expect(await service.prepareAndInstallUpdate(), isTrue);
          await service.handleUpdateEvent({
            'type': 'install_cancelled',
            'sessionId': service.state.activeInstallSessionId,
            'attemptId': service.state.activeInstallAttemptId,
          });
          expect(service.state.settings.highestInstalledVersionCode, 0);
          final m3 = await service.checkForUpdate();
          expect(m3?.versionCode, 8);
          expect(await service.downloadAndVerifyUpdate(m3!), isNotNull);

          // 4. Installer reports failure -> retry still works!
          expect(await service.prepareAndInstallUpdate(), isTrue);
          await service.handleUpdateEvent({
            'type': 'install_failed',
            'sessionId': service.state.activeInstallSessionId,
            'attemptId': service.state.activeInstallAttemptId,
            'status': 'INSTALL_FAILED',
            'message': 'boom',
          });
          expect(service.state.settings.highestInstalledVersionCode, 0);
          final m4 = await service.checkForUpdate();
          expect(m4?.versionCode, 8);
          expect(await service.downloadAndVerifyUpdate(m4!), isNotNull);

          // 5. Installer reports success, BUT installed version is still 7 (mismatch)!
          expect(await service.prepareAndInstallUpdate(), isTrue);
          await service.handleUpdateEvent({
            'type': 'install_success',
            'sessionId': service.state.activeInstallSessionId,
            'attemptId': service.state.activeInstallAttemptId,
          });
          expect(service.state.stage, UpdateStage.error);
          expect(service.state.errorCode, 'install_version_mismatch');
          expect(service.state.settings.highestInstalledVersionCode, 0);
          final m5 = await service.checkForUpdate();
          expect(m5?.versionCode, 8);
          expect(await service.downloadAndVerifyUpdate(m5!), isNotNull);

          // 6. Installer reports success AND installed version actually upgraded to 8!
          expect(await service.prepareAndInstallUpdate(), isTrue);
          final finalSessionId = service.state.activeInstallSessionId;
          final finalAttemptId = service.state.activeInstallAttemptId;
          bridge.installedInfo = const InstalledAppInfo(
            packageId: UpdatePublicKey.expectedPackageId,
            versionName: '2.1.1',
            versionCode: 8,
            signingCertSha256:
                'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          );
          await service.handleUpdateEvent({
            'type': 'install_success',
            'sessionId': finalSessionId,
            'attemptId': finalAttemptId,
          });
          expect(service.state.stage, UpdateStage.installed);
          expect(service.state.settings.highestInstalledVersionCode, 8);
          expect(service.state.settings.pendingVersionCode, isNull);
        } finally {
          service.dispose();
          await bridge.close();
          await server.close(force: true);
          await db.close();
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        }
      },
    );
  });

  group('P2 — Encrypted pre-restore safety snapshot', () {
    test(
      'encrypts safety snapshot with AES-256-GCM, hides plaintext, survives DB replacement, and cleans up',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        final tempDir = await Directory.systemTemp.createTemp('wm_safety_enc_');
        try {
          final bankRepo = BankAccountRepository(db);
          final txRepo = TransactionRepository(db);
          final bankId = await bankRepo.createBank(name: 'SecretBankName');
          final accId = await bankRepo.createAccount(
            bankId: bankId,
            name: 'PrivateAccount',
            currency: CurrencyCode.tryCurrency,
            openingBalanceMinor: 2800,
          );
          await txRepo.addIncome(
            accountId: accId,
            amountMinor: 50000,
            currency: CurrencyCode.tryCurrency,
            date: DateTime(2026, 5, 1),
            description: 'SuperSecretSalary',
          );

          final backupSvc = BackupService(db, prefs: prefs);
          final incomingPayload = await backupSvc.exportToJsonString();

          final safetyFile = File(
            p.join(tempDir.path, BackupService.safetyBackupFileName),
          );
          final legacyPlainFile = File(
            p.join(tempDir.path, BackupService.legacySafetyBackupFileName),
          );
          await legacyPlainFile.writeAsString('{"legacy":true}');

          await backupSvc.restoreFromRawString(
            incomingPayload,
            safetyBackupFile: safetyFile,
          );

          expect(await safetyFile.exists(), isTrue);
          // Stale legacy plaintext snapshot deleted automatically.
          expect(await legacyPlainFile.exists(), isFalse);

          final rawSafety = await safetyFile.readAsString();
          final envelope = jsonDecode(rawSafety) as Map<String, dynamic>;
          expect(envelope['format'], BackupService.encryptedFormat);
          expect(rawSafety, isNot(contains('SecretBankName')));
          expect(rawSafety, isNot(contains('SuperSecretSalary')));

          // Recovery key lives in SharedPreferences, NOT SQLite, so wipe DB and verify decrypt!
          final storedKey = prefs.getString('whatmash_pre_restore_safety_key');
          expect(storedKey, isNotNull);
          expect(storedKey!.length, greaterThanOrEqualTo(32));

          final decoded = await backupSvc.validateAndDecodeBackup(
            rawSafety,
            password: storedKey,
          );
          expect(decoded.wasEncrypted, isTrue);
          expect(decoded.data['banks'], hasLength(1));

          // Temp file should never linger.
          expect(await File('${safetyFile.path}.tmp').exists(), isFalse);
        } finally {
          await db.close();
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        }
      },
    );
  });
}
