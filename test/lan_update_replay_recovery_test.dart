import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:whatmash/core/errors/diagnostic_error.dart';
import 'package:whatmash/core/updates/manifest_verifier.dart';
import 'package:whatmash/core/updates/update_models.dart';
import 'package:whatmash/core/updates/update_public_key.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/lan_update_service.dart';
import 'package:whatmash/services/native_bridge_service.dart';
import 'package:whatmash/services/notification_service.dart';

const String _trustedCert =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const String _wrongCert =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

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

class _RecoveryBridge extends NativeBridgeService {
  _RecoveryBridge({
    this.installedInfo = const InstalledAppInfo(
      packageId: UpdatePublicKey.expectedPackageId,
      versionName: '2.1.2',
      versionCode: 9,
      signingCertSha256: _trustedCert,
    ),
  });

  InstalledAppInfo? installedInfo;
  ApkVerificationResult verifyResult = const ApkVerificationResult(
    valid: true,
    packageId: UpdatePublicKey.expectedPackageId,
    versionName: '2.1.3',
    versionCode: 10,
    signingCertSha256: _trustedCert,
    installedSigningCertSha256: _trustedCert,
  );
  bool launchOk = true;
  int? launchSessionIdOverride;
  bool omitSessionId = false;
  int nextSessionId = 700;
  int launchCalls = 0;
  Completer<void>? launchGate;
  final _events = StreamController<Map<dynamic, dynamic>>.broadcast();

  @override
  Future<InstalledAppInfo?> getInstalledAppInfo() async => installedInfo;
  @override
  Future<bool> isOnWifi() async => true;
  @override
  Future<String?> getWifiNetworkFingerprint() async => 'wifi-recovery';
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
  Future<ApkInstallLaunchResult> installApkWithResult({
    required String apkPath,
    required String versionName,
    String? attemptId,
  }) async {
    launchCalls++;
    if (launchGate != null) {
      await launchGate!.future;
    }
    if (!launchOk) {
      return ApkInstallLaunchResult(
        launched: false,
        sessionId: null,
        attemptId: attemptId,
        errorCode: 'update_install_failed',
        nativeStatusMessage: 'Simulated launch failure',
        phase: 'create_session',
      );
    }
    final sessionId = omitSessionId
        ? null
        : (launchSessionIdOverride ?? nextSessionId++);
    return ApkInstallLaunchResult(
      launched: true,
      sessionId: sessionId,
      attemptId: attemptId,
      phase: 'commit_session',
    );
  }

  @override
  Stream<Map<dynamic, dynamic>> get updateEventsStream => _events.stream;
  Future<void> close() => _events.close();
}

Future<({SimpleKeyPair keyPair, String publicKeyBase64})> _genKeyPair() async {
  final pair = await Ed25519().newKeyPair();
  final pub = await pair.extractPublicKey();
  return (keyPair: pair, publicKeyBase64: base64Encode(pub.bytes));
}

Future<Map<String, dynamic>> _signManifest({
  required SimpleKeyPair keyPair,
  required int versionCode,
  String versionName = '2.1.3',
  int apkFileSize = 1024,
  String sha256 =
      '1111111111111111111111111111111111111111111111111111111111111111',
}) async {
  final payload = <String, dynamic>{
    'apkEndpoint': '/channels/lan_dev/whatmash-$versionName+$versionCode.apk',
    'apkFileSize': apkFileSize,
    'apkFilename': 'whatmash-$versionName+$versionCode.apk',
    'channel': 'lan_dev',
    'changelog': 'Recovery test $versionName+$versionCode',
    'dbSchemaVersion': 6,
    'minCompatibleVersionCode': 1,
    'packageId': UpdatePublicKey.expectedPackageId,
    'releaseDate': '2026-12-25T15:00:00.000Z',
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

Future<
  ({
    SharedPreferences prefs,
    AppDatabase db,
    _RecoveryBridge bridge,
    Directory tempDir,
    SimpleKeyPair keyPair,
    String pubB64,
    HttpServer server,
    LanUpdateService service,
    void Function(Map<String, dynamic>) setManifest,
    void Function(bool) setFailApk,
    void Function(List<int>) setApkBytes,
  })
>
_createHarness({
  Map<String, Object> initialPrefs = const {},
  InstalledAppInfo? installedInfo,
  String? trustedSigningCertFallback = _trustedCert,
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final prefs = await SharedPreferences.getInstance();
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final bridge = _RecoveryBridge(
    installedInfo:
        installedInfo ??
        const InstalledAppInfo(
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.2',
          versionCode: 9,
          signingCertSha256: _trustedCert,
        ),
  );
  final tempDir = await Directory.systemTemp.createTemp('wm_replay_recovery_');
  final keys = await _genKeyPair();
  var currentApkBytes = List<int>.filled(1024, 0x2a);
  var currentSha = crypto.sha256.convert(currentApkBytes).toString();
  var currentManifest = await _signManifest(
    keyPair: keys.keyPair,
    versionCode: 10,
    versionName: '2.1.3',
    apkFileSize: currentApkBytes.length,
    sha256: currentSha,
  );
  var failApk = false;

  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    if (req.uri.path == '/channels/lan_dev/manifest.json') {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(currentManifest));
      await req.response.close();
    } else if (req.uri.path.endsWith('.apk')) {
      if (failApk) {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
        return;
      }
      req.response.headers.contentLength = currentApkBytes.length;
      req.response.add(currentApkBytes);
      await req.response.close();
    } else {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    }
  });

  final service = LanUpdateService(
    db: db,
    nativeBridge: bridge,
    notificationService: NotificationService(db, adapter: _NoopNotifAdapter()),
    backupService: BackupService(db, prefs: prefs),
    manifestVerifier: ManifestVerifier(publicKeyBase64: keys.publicKeyBase64),
    prefs: prefs,
    allowLoopbackForTesting: true,
    downloadDirOverride: Directory(p.join(tempDir.path, 'dl')),
    preUpdateBackupDirOverride: Directory(p.join(tempDir.path, 'bak')),
    trustedSigningCertFallback: trustedSigningCertFallback,
  );

  await service.saveSettings(
    (await service.loadSettings()).copyWith(
      channel: UpdateChannel.lanDev,
      manualHost: '127.0.0.1',
      manualPort: server.port,
      manualUseHttp: true,
    ),
  );

  return (
    prefs: prefs,
    db: db,
    bridge: bridge,
    tempDir: tempDir,
    keyPair: keys.keyPair,
    pubB64: keys.publicKeyBase64,
    server: server,
    service: service,
    setManifest: (m) => currentManifest = m,
    setFailApk: (v) => failApk = v,
    setApkBytes: (b) {
      currentApkBytes = b;
      currentSha = crypto.sha256.convert(b).toString();
    },
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  // ---------------------------------------------------------------------------
  // 1. ManifestVerifier exact replay & pending authorization rules
  // ---------------------------------------------------------------------------
  group('ManifestVerifier replay/pending authorization', () {
    late SimpleKeyPair keyPair;
    late ManifestVerifier verifier;

    setUp(() async {
      final keys = await _genKeyPair();
      keyPair = keys.keyPair;
      verifier = ManifestVerifier(publicKeyBase64: keys.publicKeyBase64);
    });

    test(
      'installed 7, pending 10 -> version 10 accepted (including with legacy high-water 10)',
      () async {
        final m10 = await _signManifest(keyPair: keyPair, versionCode: 10);
        final res = await verifier.verify(
          rawManifest: m10,
          installedVersionCode: 7,
          highestInstalledVersionCode: 7,
          authorizedPendingVersionCode: 10,
          legacyHighestVerifiedVersionCode: 10,
        );
        expect(res.isValid, isTrue);
        expect(res.usedPendingAuthorization, isTrue);
        expect(res.manifest?.versionCode, 10);
      },
    );

    test('installed 9, no pending -> version 9 rejected', () async {
      final m9 = await _signManifest(
        keyPair: keyPair,
        versionCode: 9,
        versionName: '2.1.2',
      );
      final sameRes = await verifier.verify(
        rawManifest: m9,
        installedVersionCode: 9,
        highestInstalledVersionCode: 9,
      );
      expect(sameRes.isValid, isFalse);
      expect(sameRes.errorCode, 'same_version');

      final replayRes = await verifier.verify(
        rawManifest: m9,
        installedVersionCode: 7,
        highestInstalledVersionCode: 9,
      );
      expect(replayRes.isValid, isFalse);
      expect(replayRes.errorCode, 'replay_rejected');
    });

    test('installed 9, pending 10 -> exact version 10 accepted', () async {
      final m10 = await _signManifest(keyPair: keyPair, versionCode: 10);
      final res = await verifier.verify(
        rawManifest: m10,
        installedVersionCode: 9,
        highestInstalledVersionCode: 9,
        authorizedPendingVersionCode: 10,
      );
      expect(res.isValid, isTrue);
      expect(res.usedPendingAuthorization, isTrue);
    });

    test(
      'installed 9, pending 10 -> version 11 cannot inherit pending exception',
      () async {
        final m11 = await _signManifest(
          keyPair: keyPair,
          versionCode: 11,
          versionName: '2.1.4',
        );
        final resFresh = await verifier.verify(
          rawManifest: m11,
          installedVersionCode: 9,
          highestInstalledVersionCode: 9,
          authorizedPendingVersionCode: 10,
        );
        expect(resFresh.isValid, isTrue);
        expect(resFresh.usedPendingAuthorization, isFalse);

        final resLegacyBlock = await verifier.verify(
          rawManifest: m11,
          installedVersionCode: 9,
          highestInstalledVersionCode: 9,
          authorizedPendingVersionCode: 10,
          legacyHighestVerifiedVersionCode: 11,
        );
        expect(resLegacyBlock.isValid, isFalse);
        expect(resLegacyBlock.errorCode, 'replay_rejected');
        expect(resLegacyBlock.usedPendingAuthorization, isFalse);
      },
    );

    test(
      'installed 9, pending 10 -> version 8 rejected (and highestInstalled 9 blocks pending 9)',
      () async {
        final m8 = await _signManifest(
          keyPair: keyPair,
          versionCode: 8,
          versionName: '2.1.1',
        );
        final res8 = await verifier.verify(
          rawManifest: m8,
          installedVersionCode: 9,
          highestInstalledVersionCode: 9,
          authorizedPendingVersionCode: 10,
        );
        expect(res8.isValid, isFalse);
        expect(res8.errorCode, 'downgrade_rejected');

        final m9 = await _signManifest(
          keyPair: keyPair,
          versionCode: 9,
          versionName: '2.1.2',
        );
        final res9 = await verifier.verify(
          rawManifest: m9,
          installedVersionCode: 7,
          highestInstalledVersionCode: 9,
          authorizedPendingVersionCode: 9,
        );
        expect(res9.isValid, isFalse);
        expect(res9.errorCode, 'replay_rejected');
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 2. Full LanUpdateService durable state & failure recovery tests
  // ---------------------------------------------------------------------------
  group('LanUpdateService replay recovery & fail-closed guards', () {
    test(
      'failed download, bad hash/cert, user cancel, failed install, and post-install failures keep highestInstalled at 9; valid install advances to 10',
      () async {
        final h = await _createHarness(
          initialPrefs: {
            'lan_update_highest_installed_version_code': 9,
            'lan_update_trusted_signing_cert_sha256': _trustedCert,
          },
        );
        addTearDown(() async {
          h.service.dispose();
          await h.bridge.close();
          await h.server.close(force: true);
          await h.db.close();
          if (await h.tempDir.exists()) {
            await h.tempDir.delete(recursive: true);
          }
        });

        // 1. Failed download keeps highestInstalled at 9; retry succeeds.
        h.setFailApk(true);
        final m1 = await h.service.checkForUpdate(isManual: true);
        expect(m1?.versionCode, 10);
        expect(h.service.state.settings.highestInstalledVersionCode, 9);
        expect(h.service.state.settings.pendingVersionCode, 10);
        expect(await h.service.downloadAndVerifyUpdate(m1!), isNull);
        expect(h.service.state.settings.highestInstalledVersionCode, 9);

        // 2. Bad SHA-256 keeps highestInstalled at 9 and deletes .part file.
        h.setFailApk(false);
        final badHashManifest = await _signManifest(
          keyPair: h.keyPair,
          versionCode: 10,
          sha256: 'f' * 64,
        );
        expect(
          await h.service.downloadAndVerifyUpdate(
            UpdateManifest.fromJson(badHashManifest),
          ),
          isNull,
        );
        expect(h.service.state.errorCode, 'sha256_mismatch');
        expect(h.service.state.settings.highestInstalledVersionCode, 9);
        expect(
          File(
            p.join(h.tempDir.path, 'dl', 'whatmash-2.1.3+10.apk.part'),
          ).existsSync(),
          isFalse,
        );

        // 3. Bad signing cert keeps highestInstalled at 9.
        h.bridge.verifyResult = const ApkVerificationResult(
          valid: true,
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.3',
          versionCode: 10,
          signingCertSha256: _wrongCert,
          installedSigningCertSha256: _trustedCert,
        );
        expect(await h.service.downloadAndVerifyUpdate(m1), isNull);
        expect(h.service.state.errorCode, 'signing_cert_mismatch');
        expect(h.service.state.settings.highestInstalledVersionCode, 9);

        // Restore valid cert and download succeeds.
        h.bridge.verifyResult = const ApkVerificationResult(
          valid: true,
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.3',
          versionCode: 10,
          signingCertSha256: _trustedCert,
          installedSigningCertSha256: _trustedCert,
        );
        final downloadedPath = await h.service.downloadAndVerifyUpdate(m1);
        expect(downloadedPath, isNotNull);
        expect(h.service.state.settings.highestInstalledVersionCode, 9);

        // 4. User cancellation keeps highestInstalled at 9, clears session IDs, keeps pending 10.
        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        await h.service.handleUpdateEvent({
          'type': 'install_cancelled',
          'sessionId': h.service.state.activeInstallSessionId,
          'attemptId': h.service.state.activeInstallAttemptId,
        });
        expect(h.service.state.stage, UpdateStage.cancelled);
        expect(h.service.state.settings.highestInstalledVersionCode, 9);
        expect(h.service.state.settings.pendingVersionCode, 10);
        expect(h.service.state.settings.pendingInstallSessionId, isNull);
        expect(h.service.state.settings.pendingInstallAttemptId, isNull);

        // 5. Failed Android installation keeps highestInstalled at 9, keeps pending 10.
        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        await h.service.handleUpdateEvent({
          'type': 'install_failed',
          'sessionId': h.service.state.activeInstallSessionId,
          'attemptId': h.service.state.activeInstallAttemptId,
          'nativeStatusCode': 8,
          'androidSdkInt': 34,
        });
        expect(h.service.state.stage, UpdateStage.error);
        expect(
          h.service.state.errorCode,
          WhatMashErrorCodes.updateInstallTimeout,
        );
        expect(h.service.state.settings.highestInstalledVersionCode, 9);
        expect(h.service.state.settings.pendingVersionCode, 10);

        // 6. Failed post-install version check keeps highestInstalled at 9.
        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        await h.service.handleUpdateEvent({
          'type': 'install_success',
          'sessionId': h.service.state.activeInstallSessionId,
          'attemptId': h.service.state.activeInstallAttemptId,
        });
        expect(h.service.state.stage, UpdateStage.error);
        expect(h.service.state.errorCode, 'install_version_mismatch');
        expect(h.service.state.settings.highestInstalledVersionCode, 9);
        expect(h.service.state.settings.pendingVersionCode, 10);

        // 7. Failed post-install cert check keeps highestInstalled at 9.
        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        final badCertSession = h.service.state.activeInstallSessionId;
        final badCertAttempt = h.service.state.activeInstallAttemptId;
        h.bridge.installedInfo = const InstalledAppInfo(
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.3',
          versionCode: 10,
          signingCertSha256: _wrongCert,
        );
        await h.service.handleUpdateEvent({
          'type': 'install_success',
          'sessionId': badCertSession,
          'attemptId': badCertAttempt,
        });
        expect(h.service.state.stage, UpdateStage.error);
        expect(h.service.state.errorCode, 'signing_cert_mismatch');
        expect(h.service.state.settings.highestInstalledVersionCode, 9);
        expect(h.service.state.settings.pendingVersionCode, 10);

        // 8. Successful install + verification advances highestInstalled to 10 & clears pending.
        h.bridge.installedInfo = const InstalledAppInfo(
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.2',
          versionCode: 9,
          signingCertSha256: _trustedCert,
        );
        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        final okSession = h.service.state.activeInstallSessionId;
        final okAttempt = h.service.state.activeInstallAttemptId;
        h.bridge.installedInfo = const InstalledAppInfo(
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.3',
          versionCode: 10,
          signingCertSha256: _trustedCert,
        );
        await h.service.handleUpdateEvent({
          'type': 'install_success',
          'sessionId': okSession,
          'attemptId': okAttempt,
        });
        expect(h.service.state.stage, UpdateStage.installed);
        expect(h.service.state.settings.highestInstalledVersionCode, 10);
        expect(h.service.state.settings.pendingVersionCode, isNull);
        expect(h.service.state.settings.pendingInstallAttemptId, isNull);
        expect(h.service.state.settings.pendingInstallSessionId, isNull);
      },
    );

    test(
      'process restart during pending update recovers safely without marking uninstalled version installed',
      () async {
        final h = await _createHarness(
          initialPrefs: {
            'lan_update_highest_installed_version_code': 9,
            'lan_update_trusted_signing_cert_sha256': _trustedCert,
          },
        );
        addTearDown(() async {
          h.service.dispose();
          await h.bridge.close();
          await h.server.close(force: true);
          await h.db.close();
          if (await h.tempDir.exists()) {
            await h.tempDir.delete(recursive: true);
          }
        });

        final manifest = await h.service.checkForUpdate(isManual: true);
        expect(manifest?.versionCode, 10);
        expect(await h.service.downloadAndVerifyUpdate(manifest!), isNotNull);
        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        final persistedAttempt = h.service.state.activeInstallAttemptId!;
        final persistedSession = h.service.state.activeInstallSessionId!;

        // Simulate cold restart with a fresh LanUpdateService sharing prefs & DB.
        final restarted = LanUpdateService(
          db: h.db,
          nativeBridge: h.bridge,
          notificationService: NotificationService(
            h.db,
            adapter: _NoopNotifAdapter(),
          ),
          backupService: BackupService(h.db, prefs: h.prefs),
          manifestVerifier: ManifestVerifier(publicKeyBase64: h.pubB64),
          prefs: h.prefs,
          allowLoopbackForTesting: true,
          downloadDirOverride: Directory(p.join(h.tempDir.path, 'dl')),
          preUpdateBackupDirOverride: Directory(p.join(h.tempDir.path, 'bak')),
          trustedSigningCertFallback: _trustedCert,
        );
        addTearDown(restarted.dispose);

        final loaded = await restarted.loadSettings();
        expect(loaded.highestInstalledVersionCode, 9);
        expect(loaded.pendingVersionCode, 10);
        expect(loaded.pendingInstallAttemptId, persistedAttempt);
        expect(loaded.pendingInstallSessionId, persistedSession);

        // App is still on 9 after restart -> DB integrity check MUST NOT advance high-water mark.
        expect(await restarted.verifyPostUpdateDatabaseIntegrity(), isTrue);
        expect(restarted.state.settings.highestInstalledVersionCode, 9);
        expect(restarted.state.stage, isNot(UpdateStage.installed));

        // Now simulate actual upgrade to 10 on disk with matching cert + DB marker.
        await h.db
            .into(h.db.appSettings)
            .insertOnConflictUpdate(
              AppSettingsCompanion.insert(
                key: 'pending_update_version_code',
                value: '10',
                updatedAt: Value(DateTime.now()),
              ),
            );
        h.bridge.installedInfo = const InstalledAppInfo(
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.3',
          versionCode: 10,
          signingCertSha256: _trustedCert,
        );
        expect(await restarted.verifyPostUpdateDatabaseIntegrity(), isTrue);
        expect(restarted.state.stage, UpdateStage.installed);
        expect(restarted.state.settings.highestInstalledVersionCode, 10);
        expect(restarted.state.settings.pendingVersionCode, isNull);
      },
    );

    test(
      'legacy preference migration (highest_verified=9, no highestInstalled, installed=7) accepts rescue 2.1.3+10',
      () async {
        final h = await _createHarness(
          initialPrefs: {'lan_update_highest_verified_version_code': 9},
          installedInfo: const InstalledAppInfo(
            packageId: UpdatePublicKey.expectedPackageId,
            versionName: '2.1.0',
            versionCode: 7,
            signingCertSha256: _trustedCert,
          ),
        );
        addTearDown(() async {
          h.service.dispose();
          await h.bridge.close();
          await h.server.close(force: true);
          await h.db.close();
          if (await h.tempDir.exists()) {
            await h.tempDir.delete(recursive: true);
          }
        });

        final loaded = await h.service.loadSettings();
        expect(loaded.highestVerifiedVersionCode, 9);
        expect(loaded.highestInstalledVersionCode, 0);
        expect(loaded.pendingVersionCode, isNull);

        final rescueManifest = await h.service.checkForUpdate(isManual: true);
        expect(rescueManifest, isNotNull);
        expect(rescueManifest!.versionCode, 10);
        expect(h.service.state.stage, UpdateStage.available);
        expect(h.service.state.settings.highestInstalledVersionCode, 0);
      },
    );

    test(
      'missing or stale install event IDs cannot falsely mark installation successful',
      () async {
        final h = await _createHarness(
          initialPrefs: {
            'lan_update_highest_installed_version_code': 9,
            'lan_update_trusted_signing_cert_sha256': _trustedCert,
          },
        );
        addTearDown(() async {
          h.service.dispose();
          await h.bridge.close();
          await h.server.close(force: true);
          await h.db.close();
          if (await h.tempDir.exists()) {
            await h.tempDir.delete(recursive: true);
          }
        });

        final manifest = await h.service.checkForUpdate(isManual: true);
        expect(await h.service.downloadAndVerifyUpdate(manifest!), isNotNull);

        // Attempt 1 cancelled -> capture stale IDs.
        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        final staleSessionId = h.service.state.activeInstallSessionId!;
        final staleAttemptId = h.service.state.activeInstallAttemptId!;
        await h.service.handleUpdateEvent({
          'type': 'install_cancelled',
          'sessionId': staleSessionId,
          'attemptId': staleAttemptId,
        });

        // Attempt 2 active.
        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        final liveSessionId = h.service.state.activeInstallSessionId!;
        final liveAttemptId = h.service.state.activeInstallAttemptId!;
        expect(liveSessionId, isNot(staleSessionId));

        h.bridge.installedInfo = const InstalledAppInfo(
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.3',
          versionCode: 10,
          signingCertSha256: _trustedCert,
        );

        // Missing IDs ignored.
        await h.service.handleUpdateEvent({'type': 'install_success'});
        expect(h.service.state.stage, UpdateStage.installing);
        expect(h.service.state.settings.highestInstalledVersionCode, 9);

        // Stale attempt 1 IDs ignored.
        await h.service.handleUpdateEvent({
          'type': 'install_success',
          'sessionId': staleSessionId,
          'attemptId': staleAttemptId,
        });
        expect(h.service.state.stage, UpdateStage.installing);
        expect(h.service.state.settings.highestInstalledVersionCode, 9);

        // Matching live attempt 2 IDs succeed.
        await h.service.handleUpdateEvent({
          'type': 'install_success',
          'sessionId': liveSessionId,
          'attemptId': liveAttemptId,
        });
        expect(h.service.state.stage, UpdateStage.installed);
        expect(h.service.state.settings.highestInstalledVersionCode, 10);
      },
    );

    test(
      'fail-closed guards: missing expected version, missing installed/trusted cert, missing sessionId, and double-tap prepareAndInstallUpdate',
      () async {
        // A. Missing trusted cert + missing installed cert blocks download/install.
        final hNoCert = await _createHarness(
          installedInfo: const InstalledAppInfo(
            packageId: UpdatePublicKey.expectedPackageId,
            versionName: '2.1.2',
            versionCode: 9,
          ),
          trustedSigningCertFallback: '',
        );
        addTearDown(() async {
          hNoCert.service.dispose();
          await hNoCert.bridge.close();
          await hNoCert.server.close(force: true);
          await hNoCert.db.close();
          if (await hNoCert.tempDir.exists()) {
            await hNoCert.tempDir.delete(recursive: true);
          }
        });
        hNoCert.bridge.verifyResult = const ApkVerificationResult(
          valid: true,
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.3',
          versionCode: 10,
          signingCertSha256: _trustedCert,
          installedSigningCertSha256: null,
        );
        final mNoCert = await hNoCert.service.checkForUpdate(isManual: true);
        expect(await hNoCert.service.downloadAndVerifyUpdate(mNoCert!), isNull);
        expect(hNoCert.service.state.errorCode, 'signing_cert_mismatch');

        // B. Missing sessionId from native launch fails closed.
        final hNoSess = await _createHarness(
          initialPrefs: {
            'lan_update_highest_installed_version_code': 9,
            'lan_update_trusted_signing_cert_sha256': _trustedCert,
          },
        );
        addTearDown(() async {
          hNoSess.service.dispose();
          await hNoSess.bridge.close();
          await hNoSess.server.close(force: true);
          await hNoSess.db.close();
          if (await hNoSess.tempDir.exists()) {
            await hNoSess.tempDir.delete(recursive: true);
          }
        });
        final mNoSess = await hNoSess.service.checkForUpdate(isManual: true);
        expect(
          await hNoSess.service.downloadAndVerifyUpdate(mNoSess!),
          isNotNull,
        );
        hNoSess.bridge.omitSessionId = true;
        expect(await hNoSess.service.prepareAndInstallUpdate(), isFalse);
        expect(hNoSess.service.state.stage, UpdateStage.error);
        expect(hNoSess.service.state.settings.pendingInstallSessionId, isNull);
        expect(hNoSess.service.state.settings.pendingVersionCode, 10);

        // C. Concurrent double-tap launches installer only once.
        hNoSess.bridge.omitSessionId = false;
        hNoSess.bridge.launchGate = Completer<void>();
        final f1 = hNoSess.service.prepareAndInstallUpdate();
        final f2 = hNoSess.service.prepareAndInstallUpdate();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        hNoSess.bridge.launchGate!.complete();
        final results = await Future.wait([f1, f2]);
        expect(results.where((ok) => ok).length, 1);
        expect(hNoSess.bridge.launchCalls, 2); // 1 omitted + 1 live

        // D. Missing expected versionCode on install_success fails closed.
        final liveSess = hNoSess.service.state.activeInstallSessionId!;
        final liveAtt = hNoSess.service.state.activeInstallAttemptId!;
        hNoSess.service.stateNotifier.value = hNoSess.service.state.copyWith(
          settings: hNoSess.service.state.settings.copyWith(
            clearPendingVersionCode: true,
          ),
          clearAvailableManifest: true,
        );
        await hNoSess.prefs.remove('lan_update_pending_version_code');
        await (hNoSess.db.delete(
          hNoSess.db.appSettings,
        )..where((s) => s.key.equals('pending_update_version_code'))).go();
        hNoSess.service.stateNotifier.value = hNoSess.service.state.copyWith(
          activeInstallSessionId: liveSess,
          activeInstallAttemptId: liveAtt,
        );
        await hNoSess.service.handleUpdateEvent({
          'type': 'install_success',
          'sessionId': liveSess,
          'attemptId': liveAtt,
        });
        expect(hNoSess.service.state.stage, UpdateStage.error);
        expect(hNoSess.service.state.errorCode, 'install_version_mismatch');
        expect(hNoSess.service.state.settings.highestInstalledVersionCode, 9);

        // E. Missing installed signing cert on verifyPostUpdateDatabaseIntegrity fails closed.
        await hNoSess.db
            .into(hNoSess.db.appSettings)
            .insertOnConflictUpdate(
              AppSettingsCompanion.insert(
                key: 'pending_update_version_code',
                value: '10',
                updatedAt: Value(DateTime.now()),
              ),
            );
        hNoSess.bridge.installedInfo = const InstalledAppInfo(
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '2.1.3',
          versionCode: 10,
        );
        expect(
          await hNoSess.service.verifyPostUpdateDatabaseIntegrity(),
          isFalse,
        );
        expect(hNoSess.service.state.errorCode, 'signing_cert_mismatch');
        expect(hNoSess.service.state.settings.highestInstalledVersionCode, 9);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 3. API-level guard for PackageInstaller status 8
  // ---------------------------------------------------------------------------
  group('PackageInstaller status 8 API-level guard', () {
    test('API 33 maps status 8 as STATUS_UNKNOWN_8, NOT timeout', () {
      final err33 = PackageInstallerStatusMapper.fromNativeStatus(
        8,
        androidSdkInt: 33,
      );
      expect(err33.nativeStatusName, 'STATUS_UNKNOWN_8');
      expect(err33.errorCode, WhatMashErrorCodes.updateInstallFailed);
      expect(err33.stateCode, 'installFailed');
      expect(err33.contextDetails['androidSdkInt'], '33');
    });

    test('API 34 and 35 map status 8 to STATUS_FAILURE_TIMEOUT', () {
      for (final sdk in [34, 35]) {
        final err = PackageInstallerStatusMapper.fromNativeStatus(
          8,
          androidSdkInt: sdk,
        );
        expect(err.nativeStatusName, 'STATUS_FAILURE_TIMEOUT');
        expect(err.errorCode, WhatMashErrorCodes.updateInstallTimeout);
        expect(err.stateCode, 'installTimeout');
        expect(err.contextDetails['androidSdkInt'], sdk.toString());
      }
    });

    test(
      'LanUpdateService honors androidSdkInt when handling native status 8',
      () async {
        final h = await _createHarness(
          initialPrefs: {
            'lan_update_highest_installed_version_code': 9,
            'lan_update_trusted_signing_cert_sha256': _trustedCert,
          },
        );
        addTearDown(() async {
          h.service.dispose();
          await h.bridge.close();
          await h.server.close(force: true);
          await h.db.close();
          if (await h.tempDir.exists()) {
            await h.tempDir.delete(recursive: true);
          }
        });

        final manifest = await h.service.checkForUpdate(isManual: true);
        expect(await h.service.downloadAndVerifyUpdate(manifest!), isNotNull);

        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        await h.service.handleUpdateEvent({
          'type': 'install_failed',
          'sessionId': h.service.state.activeInstallSessionId,
          'attemptId': h.service.state.activeInstallAttemptId,
          'nativeStatusCode': 8,
          'androidSdkInt': 33,
        });
        expect(
          h.service.state.errorCode,
          WhatMashErrorCodes.updateInstallFailed,
        );
        expect(
          h.service.state.diagnosticError?.nativeStatusName,
          'STATUS_UNKNOWN_8',
        );

        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        await h.service.handleUpdateEvent({
          'type': 'install_failed',
          'sessionId': h.service.state.activeInstallSessionId,
          'attemptId': h.service.state.activeInstallAttemptId,
          'nativeStatusCode': 8,
          'androidSdkInt': 35,
        });
        expect(
          h.service.state.errorCode,
          WhatMashErrorCodes.updateInstallTimeout,
        );
        expect(
          h.service.state.diagnosticError?.nativeStatusName,
          'STATUS_FAILURE_TIMEOUT',
        );
      },
    );
  });
}
