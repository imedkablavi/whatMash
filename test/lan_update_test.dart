import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart'
    show
        DatabaseConnection,
        OpeningDetails,
        QueryExecutor,
        QueryExecutorUser,
        Value;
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
import 'package:whatmash/data/repositories/category_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/lan_update_service.dart';
import 'package:whatmash/services/native_bridge_service.dart';
import 'package:whatmash/services/notification_service.dart';

class _RecordedNotification {
  const _RecordedNotification({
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
  final List<_RecordedNotification> immediate = [];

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
  }) async {
    immediate.add(
      _RecordedNotification(
        id: id,
        title: title,
        body: body,
        channelId: channelId,
        payload: payload,
      ),
    );
  }
}

class _FakeNativeBridge extends NativeBridgeService {
  _FakeNativeBridge({
    this.onWifi = true,
    this.wifiFingerprint = 'wifi-ssid-home-aa:bb:cc:dd:ee:ff',
    this.availableStorageBytes = 500 * 1024 * 1024,
    ApkVerificationResult? verifyResult,
  }) : verifyResult =
           verifyResult ??
           const ApkVerificationResult(
             valid: true,
             packageId: UpdatePublicKey.expectedPackageId,
             versionName: '1.3.0',
             versionCode: 4,
             signingCertSha256:
                 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
             installedSigningCertSha256:
                 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
           );

  InstalledAppInfo? installedInfo = const InstalledAppInfo(
    packageId: UpdatePublicKey.expectedPackageId,
    versionName: '1.2.0',
    versionCode: 3,
    signingCertSha256:
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  );
  bool onWifi;
  String? wifiFingerprint;
  int availableStorageBytes;
  bool localNetworkPermissionGranted = true;
  bool canInstall = true;
  bool startDiscoveryResult = true;
  bool installResult = true;
  ApkVerificationResult verifyResult;

  final StreamController<Map<dynamic, dynamic>> eventsController =
      StreamController<Map<dynamic, dynamic>>.broadcast();

  void Function(int timeoutMs)? onStartDiscovery;

  int startDiscoveryCalls = 0;
  int stopDiscoveryCalls = 0;
  int verifyApkCalls = 0;
  int installApkCalls = 0;
  String? lastVerifiedApkPath;
  String? lastInstalledApkPath;
  String? lastInstalledVersionName;

  @override
  Future<InstalledAppInfo?> getInstalledAppInfo() async => installedInfo;

  @override
  Future<bool> isOnWifi() async => onWifi;

  @override
  Future<String?> getWifiNetworkFingerprint() async => wifiFingerprint;

  @override
  Future<int> getAvailableStorageBytes() async => availableStorageBytes;

  @override
  Future<bool> isLocalNetworkPermissionGranted() async =>
      localNetworkPermissionGranted;

  @override
  Future<bool> requestLocalNetworkPermission() async =>
      localNetworkPermissionGranted;

  @override
  Future<bool> startLanDiscovery({int timeoutMs = 10000}) async {
    startDiscoveryCalls++;
    onStartDiscovery?.call(timeoutMs);
    return startDiscoveryResult;
  }

  @override
  Future<bool> stopLanDiscovery() async {
    stopDiscoveryCalls++;
    return true;
  }

  @override
  Future<ApkVerificationResult> verifyDownloadedApk(String apkPath) async {
    verifyApkCalls++;
    lastVerifiedApkPath = apkPath;
    return verifyResult;
  }

  @override
  Future<bool> canRequestPackageInstalls() async => canInstall;

  @override
  Future<bool> installApk({
    required String apkPath,
    required String versionName,
  }) async {
    installApkCalls++;
    lastInstalledApkPath = apkPath;
    lastInstalledVersionName = versionName;
    return installResult;
  }

  @override
  Future<ApkInstallLaunchResult> installApkWithResult({
    required String apkPath,
    required String versionName,
    String? attemptId,
  }) async {
    final launched = await installApk(
      apkPath: apkPath,
      versionName: versionName,
    );
    return ApkInstallLaunchResult(
      launched: launched,
      attemptId: attemptId,
      sessionId: launched ? 100 + installApkCalls : null,
      phase: launched ? 'commit_session' : 'verify_archive',
    );
  }

  @override
  Stream<Map<dynamic, dynamic>> get updateEventsStream =>
      eventsController.stream;

  Future<void> dispose() async {
    await eventsController.close();
  }
}

Future<({SimpleKeyPair keyPair, String publicKeyBase64})>
_generateEd25519KeyPair() async {
  final keyPair = await Ed25519().newKeyPair();
  final pub = await keyPair.extractPublicKey();
  return (keyPair: keyPair, publicKeyBase64: base64Encode(pub.bytes));
}

Future<Map<String, dynamic>> _createSignedManifest({
  required SimpleKeyPair keyPair,
  String packageId = UpdatePublicKey.expectedPackageId,
  String versionName = '1.3.0',
  int versionCode = 4,
  String apkFilename = 'whatmash-1.3.0+4.apk',
  String apkEndpoint = '/channels/lan_dev/whatmash-1.3.0+4.apk',
  int apkFileSize = 1024,
  String? sha256Hex,
  int minCompatibleVersionCode = 1,
  int dbSchemaVersion = 2,
  String releaseDate = '2026-12-24T12:00:00.000Z',
  String changelog = 'QA test release',
  String channel = 'lan_dev',
}) async {
  final payload = <String, dynamic>{
    'apkEndpoint': apkEndpoint,
    'apkFileSize': apkFileSize,
    'apkFilename': apkFilename,
    'channel': channel,
    'changelog': changelog,
    'dbSchemaVersion': dbSchemaVersion,
    'minCompatibleVersionCode': minCompatibleVersionCode,
    'packageId': packageId,
    'releaseDate': releaseDate,
    'sha256': sha256Hex ?? 'b' * 64,
    'versionCode': versionCode,
    'versionName': versionName,
  };
  final canonical = canonicalJson(payload);
  final sig = await Ed25519().sign(utf8.encode(canonical), keyPair: keyPair);
  return <String, dynamic>{
    ...payload,
    'signatureAlgorithm': 'Ed25519',
    'signature': base64Encode(sig.bytes),
  };
}

Future<int> _findFreePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

class _TestHarness {
  _TestHarness({
    required this.db,
    required this.bridge,
    required this.notifications,
    required this.notificationService,
    required this.backupService,
    required this.service,
    required this.tempDir,
    required this.downloadDir,
    required this.backupDir,
    required this.keyPair,
    required this.publicKeyBase64,
    required this.prefs,
  });

  final AppDatabase db;
  final _FakeNativeBridge bridge;
  final _FakeNotificationAdapter notifications;
  final NotificationService notificationService;
  final BackupService backupService;
  final LanUpdateService service;
  final Directory tempDir;
  final Directory downloadDir;
  final Directory backupDir;
  final SimpleKeyPair keyPair;
  final String publicKeyBase64;
  final SharedPreferences prefs;

  Future<void> dispose() async {
    service.dispose();
    await bridge.dispose();
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  }
}

Future<_TestHarness> _createHarness({
  bool useDiskDb = false,
  bool allowLoopbackForTesting = true,
  String? publicKeyOverride,
  _FakeNativeBridge? bridgeOverride,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();
  final tempDir = await Directory.systemTemp.createTemp('whatmash_lan_test_');
  final downloadDir = Directory(p.join(tempDir.path, 'downloads'));
  final backupDir = Directory(p.join(tempDir.path, 'backups'));
  await downloadDir.create(recursive: true);
  await backupDir.create(recursive: true);

  final db = useDiskDb
      ? AppDatabase.forTesting(
          DatabaseConnection(
            NativeDatabase(File(p.join(tempDir.path, 'whatmash.db'))),
            closeStreamsSynchronously: true,
          ),
        )
      : AppDatabase.forTesting(
          DatabaseConnection(
            NativeDatabase.memory(),
            closeStreamsSynchronously: true,
          ),
        );

  final keys = await _generateEd25519KeyPair();
  final bridge = bridgeOverride ?? _FakeNativeBridge();
  final notifAdapter = _FakeNotificationAdapter();
  final notifService = NotificationService(
    db,
    nativeBridge: bridge,
    adapter: notifAdapter,
  );
  final backupService = BackupService(db);
  final service = LanUpdateService(
    db: db,
    nativeBridge: bridge,
    backupService: backupService,
    notificationService: notifService,
    prefs: prefs,
    manifestVerifier: ManifestVerifier(
      publicKeyBase64: publicKeyOverride ?? keys.publicKeyBase64,
    ),
    downloadDirOverride: downloadDir,
    preUpdateBackupDirOverride: backupDir,
    allowLoopbackForTesting: allowLoopbackForTesting,
  );

  return _TestHarness(
    db: db,
    bridge: bridge,
    notifications: notifAdapter,
    notificationService: notifService,
    backupService: backupService,
    service: service,
    tempDir: tempDir,
    downloadDir: downloadDir,
    backupDir: backupDir,
    keyPair: keys.keyPair,
    publicKeyBase64: keys.publicKeyBase64,
    prefs: prefs,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  // ---------------------------------------------------------------------------
  // 1. LanAddressValidator & Manual Endpoint Parsing
  // ---------------------------------------------------------------------------
  group('LanAddressValidator & endpoint parsing', () {
    test('accepts RFC-1918 IPv4 and IPv6 link-local/ULA addresses', () {
      expect(LanAddressValidator.isAllowedLanHost('10.0.0.1'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('10.255.255.254'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('172.16.0.1'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('172.31.255.254'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('192.168.1.10'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('192.168.0.255'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('fe80::1'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('fe80::1%wlan0'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('[fe80::1]'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('fc00::1'), isTrue);
      expect(LanAddressValidator.isAllowedLanHost('fd12:3456::1'), isTrue);
      expect(
        LanAddressValidator.isAllowedLanHost('::ffff:192.168.1.10'),
        isTrue,
      );
    });

    test(
      'rejects public IPs, boundary non-RFC1918, hostnames, and empty input',
      () {
        expect(LanAddressValidator.isAllowedLanHost(''), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('   '), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('8.8.8.8'), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('1.1.1.1'), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('172.15.255.255'), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('172.32.0.1'), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('192.169.1.1'), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('2001:db8::1'), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('example.com'), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('localhost'), isFalse);
        expect(LanAddressValidator.isAllowedLanHost('192.168.01.10'), isFalse);
      },
    );

    test('loopback is allowed ONLY when allowLoopback is true', () {
      expect(LanAddressValidator.isAllowedLanHost('127.0.0.1'), isFalse);
      expect(
        LanAddressValidator.isAllowedLanHost('127.0.0.1', allowLoopback: true),
        isTrue,
      );
      expect(LanAddressValidator.isAllowedLanHost('::1'), isFalse);
      expect(
        LanAddressValidator.isAllowedLanHost('::1', allowLoopback: true),
        isTrue,
      );
      expect(LanAddressValidator.isAllowedLanHost('::ffff:127.0.0.1'), isFalse);
      expect(
        LanAddressValidator.isAllowedLanHost(
          '::ffff:127.0.0.1',
          allowLoopback: true,
        ),
        isTrue,
      );
    });

    test(
      'parseManualEndpoint accepts valid LAN endpoints and rejects unsafe ones',
      () {
        final bare = LanAddressValidator.parseManualEndpoint(
          '192.168.1.108:8443',
        );
        expect(bare, isNotNull);
        expect(bare!.host, '192.168.1.108');
        expect(bare.port, 8443);
        expect(bare.useHttp, isFalse);
        expect(bare.baseUrl, 'https://192.168.1.108:8443');

        final httpEp = LanAddressValidator.parseManualEndpoint(
          'http://10.0.0.5:8080',
        );
        expect(httpEp, isNotNull);
        expect(httpEp!.useHttp, isTrue);
        expect(httpEp.baseUrl, 'http://10.0.0.5:8080');

        final httpsEp = LanAddressValidator.parseManualEndpoint(
          'https://172.16.4.2:9443',
        );
        expect(httpsEp, isNotNull);
        expect(httpsEp!.baseUrl, 'https://172.16.4.2:9443');

        final ipv6Ep = LanAddressValidator.parseManualEndpoint(
          'https://[fd00::1]:8443',
        );
        expect(ipv6Ep, isNotNull);
        expect(ipv6Ep!.host, 'fd00::1');
        expect(ipv6Ep.port, 8443);

        // Rejected cases
        expect(
          LanAddressValidator.parseManualEndpoint('127.0.0.1:8443'),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint(
            '127.0.0.1:8443',
            allowLoopback: true,
          ),
          isNotNull,
        );
        expect(LanAddressValidator.parseManualEndpoint('8.8.8.8:8443'), isNull);
        expect(LanAddressValidator.parseManualEndpoint('1.1.1.1:8443'), isNull);
        expect(
          LanAddressValidator.parseManualEndpoint('https://example.com:8443'),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint('user:pass@192.168.1.10'),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint(
            'https://user:pass@192.168.1.10:8443',
          ),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint('ftp://192.168.1.10:21'),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint('file:///etc/passwd'),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint('javascript:alert(1)'),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint(
            'https://192.168.1.10:8443/../secret',
          ),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint('192.168.1.10:8443/sub/path'),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint('192.168.1.10:8443?foo=bar'),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint('192.168.1.10:8443#frag'),
          isNull,
        );
        expect(
          LanAddressValidator.parseManualEndpoint('192.168.1.10:99999'),
          isNull,
        );
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 2. Server Discovery
  // ---------------------------------------------------------------------------
  group('LAN server discovery', () {
    test(
      'NSD discovery emits server_discovered + discovery_finished',
      () async {
        final h = await _createHarness();
        addTearDown(h.dispose);

        await h.service.saveSettings(
          const LanUpdateSettings(channel: UpdateChannel.lanDev),
        );

        h.bridge.onStartDiscovery = (_) {
          scheduleMicrotask(() {
            // Non-LAN / wrong package events must be ignored.
            h.bridge.eventsController.add({
              'type': 'server_discovered',
              'serviceName': 'Evil',
              'host': '8.8.8.8',
              'port': 8443,
              'protocol': 'https',
              'packageId': UpdatePublicKey.expectedPackageId,
              'channel': 'lan_dev',
            });
            h.bridge.eventsController.add({
              'type': 'server_discovered',
              'serviceName': 'WrongApp',
              'host': '192.168.1.50',
              'port': 8443,
              'protocol': 'https',
              'packageId': 'com.other.app',
              'channel': 'lan_dev',
            });
            // Valid WhatMash LAN server
            h.bridge.eventsController.add({
              'type': 'server_discovered',
              'serviceName': 'WhatMash Dev Laptop',
              'host': '192.168.1.42',
              'port': 8443,
              'protocol': 'https',
              'packageId': UpdatePublicKey.expectedPackageId,
              'channel': 'lan_dev',
              'certPinSha256': 'c' * 64,
              'versionCode': 4,
              'versionName': '1.3.0',
            });
            h.bridge.eventsController.add({'type': 'discovery_finished'});
          });
        };

        final found = await h.service.discoverServer(
          timeout: const Duration(seconds: 2),
        );
        expect(found, isNotNull);
        expect(found!.host, '192.168.1.42');
        expect(found.port, 8443);
        expect(found.certPinSha256, 'c' * 64);
        expect(h.service.state.discoveryStatus, 'found');
        expect(h.service.state.discoveredServer?.host, '192.168.1.42');
        expect(h.bridge.startDiscoveryCalls, 1);
        expect(h.bridge.stopDiscoveryCalls, 1);
      },
    );

    test('falls back to manual IP:port when NSD finds nothing', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);

      await h.service.saveSettings(
        const LanUpdateSettings(
          channel: UpdateChannel.manual,
          manualHost: '192.168.1.77',
          manualPort: 9443,
          manualUseHttp: false,
          manualCertPinSha256:
              'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd',
        ),
      );

      h.bridge.onStartDiscovery = (_) {
        scheduleMicrotask(() {
          h.bridge.eventsController.add({'type': 'discovery_finished'});
        });
      };

      final found = await h.service.discoverServer(
        timeout: const Duration(seconds: 2),
      );
      expect(found, isNotNull);
      expect(found!.serviceName, 'manual');
      expect(found.host, '192.168.1.77');
      expect(found.port, 9443);
      expect(h.service.state.discoveryStatus, 'manual_fallback');
    });

    test('continues cleanly offline when server is unavailable', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);

      await h.service.saveSettings(
        const LanUpdateSettings(channel: UpdateChannel.lanDev),
      );

      h.bridge.onStartDiscovery = (_) {
        scheduleMicrotask(() {
          h.bridge.eventsController.add({'type': 'discovery_finished'});
        });
      };

      final found = await h.service.discoverServer(
        timeout: const Duration(seconds: 2),
      );
      expect(found, isNull);
      expect(h.service.state.stage, UpdateStage.idle);
      expect(h.service.state.discoveryStatus, 'not_found');
      expect(h.service.state.discoveredServer, isNull);

      final manifest = await h.service.checkForUpdate(isManual: true);
      expect(manifest, isNull);
      expect(h.service.state.stage, UpdateStage.error);
      expect(h.service.state.errorCode, 'server_not_found');
    });
  });

  // ---------------------------------------------------------------------------
  // 3. Wrong Server Handling
  // ---------------------------------------------------------------------------
  group('Wrong server protection', () {
    test(
      'rejects non-WhatMash JSON, HTTP 404, and external 302 redirect without following',
      () async {
        final h = await _createHarness(allowLoopbackForTesting: true);
        addTearDown(h.dispose);

        var mode = 'non_whatmash';
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (mode == 'non_whatmash') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'hello': 'not-a-manifest'}));
          } else if (mode == 'not_found') {
            req.response
              ..statusCode = HttpStatus.notFound
              ..write('Not found');
          } else if (mode == 'redirect') {
            req.response
              ..statusCode = HttpStatus.movedTemporarily
              ..headers.set(
                HttpHeaders.locationHeader,
                'https://evil.example/manifest.json',
              );
          }
          await req.response.close();
        });

        await h.service.saveSettings(
          LanUpdateSettings(
            channel: UpdateChannel.lanDev,
            manualHost: '127.0.0.1',
            manualPort: server.port,
            manualUseHttp: true,
          ),
        );

        // 1) Non-WhatMash JSON
        final res1 = await h.service.checkForUpdate(isManual: true);
        expect(res1, isNull);
        expect(h.service.state.stage, UpdateStage.error);
        expect(h.service.state.errorCode, 'invalid_manifest');

        // 2) HTTP 404
        mode = 'not_found';
        final res2 = await h.service.checkForUpdate(isManual: true);
        expect(res2, isNull);
        expect(h.service.state.stage, UpdateStage.error);
        expect(h.service.state.errorCode, 'http_404');

        // 3) 302 redirect to external host MUST NOT be followed
        mode = 'redirect';
        final res3 = await h.service.checkForUpdate(isManual: true);
        expect(res3, isNull);
        expect(h.service.state.stage, UpdateStage.error);
        expect(h.service.state.errorCode, 'http_302');
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 4. ManifestVerifier (Ed25519)
  // ---------------------------------------------------------------------------
  group('ManifestVerifier (Ed25519)', () {
    late SimpleKeyPair keyPair;
    late ManifestVerifier verifier;

    setUp(() async {
      final keys = await _generateEd25519KeyPair();
      keyPair = keys.keyPair;
      verifier = ManifestVerifier(publicKeyBase64: keys.publicKeyBase64);
    });

    test(
      'accepts valid Ed25519-signed manifest with higher versionCode',
      () async {
        final manifest = await _createSignedManifest(
          keyPair: keyPair,
          versionCode: 4,
          versionName: '1.3.0',
        );
        final result = await verifier.verify(
          rawManifest: manifest,
          installedVersionCode: 3,
          highestVerifiedVersionCode: 3,
          expectedChannel: 'lan_dev',
        );
        expect(result.isValid, isTrue);
        expect(result.manifest?.versionCode, 4);
      },
    );

    test('rejects tampered changelog with invalid_signature', () async {
      final manifest = await _createSignedManifest(keyPair: keyPair);
      manifest['changelog'] = 'Evil injected changelog';
      final result = await verifier.verify(
        rawManifest: manifest,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(result.isValid, isFalse);
      expect(result.errorCode, 'invalid_signature');
    });

    test('rejects tampered sha256 with invalid_signature', () async {
      final manifest = await _createSignedManifest(keyPair: keyPair);
      manifest['sha256'] = 'f' * 64;
      final result = await verifier.verify(
        rawManifest: manifest,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(result.isValid, isFalse);
      expect(result.errorCode, 'invalid_signature');
    });

    test('rejects manifest signed with wrong key', () async {
      final wrongKeys = await _generateEd25519KeyPair();
      final manifest = await _createSignedManifest(keyPair: wrongKeys.keyPair);
      final result = await verifier.verify(
        rawManifest: manifest,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(result.isValid, isFalse);
      expect(result.errorCode, 'invalid_signature');
    });

    test('rejects wrong package ID', () async {
      final manifest = await _createSignedManifest(
        keyPair: keyPair,
        packageId: 'com.evil.clone',
      );
      final result = await verifier.verify(
        rawManifest: manifest,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(result.isValid, isFalse);
      expect(result.errorCode, 'wrong_package_id');
    });

    test('rejects same version (same_version)', () async {
      final manifest = await _createSignedManifest(
        keyPair: keyPair,
        versionCode: 3,
      );
      final result = await verifier.verify(
        rawManifest: manifest,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(result.isValid, isFalse);
      expect(result.errorCode, 'same_version');
    });

    test('rejects lower version (downgrade_rejected)', () async {
      final manifest = await _createSignedManifest(
        keyPair: keyPair,
        versionCode: 2,
      );
      final result = await verifier.verify(
        rawManifest: manifest,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(result.isValid, isFalse);
      expect(result.errorCode, 'downgrade_rejected');
    });

    test(
      'rejects replay/rollback (versionCode <= highestVerifiedVersionCode)',
      () async {
        final manifest = await _createSignedManifest(
          keyPair: keyPair,
          versionCode: 4,
        );
        final result = await verifier.verify(
          rawManifest: manifest,
          installedVersionCode: 3,
          highestVerifiedVersionCode: 4,
        );
        expect(result.isValid, isFalse);
        expect(result.errorCode, 'replay_rejected');

        final olderThanHighest = await verifier.verify(
          rawManifest: manifest,
          installedVersionCode: 2,
          highestVerifiedVersionCode: 5,
        );
        expect(olderThanHighest.isValid, isFalse);
        expect(olderThanHighest.errorCode, 'replay_rejected');
      },
    );

    test('rejects incompatible minCompatibleVersionCode > installed', () async {
      final manifest = await _createSignedManifest(
        keyPair: keyPair,
        versionCode: 10,
        minCompatibleVersionCode: 5,
      );
      final result = await verifier.verify(
        rawManifest: manifest,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(result.isValid, isFalse);
      expect(result.errorCode, 'incompatible_version');
    });

    test('rejects path traversal in apkEndpoint and apkFilename', () async {
      final badEndpoint = await _createSignedManifest(
        keyPair: keyPair,
        apkEndpoint: '/../secret',
      );
      final resEndpoint = await verifier.verify(
        rawManifest: badEndpoint,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(resEndpoint.isValid, isFalse);
      expect(resEndpoint.errorCode, 'invalid_apk_endpoint');

      final badNestedEndpoint = await _createSignedManifest(
        keyPair: keyPair,
        apkEndpoint: '/channels/lan_dev/../keys/ed25519-private.pem',
      );
      final resNested = await verifier.verify(
        rawManifest: badNestedEndpoint,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(resNested.isValid, isFalse);
      expect(resNested.errorCode, 'invalid_apk_endpoint');

      final badFilename = await _createSignedManifest(
        keyPair: keyPair,
        apkFilename: '../evil.apk',
      );
      final resFilename = await verifier.verify(
        rawManifest: badFilename,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(resFilename.isValid, isFalse);
      expect(resFilename.errorCode, 'invalid_apk_filename');

      final badExt = await _createSignedManifest(
        keyPair: keyPair,
        apkFilename: 'payload.sh',
      );
      final resExt = await verifier.verify(
        rawManifest: badExt,
        installedVersionCode: 3,
        highestVerifiedVersionCode: 0,
      );
      expect(resExt.isValid, isFalse);
      expect(resExt.errorCode, 'invalid_apk_filename');
    });
  });

  // ---------------------------------------------------------------------------
  // 5. Download & Verification Guards
  // ---------------------------------------------------------------------------
  group('Download & verification guards', () {
    final apkBytes = List<int>.generate(4096, (i) => (i * 31 + 7) & 0xff);
    final validSha256 = crypto.sha256.convert(apkBytes).toString();

    Future<
      ({HttpServer server, LanUpdateService service, _TestHarness harness})
    >
    setupDownloadServer(
      Future<void> Function(HttpRequest req) handler, {
      _FakeNativeBridge? bridge,
    }) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen(handler);
      final h = await _createHarness(
        allowLoopbackForTesting: true,
        bridgeOverride: bridge,
      );
      await h.service.saveSettings(
        LanUpdateSettings(
          channel: UpdateChannel.lanDev,
          manualHost: '127.0.0.1',
          manualPort: server.port,
          manualUseHttp: true,
        ),
      );
      return (server: server, service: h.service, harness: h);
    }

    test('rejects invalid SHA-256 and deletes .part temp file', () async {
      final ctx = await setupDownloadServer((req) async {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentLength = apkBytes.length
          ..add(apkBytes);
        await req.response.close();
      });
      addTearDown(() async {
        await ctx.server.close(force: true);
        await ctx.harness.dispose();
      });

      final raw = await _createSignedManifest(
        keyPair: ctx.harness.keyPair,
        apkFileSize: apkBytes.length,
        sha256Hex: '0' * 64,
      );
      final manifest = UpdateManifest.fromJson(raw);

      final result = await ctx.service.downloadAndVerifyUpdate(manifest);
      expect(result, isNull);
      expect(ctx.service.state.stage, UpdateStage.error);
      expect(ctx.service.state.errorCode, 'sha256_mismatch');
      expect(
        File(
          p.join(ctx.harness.downloadDir.path, '${manifest.apkFilename}.part'),
        ).existsSync(),
        isFalse,
      );
      expect(ctx.harness.notifications.immediate, isNotEmpty);
    });

    test(
      'rejects corrupted APK (verifyDownloadedApk valid: false) and deletes .part file',
      () async {
        final bridge = _FakeNativeBridge(
          verifyResult: const ApkVerificationResult(
            valid: false,
            errorCode: 'corrupted_apk',
            errorMessage: 'Archive failed integrity check',
          ),
        );
        final ctx = await setupDownloadServer((req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = apkBytes.length
            ..add(apkBytes);
          await req.response.close();
        }, bridge: bridge);
        addTearDown(() async {
          await ctx.server.close(force: true);
          await ctx.harness.dispose();
        });

        final manifest = UpdateManifest.fromJson(
          await _createSignedManifest(
            keyPair: ctx.harness.keyPair,
            apkFileSize: apkBytes.length,
            sha256Hex: validSha256,
          ),
        );

        final result = await ctx.service.downloadAndVerifyUpdate(manifest);
        expect(result, isNull);
        expect(ctx.service.state.stage, UpdateStage.error);
        expect(ctx.service.state.errorCode, 'corrupted_apk');
        expect(bridge.verifyApkCalls, 1);
        expect(
          File(
            p.join(
              ctx.harness.downloadDir.path,
              '${manifest.apkFilename}.part',
            ),
          ).existsSync(),
          isFalse,
        );
      },
    );

    test('rejects wrong APK signing certificate and deletes .part file', () async {
      final bridge = _FakeNativeBridge(
        verifyResult: const ApkVerificationResult(
          valid: true,
          packageId: UpdatePublicKey.expectedPackageId,
          versionName: '1.3.0',
          versionCode: 4,
          signingCertSha256:
              '9999999999999999999999999999999999999999999999999999999999999999',
          installedSigningCertSha256:
              'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        ),
      );
      final ctx = await setupDownloadServer((req) async {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentLength = apkBytes.length
          ..add(apkBytes);
        await req.response.close();
      }, bridge: bridge);
      addTearDown(() async {
        await ctx.server.close(force: true);
        await ctx.harness.dispose();
      });

      final manifest = UpdateManifest.fromJson(
        await _createSignedManifest(
          keyPair: ctx.harness.keyPair,
          apkFileSize: apkBytes.length,
          sha256Hex: validSha256,
        ),
      );

      final result = await ctx.service.downloadAndVerifyUpdate(manifest);
      expect(result, isNull);
      expect(ctx.service.state.stage, UpdateStage.error);
      expect(ctx.service.state.errorCode, 'signing_cert_mismatch');
      expect(
        File(
          p.join(ctx.harness.downloadDir.path, '${manifest.apkFilename}.part'),
        ).existsSync(),
        isFalse,
      );
    });

    test(
      'interrupted download cleans up .part file and allows retry',
      () async {
        var attempt = 0;
        final ctx = await setupDownloadServer((req) async {
          attempt++;
          if (attempt == 1) {
            final socket = await req.response.detachSocket(writeHeaders: false);
            socket.write(
              'HTTP/1.1 200 OK\r\n'
              'Content-Length: ${apkBytes.length}\r\n'
              'Content-Type: application/octet-stream\r\n'
              'Connection: close\r\n\r\n',
            );
            socket.add(apkBytes.sublist(0, 1024));
            await socket.flush();
            socket.destroy();
            return;
          }
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = apkBytes.length
            ..add(apkBytes);
          await req.response.close();
        });
        addTearDown(() async {
          await ctx.server.close(force: true);
          await ctx.harness.dispose();
        });

        final manifest = UpdateManifest.fromJson(
          await _createSignedManifest(
            keyPair: ctx.harness.keyPair,
            apkFileSize: apkBytes.length,
            sha256Hex: validSha256,
          ),
        );

        final first = await ctx.service.downloadAndVerifyUpdate(manifest);
        expect(first, isNull);
        expect(ctx.service.state.stage, UpdateStage.error);
        expect(
          File(
            p.join(
              ctx.harness.downloadDir.path,
              '${manifest.apkFilename}.part',
            ),
          ).existsSync(),
          isFalse,
        );
        expect(ctx.harness.notifications.immediate, isNotEmpty);

        // Retry succeeds cleanly
        final second = await ctx.service.downloadAndVerifyUpdate(manifest);
        expect(second, isNotNull);
        expect(File(second!).existsSync(), isTrue);
        expect(ctx.service.state.stage, UpdateStage.readyToInstall);
      },
    );

    test(
      'rejects insufficient storage BEFORE making any download request',
      () async {
        var requestCount = 0;
        final bridge = _FakeNativeBridge(availableStorageBytes: 1024);
        final ctx = await setupDownloadServer((req) async {
          requestCount++;
          req.response
            ..statusCode = HttpStatus.ok
            ..add(apkBytes);
          await req.response.close();
        }, bridge: bridge);
        addTearDown(() async {
          await ctx.server.close(force: true);
          await ctx.harness.dispose();
        });

        final manifest = UpdateManifest.fromJson(
          await _createSignedManifest(
            keyPair: ctx.harness.keyPair,
            apkFileSize: apkBytes.length,
            sha256Hex: validSha256,
          ),
        );

        final result = await ctx.service.downloadAndVerifyUpdate(manifest);
        expect(result, isNull);
        expect(ctx.service.state.stage, UpdateStage.error);
        expect(ctx.service.state.errorCode, 'insufficient_storage');
        expect(requestCount, 0);
      },
    );

    test(
      'Wi-Fi disconnection mid-download aborts cleanly and deletes .part file',
      () async {
        final gate = Completer<void>();
        final ctx = await setupDownloadServer((req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = apkBytes.length;
          req.response.bufferOutput = false;
          req.response.add(apkBytes.sublist(0, 1024));
          await req.response.flush();
          await gate.future;
          try {
            req.response.add(apkBytes.sublist(1024));
            await req.response.close();
          } catch (_) {}
        });
        addTearDown(() async {
          if (!gate.isCompleted) gate.complete();
          await ctx.server.close(force: true);
          await ctx.harness.dispose();
        });

        final manifest = UpdateManifest.fromJson(
          await _createSignedManifest(
            keyPair: ctx.harness.keyPair,
            apkFileSize: apkBytes.length,
            sha256Hex: validSha256,
          ),
        );

        var disconnected = false;
        // Wait up to 5s to observe cancellation behavior
        final result = await ctx.service
            .downloadAndVerifyUpdate(
              manifest,
              onProgress: (received, total) {
                if (!disconnected && received > 0) {
                  disconnected = true;
                  unawaited(
                    ctx.service.handleUpdateEvent({
                      'type': 'wifi_changed',
                      'connected': false,
                    }),
                  );
                  if (!gate.isCompleted) gate.complete();
                }
              },
            )
            .timeout(const Duration(seconds: 5));

        expect(result, isNull);
        expect(ctx.service.state.stage, UpdateStage.cancelled);
        expect(ctx.service.state.errorCode, 'wifi_changed');
        expect(ctx.service.state.isOnWifi, isFalse);
        expect(
          File(
            p.join(
              ctx.harness.downloadDir.path,
              '${manifest.apkFilename}.part',
            ),
          ).existsSync(),
          isFalse,
        );
      },
    );

    test(
      'Wi-Fi network change (new fingerprint) mid-download cancels cleanly',
      () async {
        final gate = Completer<void>();
        final bridge = _FakeNativeBridge(wifiFingerprint: 'wifi-network-A');
        final ctx = await setupDownloadServer((req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = apkBytes.length;
          req.response.bufferOutput = false;
          req.response.add(apkBytes.sublist(0, 1024));
          await req.response.flush();
          await gate.future;
          try {
            req.response.add(apkBytes.sublist(1024));
            await req.response.close();
          } catch (_) {}
        }, bridge: bridge);
        addTearDown(() async {
          if (!gate.isCompleted) gate.complete();
          await ctx.server.close(force: true);
          await ctx.harness.dispose();
        });

        final manifest = UpdateManifest.fromJson(
          await _createSignedManifest(
            keyPair: ctx.harness.keyPair,
            apkFileSize: apkBytes.length,
            sha256Hex: validSha256,
          ),
        );

        var switched = false;
        final result = await ctx.service
            .downloadAndVerifyUpdate(
              manifest,
              onProgress: (received, total) {
                if (!switched && received > 0) {
                  switched = true;
                  unawaited(
                    ctx.service.handleUpdateEvent({
                      'type': 'wifi_changed',
                      'connected': true,
                      'fingerprint': 'wifi-network-B',
                    }),
                  );
                  if (!gate.isCompleted) gate.complete();
                }
              },
            )
            .timeout(const Duration(seconds: 5));

        expect(result, isNull);
        expect(ctx.service.state.stage, UpdateStage.cancelled);
        expect(ctx.service.state.errorCode, 'wifi_changed');
        expect(ctx.service.lastWifiFingerprint, 'wifi-network-B');
        expect(
          File(
            p.join(
              ctx.harness.downloadDir.path,
              '${manifest.apkFilename}.part',
            ),
          ).existsSync(),
          isFalse,
        );
      },
    );

    test(
      'blocks download before starting when Wi-Fi is disconnected',
      () async {
        var requestCount = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((req) async {
          requestCount++;
          req.response.statusCode = HttpStatus.ok;
          await req.response.close();
        });
        final bridge = _FakeNativeBridge(onWifi: false);
        final h = await _createHarness(
          allowLoopbackForTesting: false,
          bridgeOverride: bridge,
        );
        addTearDown(() async {
          await server.close(force: true);
          await h.dispose();
        });

        await h.service.saveSettings(
          LanUpdateSettings(
            channel: UpdateChannel.lanDev,
            manualHost: '192.168.1.55',
            manualPort: server.port,
            manualUseHttp: true,
          ),
        );
        final manifest = UpdateManifest.fromJson(
          await _createSignedManifest(
            keyPair: h.keyPair,
            apkFileSize: apkBytes.length,
            sha256Hex: validSha256,
          ),
        );

        final result = await h.service.downloadAndVerifyUpdate(manifest);
        expect(result, isNull);
        expect(h.service.state.stage, UpdateStage.error);
        expect(h.service.state.errorCode, 'wifi_required');
        expect(requestCount, 0);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 6. Installation Events
  // ---------------------------------------------------------------------------
  group('Installation events', () {
    test(
      'install_cancelled moves state to cancelled, preserves data, and allows retry',
      () async {
        final h = await _createHarness();
        addTearDown(h.dispose);

        final bankRepo = BankAccountRepository(h.db);
        final bankId = await bankRepo.createBank(name: 'KeepBank');
        final accId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'TRY Main',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 250000,
        );

        final apkFile = File(
          p.join(h.downloadDir.path, 'whatmash-1.3.0+4.apk'),
        );
        await apkFile.writeAsBytes([1, 2, 3, 4]);
        final manifest = UpdateManifest.fromJson(
          await _createSignedManifest(keyPair: h.keyPair, apkFileSize: 4),
        );

        h.service.stateNotifier.value = LanUpdateState(
          stage: UpdateStage.readyToInstall,
          availableManifest: manifest,
          downloadedApkPath: apkFile.path,
        );

        final firstLaunch = await h.service.prepareAndInstallUpdate();
        expect(firstLaunch, isTrue);
        expect(h.bridge.installApkCalls, 1);

        await h.service.handleUpdateEvent({
          'type': 'install_cancelled',
          'sessionId': h.service.state.activeInstallSessionId,
          'attemptId': h.service.state.activeInstallAttemptId,
          'message': 'User dismissed installer',
        });
        expect(h.service.state.stage, UpdateStage.cancelled);
        expect(h.service.state.errorCode, 'install_cancelled');
        expect(await bankRepo.computeAccountBalanceMinor(accId), 250000);
        expect(apkFile.existsSync(), isTrue);

        // Retry succeeds
        final retryLaunch = await h.service.prepareAndInstallUpdate();
        expect(retryLaunch, isTrue);
        expect(h.bridge.installApkCalls, 2);
        expect(h.service.state.stage, UpdateStage.installing);
      },
    );

    test(
      'install_failed moves state to error, posts notification, and allows retry',
      () async {
        final h = await _createHarness();
        addTearDown(h.dispose);

        final apkFile = File(
          p.join(h.downloadDir.path, 'whatmash-1.3.0+4.apk'),
        );
        await apkFile.writeAsBytes([5, 6, 7, 8]);
        final manifest = UpdateManifest.fromJson(
          await _createSignedManifest(keyPair: h.keyPair, apkFileSize: 4),
        );

        h.service.stateNotifier.value = LanUpdateState(
          stage: UpdateStage.readyToInstall,
          availableManifest: manifest,
          downloadedApkPath: apkFile.path,
        );

        expect(await h.service.prepareAndInstallUpdate(), isTrue);

        await h.service.handleUpdateEvent({
          'type': 'install_failed',
          'sessionId': h.service.state.activeInstallSessionId,
          'attemptId': h.service.state.activeInstallAttemptId,
          'status': 'STATUS_FAILURE_STORAGE',
          'message': 'Installer ran out of space',
        });
        expect(h.service.state.stage, UpdateStage.error);
        expect(h.service.state.errorCode, 'update_install_storage_failure');
        expect(
          h.service.state.diagnosticError?.nativeStatusName,
          'STATUS_FAILURE_STORAGE',
        );
        expect(h.service.state.diagnosticError?.nativeStatusCode, 6);
        expect(h.notifications.immediate, hasLength(1));
        expect(
          h.notifications.immediate.single.body,
          contains('Installer ran out of space'),
        );

        // Retry succeeds
        expect(await h.service.prepareAndInstallUpdate(), isTrue);
        expect(h.bridge.installApkCalls, 2);
        expect(h.service.state.stage, UpdateStage.installing);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 7. Zero Data Loss, Encrypted Pre-Update Backup & Migration Integrity
  // ---------------------------------------------------------------------------
  group('Zero data loss & pre-update encrypted backup', () {
    test(
      'preserves every entity type and exact TRY/USD balances across backup, install, and integrity check',
      () async {
        final h = await _createHarness(useDiskDb: true);
        addTearDown(h.dispose);

        final bankRepo = BankAccountRepository(h.db);
        final catRepo = CategoryRepository(h.db);
        final txRepo = TransactionRepository(h.db);
        final debtRepo = DebtRepository(h.db);
        final recurringRepo = RecurringRepository(h.db);
        final subRepo = SubscriptionRepository(h.db);

        // Bank & accounts with opening balances (TRY & USD)
        final bankId = await bankRepo.createBank(name: 'Ziraat Bankası');
        final tryAccId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'Ana TL Hesabı',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 1000000, // 10,000.00 TRY
        );
        final usdAccId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'Dolar Hesabı',
          currency: CurrencyCode.usd,
          openingBalanceMinor: 50000, // 500.00 USD
        );

        // Custom category
        final customCatId = await catRepo.createCategory(
          nameAr: 'اختبار خاص',
          nameTr: 'Özel Test',
          kind: 'expense',
          monthlyBudgetMinor: 150000,
          budgetCurrency: CurrencyCode.tryCurrency,
        );

        // Transactions (income & expense)
        await txRepo.addIncome(
          accountId: tryAccId,
          amountMinor: 500000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 1, 9, 0),
          description: 'Monthly salary',
        );
        await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 120000,
          currency: CurrencyCode.tryCurrency,
          categoryId: customCatId,
          date: DateTime(2026, 12, 2, 14, 0),
          description: 'Custom category expense',
        );
        await txRepo.addIncome(
          accountId: usdAccId,
          amountMinor: 25000,
          currency: CurrencyCode.usd,
          date: DateTime(2026, 12, 3, 11, 0),
          description: 'Freelance USD',
        );

        // Cross-currency transfer (TRY -> USD)
        await txRepo.addTransfer(
          sourceAccountId: tryAccId,
          destinationAccountId: usdAccId,
          sourceAmountMinor: 175000,
          destinationAmountMinor: 5000,
          exchangeRate: 35.0,
          date: DateTime(2026, 12, 4, 10, 0),
          description: 'FX conversion',
        );

        // Debt, installment & debt payment
        final debtId = await debtRepo.createDebt(
          counterparty: 'Mehmet Yılmaz',
          principalMinor: 300000,
          currency: CurrencyCode.tryCurrency,
          direction: 'owed_by_me',
          createdDate: DateTime(2026, 11, 1),
          linkedAccountId: tryAccId,
          installmentCount: 3,
          firstInstallmentDate: DateTime(2026, 12, 1),
          intervalDays: 30,
        );
        final summaryBefore = await debtRepo.getDebtSummary(debtId);
        expect(summaryBefore!.installments, hasLength(3));
        await debtRepo.recordPayment(
          debtId: debtId,
          installmentId: summaryBefore.installments.first.id,
          accountId: tryAccId,
          amountMinor: 100000,
          paymentDate: DateTime(2026, 12, 5, 16, 0),
        );

        // Recurring income & expense rules + occurrence
        await recurringRepo.createIncomeRule(
          name: 'Kira Geliri',
          amountMinor: 80000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: tryAccId,
          startDate: DateTime(2026, 12, 10),
          recordingMode: 'confirmation',
        );
        await recurringRepo.createExpenseRule(
          name: 'İnternet Faturası',
          amountMinor: 45000,
          currency: CurrencyCode.tryCurrency,
          frequency: 'monthly',
          accountId: tryAccId,
          categoryId: customCatId,
          startDate: DateTime(2026, 12, 10),
          recordingMode: 'confirmation',
        );
        await recurringRepo.processDueOccurrences(now: DateTime(2026, 12, 15));

        // Subscription & billing period
        await subRepo.createSubscription(
          name: 'Cloud Backup',
          amountMinor: 1000,
          currency: CurrencyCode.usd,
          billingFrequency: 'monthly',
          startDate: DateTime(2026, 12, 1),
          accountId: usdAccId,
          categoryId: customCatId,
          recordingMode: 'confirmation',
        );
        await subRepo.processDueBillingPeriods(now: DateTime(2026, 12, 15));

        // App setting
        await h.db
            .into(h.db.appSettings)
            .insertOnConflictUpdate(
              AppSettingsCompanion.insert(
                key: 'qa_custom_setting',
                value: 'keep_me_intact',
                updatedAt: Value(DateTime(2026, 12, 15)),
              ),
            );

        // Snapshot counts and exact TRY/USD balances
        final tryBalanceBefore = await bankRepo.computeAccountBalanceMinor(
          tryAccId,
        );
        final usdBalanceBefore = await bankRepo.computeAccountBalanceMinor(
          usdAccId,
        );
        final banksBefore = (await h.db.select(h.db.banks).get()).length;
        final accountsBefore = (await h.db.select(h.db.accounts).get()).length;
        final catsBefore = (await h.db.select(h.db.categories).get()).length;
        final txBefore = (await h.db.select(h.db.transactions).get()).length;
        final transfersBefore =
            (await h.db.select(h.db.transfers).get()).length;
        final debtsBefore = (await h.db.select(h.db.debts).get()).length;
        final instBefore =
            (await h.db.select(h.db.debtInstallments).get()).length;
        final debtPayBefore =
            (await h.db.select(h.db.debtPayments).get()).length;
        final recIncBefore =
            (await h.db.select(h.db.recurringIncomeRules).get()).length;
        final recExpBefore =
            (await h.db.select(h.db.recurringExpenseRules).get()).length;
        final recOccBefore =
            (await h.db.select(h.db.recurringOccurrences).get()).length;
        final subsBefore = (await h.db.select(h.db.subscriptions).get()).length;
        final subPeriodsBefore =
            (await h.db.select(h.db.subscriptionBillingPeriods).get()).length;

        expect(banksBefore, 1);
        expect(accountsBefore, 2);
        expect(transfersBefore, 1);
        expect(debtsBefore, 1);
        expect(instBefore, 3);
        expect(debtPayBefore, 1);
        expect(recIncBefore, 1);
        expect(recExpBefore, 1);
        expect(recOccBefore, greaterThanOrEqualTo(2));
        expect(subsBefore, 1);
        expect(subPeriodsBefore, greaterThanOrEqualTo(1));

        // Stage dummy verified APK
        final apkFile = File(
          p.join(h.downloadDir.path, 'whatmash-1.3.0+4.apk'),
        );
        await apkFile.writeAsBytes([10, 20, 30, 40]);
        final manifest = UpdateManifest.fromJson(
          await _createSignedManifest(
            keyPair: h.keyPair,
            versionCode: 4,
            versionName: '1.3.0',
            apkFileSize: 4,
          ),
        );
        h.service.stateNotifier.value = LanUpdateState(
          stage: UpdateStage.readyToInstall,
          availableManifest: manifest,
          downloadedApkPath: apkFile.path,
        );

        // Prepare & install update
        final launched = await h.service.prepareAndInstallUpdate();
        expect(launched, isTrue);
        expect(h.bridge.installApkCalls, 1);
        expect(h.bridge.lastInstalledApkPath, apkFile.path);

        // Verify AES-256-GCM encrypted backup file written
        final backupFiles = h.backupDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.whatmash.enc'))
            .toList();
        expect(backupFiles, hasLength(1));
        final envelope =
            jsonDecode(await backupFiles.single.readAsString())
                as Map<String, dynamic>;
        expect(envelope['format'], BackupService.encryptedFormat);
        expect(envelope['kdf'], 'PBKDF2-HMAC-SHA256');
        expect(envelope['ciphertextB64'], isNotEmpty);
        expect(envelope['nonceB64'], isNotEmpty);
        expect(envelope['macB64'], isNotEmpty);

        // Verify pending_update_version_code flag set
        final pendingBefore =
            await (h.db.select(h.db.appSettings)
                  ..where((s) => s.key.equals('pending_update_version_code')))
                .getSingleOrNull();
        expect(pendingBefore?.value, '4');

        // Post-update database integrity check
        final healthy = await h.service.verifyPostUpdateDatabaseIntegrity();
        expect(healthy, isTrue);

        // Pending flag cleared
        final pendingAfter =
            await (h.db.select(h.db.appSettings)
                  ..where((s) => s.key.equals('pending_update_version_code')))
                .getSingleOrNull();
        expect(pendingAfter, isNull);

        // Exact zero data loss verification across all tables & balances
        expect((await h.db.select(h.db.banks).get()).length, banksBefore);
        expect((await h.db.select(h.db.accounts).get()).length, accountsBefore);
        expect((await h.db.select(h.db.categories).get()).length, catsBefore);
        expect((await h.db.select(h.db.transactions).get()).length, txBefore);
        expect(
          (await h.db.select(h.db.transfers).get()).length,
          transfersBefore,
        );
        expect((await h.db.select(h.db.debts).get()).length, debtsBefore);
        expect(
          (await h.db.select(h.db.debtInstallments).get()).length,
          instBefore,
        );
        expect(
          (await h.db.select(h.db.debtPayments).get()).length,
          debtPayBefore,
        );
        expect(
          (await h.db.select(h.db.recurringIncomeRules).get()).length,
          recIncBefore,
        );
        expect(
          (await h.db.select(h.db.recurringExpenseRules).get()).length,
          recExpBefore,
        );
        expect(
          (await h.db.select(h.db.recurringOccurrences).get()).length,
          recOccBefore,
        );
        expect(
          (await h.db.select(h.db.subscriptions).get()).length,
          subsBefore,
        );
        expect(
          (await h.db.select(h.db.subscriptionBillingPeriods).get()).length,
          subPeriodsBefore,
        );

        final customSetting = await (h.db.select(
          h.db.appSettings,
        )..where((s) => s.key.equals('qa_custom_setting'))).getSingleOrNull();
        expect(customSetting?.value, 'keep_me_intact');

        final tryBalanceAfter = await bankRepo.computeAccountBalanceMinor(
          tryAccId,
        );
        final usdBalanceAfter = await bankRepo.computeAccountBalanceMinor(
          usdAccId,
        );
        expect(tryBalanceAfter, tryBalanceBefore);
        expect(usdBalanceAfter, usdBalanceBefore);
        // 1000000 + 500000 - 120000 - 175000 - 100000 = 1105000
        expect(tryBalanceAfter, 1105000);
        // 50000 + 25000 + 5000 = 80000
        expect(usdBalanceAfter, 80000);
      },
    );

    test(
      'v1 -> v2 schema migration passes post-update integrity verification',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('whatmash_mig_');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final dbFile = File(p.join(tempDir.path, 'legacy_v1.db'));
        final epoch =
            DateTime(2026, 2, 1, 10, 0).millisecondsSinceEpoch ~/ 1000;
        final rawExecutor = NativeDatabase(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('''
            CREATE TABLE banks (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL DEFAULT 'bank', color_hex TEXT NOT NULL DEFAULT '#0F766E', icon_name TEXT NOT NULL DEFAULT 'account_balance', notes TEXT, is_active INTEGER NOT NULL DEFAULT 1, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE accounts (id INTEGER PRIMARY KEY AUTOINCREMENT, bank_id INTEGER NOT NULL REFERENCES banks(id), name TEXT NOT NULL, account_type TEXT NOT NULL DEFAULT 'current', currency TEXT NOT NULL, opening_balance_minor INTEGER NOT NULL DEFAULT 0, description TEXT, is_active INTEGER NOT NULL DEFAULT 1, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE categories (id INTEGER PRIMARY KEY AUTOINCREMENT, name_ar TEXT NOT NULL, name_tr TEXT NOT NULL, custom_name TEXT, kind TEXT NOT NULL DEFAULT 'expense', icon_name TEXT NOT NULL DEFAULT 'category', color_hex TEXT NOT NULL DEFAULT '#0F766E', description TEXT, monthly_budget_minor INTEGER, budget_currency TEXT NOT NULL DEFAULT 'TRY', sort_order INTEGER NOT NULL DEFAULT 0, is_archived INTEGER NOT NULL DEFAULT 0, is_system INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE transactions (id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL, account_id INTEGER NOT NULL REFERENCES accounts(id), category_id INTEGER REFERENCES categories(id), amount_minor INTEGER NOT NULL, currency TEXT NOT NULL, description TEXT NOT NULL DEFAULT '', date INTEGER NOT NULL, notes TEXT, reference TEXT, source TEXT NOT NULL DEFAULT 'manual', dedupe_key TEXT UNIQUE, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE transfers (id INTEGER PRIMARY KEY AUTOINCREMENT, source_account_id INTEGER NOT NULL REFERENCES accounts(id), destination_account_id INTEGER NOT NULL REFERENCES accounts(id), source_amount_minor INTEGER NOT NULL, source_currency TEXT NOT NULL, destination_amount_minor INTEGER NOT NULL, destination_currency TEXT NOT NULL, exchange_rate REAL, description TEXT NOT NULL DEFAULT '', date INTEGER NOT NULL, notes TEXT, reference TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE debts (id INTEGER PRIMARY KEY AUTOINCREMENT, counterparty TEXT NOT NULL, principal_minor INTEGER NOT NULL, currency TEXT NOT NULL, direction TEXT NOT NULL, created_date INTEGER NOT NULL, due_date INTEGER, description TEXT NOT NULL DEFAULT '', linked_account_id INTEGER REFERENCES accounts(id), status TEXT NOT NULL DEFAULT 'active', notes TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE debt_installments (id INTEGER PRIMARY KEY AUTOINCREMENT, debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE, installment_number INTEGER NOT NULL, amount_minor INTEGER NOT NULL, paid_minor INTEGER NOT NULL DEFAULT 0, due_date INTEGER NOT NULL, status TEXT NOT NULL DEFAULT 'pending', paid_at INTEGER, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE debt_payments (id INTEGER PRIMARY KEY AUTOINCREMENT, debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE, installment_id INTEGER REFERENCES debt_installments(id), account_id INTEGER REFERENCES accounts(id), amount_minor INTEGER NOT NULL, currency TEXT NOT NULL, payment_date INTEGER NOT NULL, payment_kind TEXT NOT NULL DEFAULT 'cash_payment', cash_transaction_id INTEGER REFERENCES transactions(id), idempotency_key TEXT UNIQUE, notes TEXT, created_at INTEGER NOT NULL);
            CREATE TABLE notification_rules (id INTEGER PRIMARY KEY AUTOINCREMENT, rule_type TEXT NOT NULL, title TEXT NOT NULL, hour INTEGER NOT NULL DEFAULT 21, minute INTEGER NOT NULL DEFAULT 0, day_of_month INTEGER, days_before_due INTEGER, is_enabled INTEGER NOT NULL DEFAULT 1, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE monitored_bank_senders (id INTEGER PRIMARY KEY AUTOINCREMENT, source_type TEXT NOT NULL, sender_name TEXT NOT NULL, sender_identifier TEXT NOT NULL, bank_id INTEGER REFERENCES banks(id), account_id INTEGER REFERENCES accounts(id), is_enabled INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE pending_bank_suggestions (id INTEGER PRIMARY KEY AUTOINCREMENT, source_type TEXT NOT NULL, sender_identifier TEXT NOT NULL, sender_rule_id INTEGER REFERENCES monitored_bank_senders(id), bank_id INTEGER REFERENCES banks(id), account_id INTEGER REFERENCES accounts(id), suggested_direction TEXT NOT NULL DEFAULT 'unknown', amount_minor INTEGER, currency TEXT, snippet TEXT NOT NULL, content_hash TEXT NOT NULL UNIQUE, received_at INTEGER NOT NULL, status TEXT NOT NULL DEFAULT 'pending', resolved_transaction_id INTEGER REFERENCES transactions(id), created_at INTEGER NOT NULL);
            CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE database_migrations (version INTEGER PRIMARY KEY, description TEXT NOT NULL, applied_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)));
          ''');
            rawDb.execute(
              "INSERT INTO banks (id, name, created_at, updated_at) VALUES (1, 'LegacyBank', $epoch, $epoch);",
            );
            rawDb.execute(
              "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, created_at, updated_at) VALUES (1, 1, 'Legacy TRY', 'TRY', 420000, $epoch, $epoch);",
            );
            rawDb.execute(
              "INSERT INTO database_migrations (version, description, applied_at) VALUES (1, 'Initial v1', $epoch);",
            );
            rawDb.execute(
              "INSERT INTO app_settings (key, value, updated_at) VALUES ('pending_update_version_code', '3', $epoch);",
            );
            rawDb.execute('PRAGMA user_version = 1;');
          },
        );
        await rawExecutor.ensureOpen(const _V1QueryExecutorUser());
        await rawExecutor.close();

        final migratedDb = AppDatabase.forTesting(
          DatabaseConnection(
            NativeDatabase(dbFile),
            closeStreamsSynchronously: true,
          ),
        );
        final bridge = _FakeNativeBridge();
        final notifAdapter = _FakeNotificationAdapter();
        SharedPreferences.setMockInitialValues(<String, Object>{
          'lan_update_trusted_signing_cert_sha256': 'a' * 64,
        });
        final prefs = await SharedPreferences.getInstance();
        final service = LanUpdateService(
          db: migratedDb,
          nativeBridge: bridge,
          backupService: BackupService(migratedDb),
          notificationService: NotificationService(
            migratedDb,
            nativeBridge: bridge,
            adapter: notifAdapter,
          ),
          prefs: prefs,
        );

        addTearDown(() async {
          service.dispose();
          await bridge.dispose();
          await migratedDb.close();
        });

        final healthy = await service.verifyPostUpdateDatabaseIntegrity();
        expect(
          healthy,
          isTrue,
          reason: '${service.state.errorCode}: ${service.state.errorMessage}',
        );

        final bankRepo = BankAccountRepository(migratedDb);
        expect(await bankRepo.computeAccountBalanceMinor(1), 420000);

        final migrations = await migratedDb
            .select(migratedDb.databaseMigrations)
            .get();
        expect(migrations.map((m) => m.version).toSet(), containsAll([1, 2]));
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 8. Live End-to-End Node.js Server Integration Test
  // ---------------------------------------------------------------------------
  group('Live Node.js LAN update server integration', () {
    test(
      'fetches manifest & downloads APK over pinned TLS HTTPS, verifies Node Ed25519 signature, rejects wrong pin, 405 POST, and 404 traversal',
      () async {
        final workDir = await Directory.systemTemp.createTemp(
          'whatmash_live_node_',
        );
        final keysDir = Directory(p.join(workDir.path, 'keys'));
        final distDir = Directory(p.join(workDir.path, 'dist'));
        final downloadDir = Directory(p.join(workDir.path, 'downloads'));
        final backupDir = Directory(p.join(workDir.path, 'backups'));
        await keysDir.create(recursive: true);
        await distDir.create(recursive: true);
        await downloadDir.create(recursive: true);
        await backupDir.create(recursive: true);

        Process? serverProc;
        _FakeNativeBridge? bridge;
        AppDatabase? db;
        LanUpdateService? service;
        LanUpdateService? wrongPinService;

        try {
          // Generate fresh temporary Ed25519 keypair via Node.js
          final keyGenResult = await Process.run('node', [
            '-e',
            '''
            const crypto = require('node:crypto');
            const fs = require('node:fs');
            const path = require('node:path');
            const dir = process.argv[1];
            const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
            const privPem = privateKey.export({ type: 'pkcs8', format: 'pem' });
            const spkiDer = publicKey.export({ type: 'spki', format: 'der' });
            const rawPubB64 = spkiDer.subarray(spkiDer.length - 32).toString('base64');
            fs.writeFileSync(path.join(dir, 'ed25519-private.pem'), privPem, { mode: 0o600 });
            fs.writeFileSync(path.join(dir, 'ed25519-public.b64'), rawPubB64 + '\\n');
          ''',
            keysDir.path,
          ]);
          expect(keyGenResult.exitCode, 0, reason: '${keyGenResult.stderr}');

          final pubKeyB64 = (await File(
            p.join(keysDir.path, 'ed25519-public.b64'),
          ).readAsString()).trim();

          // Generate fresh self-signed TLS cert with SAN IP:127.0.0.1 via openssl
          final tlsKeyPath = p.join(keysDir.path, 'lan-server-key.pem');
          final tlsCertPath = p.join(keysDir.path, 'lan-server-cert.pem');
          final tlsPinPath = p.join(keysDir.path, 'lan-server-cert.sha256');
          final opensslRes = await Process.run('openssl', [
            'req',
            '-x509',
            '-newkey',
            'rsa:2048',
            '-nodes',
            '-keyout',
            tlsKeyPath,
            '-out',
            tlsCertPath,
            '-days',
            '1',
            '-subj',
            '/CN=127.0.0.1',
            '-addext',
            'subjectAltName=IP:127.0.0.1',
          ]);
          expect(opensslRes.exitCode, 0, reason: '${opensslRes.stderr}');

          final derRes = await Process.run('openssl', [
            'x509',
            '-in',
            tlsCertPath,
            '-outform',
            'DER',
          ], stdoutEncoding: null);
          expect(derRes.exitCode, 0, reason: '${derRes.stderr}');
          final certPin = crypto.sha256
              .convert(derRes.stdout as List<int>)
              .toString()
              .toLowerCase();
          await File(tlsPinPath).writeAsString('$certPin\n');

          // Create dummy APK & sign manifest with real sign-manifest.mjs
          final dummyApkBytes = List<int>.generate(
            8192,
            (i) => (i * 17 + 3) & 0xff,
          );
          final expectedApkSha256 = crypto.sha256
              .convert(dummyApkBytes)
              .toString();
          final dummyApkFile = File(p.join(workDir.path, 'dummy-release.apk'));
          await dummyApkFile.writeAsBytes(dummyApkBytes);

          final signRes = await Process.run('node', [
            'scripts/lan-update-server/sign-manifest.mjs',
            '--apk',
            dummyApkFile.path,
            '--package-id',
            UpdatePublicKey.expectedPackageId,
            '--version-name',
            '1.3.0',
            '--version-code',
            '4',
            '--channel',
            'lan_dev',
            '--min-compat-code',
            '1',
            '--db-schema-version',
            '2',
            '--changelog',
            'Live Node.js E2E integration build',
            '--out-dir',
            distDir.path,
            '--keys-dir',
            keysDir.path,
          ]);
          expect(signRes.exitCode, 0, reason: '${signRes.stderr}');

          final freePort = await _findFreePort();
          serverProc = await Process.start('node', [
            'scripts/lan-update-server/server.mjs',
            '--host',
            '127.0.0.1',
            '--port',
            '$freePort',
            '--no-mdns',
            '--dist-dir',
            distDir.path,
            '--keys-dir',
            keysDir.path,
          ]);

          final readyCompleter = Completer<void>();
          final stderrBuf = StringBuffer();
          serverProc.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .listen((line) {
                if (line.contains('listening on') &&
                    !readyCompleter.isCompleted) {
                  readyCompleter.complete();
                }
              });
          serverProc.stderr.transform(utf8.decoder).listen(stderrBuf.write);

          await readyCompleter.future.timeout(
            const Duration(seconds: 10),
            onTimeout: () => throw TimeoutException(
              'Node server did not start in time. stderr: $stderrBuf',
            ),
          );

          SharedPreferences.setMockInitialValues(<String, Object>{
            'lan_update_trusted_signing_cert_sha256': 'a' * 64,
          });
          final prefs = await SharedPreferences.getInstance();
          db = AppDatabase.forTesting(
            DatabaseConnection(
              NativeDatabase.memory(),
              closeStreamsSynchronously: true,
            ),
          );
          bridge = _FakeNativeBridge();
          final notifAdapter = _FakeNotificationAdapter();
          service = LanUpdateService(
            db: db,
            nativeBridge: bridge,
            backupService: BackupService(db),
            notificationService: NotificationService(
              db,
              nativeBridge: bridge,
              adapter: notifAdapter,
            ),
            prefs: prefs,
            manifestVerifier: ManifestVerifier(publicKeyBase64: pubKeyB64),
            downloadDirOverride: downloadDir,
            preUpdateBackupDirOverride: backupDir,
            allowLoopbackForTesting: true,
          );

          // 1) Wrong TLS certificate pin MUST be rejected over real TLS
          wrongPinService = LanUpdateService(
            db: db,
            nativeBridge: bridge,
            backupService: BackupService(db),
            notificationService: NotificationService(
              db,
              nativeBridge: bridge,
              adapter: notifAdapter,
            ),
            prefs: prefs,
            manifestVerifier: ManifestVerifier(publicKeyBase64: pubKeyB64),
            downloadDirOverride: downloadDir,
            preUpdateBackupDirOverride: backupDir,
            allowLoopbackForTesting: true,
          );
          await wrongPinService.saveSettings(
            LanUpdateSettings(
              channel: UpdateChannel.lanDev,
              manualHost: '127.0.0.1',
              manualPort: freePort,
              manualUseHttp: false,
              manualCertPinSha256: '0' * 64,
            ),
          );
          final wrongPinManifest = await wrongPinService.checkForUpdate(
            isManual: true,
          );
          expect(wrongPinManifest, isNull);
          expect(wrongPinService.state.stage, UpdateStage.error);
          expect(wrongPinService.state.errorCode, 'tls_pin_failed');

          // 2) Correct TLS pin succeeds on a fresh service instance (NOTE: reusing
          //    the same instance after saveSettings() currently fails because
          //    LanUpdateService.saveSettings() does not clear stale discoveredServer).
          await service.saveSettings(
            LanUpdateSettings(
              channel: UpdateChannel.lanDev,
              manualHost: '127.0.0.1',
              manualPort: freePort,
              manualUseHttp: false,
              manualCertPinSha256: certPin,
            ),
          );
          final manifest = await service.checkForUpdate(isManual: true);
          expect(
            manifest,
            isNotNull,
            reason:
                'error=${service.state.errorCode} ${service.state.errorMessage}',
          );
          expect(manifest!.versionName, '1.3.0');
          expect(manifest.versionCode, 4);
          expect(manifest.sha256, expectedApkSha256);
          expect(manifest.apkFileSize, dummyApkBytes.length);

          final downloadedPath = await service.downloadAndVerifyUpdate(
            manifest,
          );
          expect(
            downloadedPath,
            isNotNull,
            reason:
                'error=${service.state.errorCode} ${service.state.errorMessage}',
          );
          final downloadedBytes = await File(downloadedPath!).readAsBytes();
          expect(downloadedBytes.length, dummyApkBytes.length);
          expect(
            crypto.sha256.convert(downloadedBytes).toString(),
            expectedApkSha256,
          );
          expect(service.state.stage, UpdateStage.readyToInstall);

          // 3) POST /status returns 405 Method Not Allowed
          final postClient = HttpClient()
            ..badCertificateCallback = (_, _, _) => true;
          try {
            final postReq = await postClient.postUrl(
              Uri.parse('https://127.0.0.1:$freePort/status'),
            );
            final postRes = await postReq.close();
            expect(postRes.statusCode, HttpStatus.methodNotAllowed);
            await postRes.drain<void>();
          } finally {
            postClient.close(force: true);
          }

          // 4) Raw path traversal /channels/lan_dev/../keys/ed25519-private.pem returns 404
          final rawSocket = await SecureSocket.connect(
            '127.0.0.1',
            freePort,
            onBadCertificate: (_) => true,
          );
          try {
            rawSocket.write(
              'GET /channels/lan_dev/../keys/ed25519-private.pem HTTP/1.1\r\n'
              'Host: 127.0.0.1:$freePort\r\n'
              'Connection: close\r\n\r\n',
            );
            await rawSocket.flush();
            final rawResponse = await rawSocket
                .cast<List<int>>()
                .transform(utf8.decoder)
                .join();
            final statusLine = rawResponse.split('\r\n').first;
            expect(statusLine, startsWith('HTTP/1.1 404'));
            expect(rawResponse, isNot(contains('PRIVATE KEY')));
          } finally {
            await rawSocket.close();
          }
        } finally {
          serverProc?.kill(ProcessSignal.sigterm);
          if (serverProc != null) {
            await serverProc.exitCode.timeout(
              const Duration(seconds: 5),
              onTimeout: () {
                serverProc!.kill(ProcessSignal.sigkill);
                return -9;
              },
            );
          }
          wrongPinService?.dispose();
          service?.dispose();
          await bridge?.dispose();
          await db?.close();
          if (await workDir.exists()) {
            await workDir.delete(recursive: true);
          }
        }
      },
    );
  });
}

class _V1QueryExecutorUser implements QueryExecutorUser {
  const _V1QueryExecutorUser();

  @override
  int get schemaVersion => 1;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}
