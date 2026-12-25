import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/errors/diagnostic_error.dart';
import '../core/updates/manifest_verifier.dart';
import '../core/updates/update_models.dart';
import '../core/updates/update_public_key.dart';
import '../data/database/app_database.dart';
import 'backup_service.dart';
import 'native_bridge_service.dart';
import 'notification_service.dart';

typedef UpdateHttpClientFactory =
    HttpClient Function({String? pinnedCertSha256});

class _UpdateFlowException implements Exception {
  const _UpdateFlowException(
    this.code,
    this.message, {
    this.isCancelled = false,
  });

  final String code;
  final String message;
  final bool isCancelled;

  @override
  String toString() => message;
}

class LanUpdateService {
  LanUpdateService({
    required this._db,
    required this._nativeBridge,
    required this._backupService,
    required this._notificationService,
    this._prefs,
    ManifestVerifier? manifestVerifier,
    this._httpClientFactory,
    this._downloadDirOverride,
    this._preUpdateBackupDirOverride,
    this._allowLoopbackForTesting = false,
    this._isArabicProvider,
    this._installTimeout = const Duration(minutes: 3),
    String? trustedSigningCertFallback = kDefaultReleaseSigningCertSha256,
  }) : _manifestVerifier = manifestVerifier ?? ManifestVerifier(),
       _trustedSigningCertFallback = normalizeSha256(
         trustedSigningCertFallback,
       );

  final AppDatabase _db;
  final NativeBridgeService _nativeBridge;
  final BackupService _backupService;
  final NotificationService _notificationService;
  SharedPreferences? _prefs;
  final ManifestVerifier _manifestVerifier;
  final UpdateHttpClientFactory? _httpClientFactory;
  final Directory? _downloadDirOverride;
  final Directory? _preUpdateBackupDirOverride;
  final bool _allowLoopbackForTesting;
  final bool Function()? _isArabicProvider;
  final Duration _installTimeout;
  final String? _trustedSigningCertFallback;

  static const String _prefChannel = 'lan_update_channel';
  static const String _prefAutoCheckOnOpen = 'lan_update_auto_check_on_open';
  static const String _prefAutoDownloadOnWifi =
      'lan_update_auto_download_on_wifi';
  static const String _prefManualHost = 'lan_update_manual_host';
  static const String _prefManualPort = 'lan_update_manual_port';
  static const String _prefManualUseHttp = 'lan_update_manual_use_http';
  static const String _prefManualCertPin = 'lan_update_manual_cert_pin_sha256';
  static const String _prefLastCheckedAt = 'lan_update_last_checked_at';
  static const String _prefLastInstalledAt = 'lan_update_last_installed_at';
  static const String _prefHighestVerifiedVersionCode =
      'lan_update_highest_verified_version_code';
  static const String _prefHighestInstalledVersionCode =
      'lan_update_highest_installed_version_code';
  static const String _prefPendingVersionCode =
      'lan_update_pending_version_code';
  static const String _prefPendingInstallAttemptId =
      'lan_update_pending_install_attempt_id';
  static const String _prefPendingInstallSessionId =
      'lan_update_pending_install_session_id';
  static const String _prefTrustedSigningCertSha256 =
      'lan_update_trusted_signing_cert_sha256';
  static const String _prefLastVerifiedApkSha256 =
      'lan_update_last_verified_apk_sha256';
  static const String _prefPreUpdateBackupKey =
      'lan_update_pre_update_backup_key';
  static const String _settingPendingUpdateVersionCode =
      'pending_update_version_code';

  static const int _maxManifestBytes = 256 * 1024;
  static const int _storageHeadroomBytes = 25 * 1024 * 1024;
  static const int _maxPreUpdateBackupsToKeep = 3;

  final ValueNotifier<LanUpdateState> stateNotifier =
      ValueNotifier<LanUpdateState>(const LanUpdateState());

  LanUpdateState get state => stateNotifier.value;

  bool _isChecking = false;
  bool _isDownloading = false;
  bool _isPreparingInstall = false;
  bool _downloadCancelled = false;
  String? _downloadCancelReason;
  String? _activeDownloadWifiFingerprint;
  String? _lastWifiFingerprint;
  HttpClient? _activeHttpClient;
  Timer? _installTimeoutTimer;
  bool _disposed = false;

  void _emit(LanUpdateState next) {
    if (_disposed) return;
    stateNotifier.value = next;
  }

  void _cancelInstallTimeoutTimer() {
    _installTimeoutTimer?.cancel();
    _installTimeoutTimer = null;
  }

  void _startInstallTimeoutTimer({
    int? sessionId,
    String? attemptId,
    int? targetVersionCode,
    String? targetVersionName,
  }) {
    _cancelInstallTimeoutTimer();
    _installTimeoutTimer = Timer(_installTimeout, () {
      if (_disposed) return;
      if (state.stage != UpdateStage.installing) return;
      if (attemptId != null &&
          state.activeInstallAttemptId != null &&
          state.activeInstallAttemptId != attemptId) {
        return;
      }
      if (sessionId != null &&
          state.activeInstallSessionId != null &&
          state.activeInstallSessionId != sessionId) {
        return;
      }

      final diagnostic = AppDiagnosticError.create(
        stateCode: 'installTimeout',
        errorCode: WhatMashErrorCodes.updateInstallTimeout,
        domain: ErrorDomain.update,
        phase: 'install_watchdog_timeout',
        retryable: true,
        severity: ErrorSeverity.recoverable,
        technicalCause:
            'Android PackageInstaller did not report a terminal result '
            'within ${_installTimeout.inSeconds}s.',
        contextDetails: {
          if (sessionId != null || state.activeInstallSessionId != null)
            'sessionId': (sessionId ?? state.activeInstallSessionId).toString(),
          if (attemptId != null || state.activeInstallAttemptId != null)
            'attemptId': (attemptId ?? state.activeInstallAttemptId)!,
          if (targetVersionCode != null)
            'targetVersionCode': targetVersionCode.toString(),
          if (targetVersionName != null && targetVersionName.trim().isNotEmpty)
            'targetVersionName': targetVersionName.trim(),
        },
      );
      unawaited(
        saveSettings(state.settings.copyWith(clearPendingInstallSession: true)),
      );
      _emit(
        state.copyWith(
          stage: UpdateStage.error,
          errorCode: diagnostic.errorCode,
          errorMessage: diagnostic.technicalCause,
          diagnosticError: diagnostic,
          clearActiveInstallSession: true,
        ),
      );
      _notificationService.showUpdateFailedNotification(
        isArabic: _isArabic(),
        reason: diagnostic.technicalCause,
      );
    });
  }

  String _generateInstallAttemptId() {
    final ts = DateTime.now().toUtc().millisecondsSinceEpoch;
    final rand = Random.secure().nextInt(0x7FFFFFFF).toRadixString(16);
    return 'wm-upd-$ts-$rand';
  }

  AppDiagnosticError _buildUpdateDiagnostic({
    required String code,
    required String message,
    required String phase,
    String stateCode = 'error',
    Map<String, String> extraContext = const {},
  }) {
    final normalized = code.trim();
    final ({String errorCode, ErrorSeverity severity, bool retryable})
    mapped = switch (normalized) {
      'wifi_required' => (
        errorCode: WhatMashErrorCodes.updateWifiRequired,
        severity: ErrorSeverity.warning,
        retryable: true,
      ),
      'server_not_found' || 'network_error' => (
        errorCode: WhatMashErrorCodes.updateServerNotFound,
        severity: ErrorSeverity.recoverable,
        retryable: true,
      ),
      'tls_pin_failed' => (
        errorCode: WhatMashErrorCodes.updateTlsPinFailed,
        severity: ErrorSeverity.critical,
        retryable: false,
      ),
      'invalid_manifest' ||
      'manifest_too_large' ||
      'invalid_file_size' ||
      'invalid_sha256' ||
      'invalid_apk_filename' ||
      'invalid_apk_endpoint' ||
      'invalid_version_code' => (
        errorCode: WhatMashErrorCodes.updateManifestInvalid,
        severity: ErrorSeverity.recoverable,
        retryable: true,
      ),
      'invalid_signature' || 'unsupported_algorithm' => (
        errorCode: WhatMashErrorCodes.updateManifestSignatureInvalid,
        severity: ErrorSeverity.critical,
        retryable: false,
      ),
      'same_version' => (
        errorCode: WhatMashErrorCodes.updateVersionSame,
        severity: ErrorSeverity.info,
        retryable: false,
      ),
      'downgrade_rejected' => (
        errorCode: WhatMashErrorCodes.updateDowngradeRejected,
        severity: ErrorSeverity.critical,
        retryable: false,
      ),
      'replay_rejected' => (
        errorCode: WhatMashErrorCodes.updateReplayRejected,
        severity: ErrorSeverity.critical,
        retryable: false,
      ),
      'sha256_mismatch' || 'size_mismatch' || 'size_overflow' => (
        errorCode: WhatMashErrorCodes.updateDownloadHashMismatch,
        severity: ErrorSeverity.recoverable,
        retryable: true,
      ),
      'insufficient_storage' => (
        errorCode: WhatMashErrorCodes.updateInstallStorageFailure,
        severity: ErrorSeverity.recoverable,
        retryable: true,
      ),
      'signing_cert_mismatch' ||
      'SIGNATURE_MISMATCH' ||
      'SIGNATURE_MISSING' => (
        errorCode: WhatMashErrorCodes.updateSigningCertificateMismatch,
        severity: ErrorSeverity.critical,
        retryable: false,
      ),
      'wrong_package_id' ||
      'PACKAGE_MISMATCH' ||
      'OUTSIDE_SANDBOX' ||
      'INVALID_ARCHIVE' ||
      'FILE_MISSING' ||
      'version_mismatch' ||
      'apk_missing' ||
      'no_verified_apk' ||
      'corrupted_apk' ||
      'apk_verification_failed' => (
        errorCode: WhatMashErrorCodes.updateApkInvalid,
        severity: ErrorSeverity.critical,
        retryable:
            normalized == 'PACKAGE_MISMATCH' || normalized == 'OUTSIDE_SANDBOX'
            ? false
            : true,
      ),
      'install_version_mismatch' => (
        errorCode: WhatMashErrorCodes.updatePostInstallVersionMismatch,
        severity: ErrorSeverity.critical,
        retryable: true,
      ),
      'db_integrity_failed' || 'db_integrity_error' => (
        errorCode: WhatMashErrorCodes.updatePostInstallDatabaseIntegrityFailed,
        severity: ErrorSeverity.critical,
        retryable: false,
      ),
      'pre_update_backup_failed' => (
        errorCode: WhatMashErrorCodes.backupEncryptionFailed,
        severity: ErrorSeverity.critical,
        retryable: true,
      ),
      'wifi_changed' || 'cancelled' || 'install_cancelled' => (
        errorCode: WhatMashErrorCodes.updateInstallUserCancelled,
        severity: ErrorSeverity.warning,
        retryable: true,
      ),
      'missing_plugin' || 'install_launch_failed' => (
        errorCode: WhatMashErrorCodes.updateInstallFailed,
        severity: ErrorSeverity.recoverable,
        retryable: true,
      ),
      _ => (
        errorCode: normalized.startsWith('http_')
            ? WhatMashErrorCodes.updateServerNotFound
            : WhatMashErrorCodes.updateInstallFailed,
        severity: ErrorSeverity.recoverable,
        retryable: true,
      ),
    };

    final context = <String, String>{...extraContext};
    if (normalized.isNotEmpty && normalized != mapped.errorCode) {
      context['reasonCode'] = normalized;
    }

    return AppDiagnosticError.create(
      stateCode: stateCode,
      errorCode: mapped.errorCode,
      domain: ErrorDomain.update,
      phase: phase,
      retryable: mapped.retryable,
      severity: mapped.severity,
      technicalCause: message,
      contextDetails: context,
    );
  }

  static int? _parseNullableInt(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim());
    return null;
  }

  static int? _parseNativeStatusName(String? raw) {
    if (raw == null) return null;
    return switch (raw.trim().toUpperCase()) {
      'STATUS_PENDING_USER_ACTION' =>
        PackageInstallerStatusMapper.statusPendingUserAction,
      'STATUS_SUCCESS' => PackageInstallerStatusMapper.statusSuccess,
      'STATUS_FAILURE' => PackageInstallerStatusMapper.statusFailure,
      'STATUS_FAILURE_BLOCKED' =>
        PackageInstallerStatusMapper.statusFailureBlocked,
      'STATUS_FAILURE_ABORTED' =>
        PackageInstallerStatusMapper.statusFailureAborted,
      'STATUS_FAILURE_INVALID' =>
        PackageInstallerStatusMapper.statusFailureInvalid,
      'STATUS_FAILURE_CONFLICT' =>
        PackageInstallerStatusMapper.statusFailureConflict,
      'STATUS_FAILURE_STORAGE' =>
        PackageInstallerStatusMapper.statusFailureStorage,
      'STATUS_FAILURE_INCOMPATIBLE' =>
        PackageInstallerStatusMapper.statusFailureIncompatible,
      'STATUS_FAILURE_TIMEOUT' =>
        PackageInstallerStatusMapper.statusFailureTimeout,
      _ => null,
    };
  }

  bool _isStaleInstallEvent({
    required String eventType,
    int? sessionId,
    String? attemptId,
  }) {
    final activeAttemptId =
        state.activeInstallAttemptId ?? state.settings.pendingInstallAttemptId;
    final activeSessionId =
        state.activeInstallSessionId ?? state.settings.pendingInstallSessionId;

    // Fail closed unless both a correlation attemptId and sessionId are active
    // (in memory or persisted across a process restart) and match verbatim.
    if (activeAttemptId == null ||
        activeAttemptId.isEmpty ||
        activeSessionId == null ||
        activeSessionId < 0) {
      return true;
    }
    if (attemptId == null ||
        attemptId.isEmpty ||
        sessionId == null ||
        sessionId < 0) {
      return true;
    }
    return attemptId != activeAttemptId || sessionId != activeSessionId;
  }

  void dispose() {
    _disposed = true;
    _cancelInstallTimeoutTimer();
    _activeHttpClient?.close(force: true);
    _activeHttpClient = null;
    stateNotifier.dispose();
  }

  bool _isArabic() => _isArabicProvider?.call() ?? true;

  Future<SharedPreferences> _ensurePrefs() async {
    return _prefs ??= await SharedPreferences.getInstance();
  }

  HttpClient _createHttpClient({String? pinnedCertSha256}) {
    if (_httpClientFactory != null) {
      return _httpClientFactory(pinnedCertSha256: pinnedCertSha256);
    }
    return createPinnedHttpClient(
      pinnedCertSha256: pinnedCertSha256,
      allowLoopback: _allowLoopbackForTesting,
    );
  }

  /// Default TLS-pinned HTTP client factory. Rejects ANY untrusted certificate
  /// unless the server host is an allowed LAN IP AND the certificate's SHA-256
  /// DER fingerprint matches [pinnedCertSha256] using constant-time comparison.
  static HttpClient createPinnedHttpClient({
    String? pinnedCertSha256,
    bool allowLoopback = false,
  }) {
    final normalizedPin = normalizeSha256(pinnedCertSha256);
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    client.idleTimeout = const Duration(seconds: 10);
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) {
          if (!LanAddressValidator.isAllowedLanHost(
            host,
            allowLoopback: allowLoopback,
          )) {
            return false;
          }
          if (normalizedPin == null || normalizedPin.length != 64) {
            return false;
          }
          final certDigest = crypto.sha256
              .convert(cert.der)
              .toString()
              .toLowerCase();
          return _constantTimeEquals(certDigest, normalizedPin);
        };
    return client;
  }

  static final RegExp _sha256HexRegex = RegExp(r'^[0-9a-f]{64}$');

  static bool _isValidSha256Hex(String? value) {
    if (value == null) return false;
    return _sha256HexRegex.hasMatch(value);
  }

  static String? normalizeSha256(String? raw) {
    if (raw == null) return null;
    final clean = raw
        .replaceAll(':', '')
        .replaceAll(' ', '')
        .trim()
        .toLowerCase();
    if (clean.isEmpty) return null;
    return clean;
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  // ---------------------------------------------------------------------------
  // Settings & Initial Hydration
  // ---------------------------------------------------------------------------

  Future<LanUpdateSettings> loadSettings() async {
    final prefs = await _ensurePrefs();
    final channel = UpdateChannel.fromWire(prefs.getString(_prefChannel));
    final autoCheck = prefs.getBool(_prefAutoCheckOnOpen) ?? false;
    final autoDownload = prefs.getBool(_prefAutoDownloadOnWifi) ?? false;
    final manualHost = prefs.getString(_prefManualHost);
    final manualPort = prefs.getInt(_prefManualPort) ?? 8443;
    final manualUseHttp = prefs.getBool(_prefManualUseHttp) ?? false;
    final manualCertPin = prefs.getString(_prefManualCertPin);
    final lastCheckedStr = prefs.getString(_prefLastCheckedAt);
    final lastInstalledStr = prefs.getString(_prefLastInstalledAt);
    final highestCode = prefs.getInt(_prefHighestVerifiedVersionCode) ?? 0;
    final highestInstalledCode =
        prefs.getInt(_prefHighestInstalledVersionCode) ?? 0;
    final normalizedHighestInstalled = highestInstalledCode < 0
        ? 0
        : highestInstalledCode;
    final pendingVersionCode = prefs.getInt(_prefPendingVersionCode);
    final normalizedPendingVersionCode =
        (pendingVersionCode != null &&
            pendingVersionCode > 0 &&
            pendingVersionCode > normalizedHighestInstalled)
        ? pendingVersionCode
        : null;
    final rawPendingAttemptId = prefs.getString(_prefPendingInstallAttemptId);
    final normalizedPendingAttemptId =
        (normalizedPendingVersionCode != null &&
            rawPendingAttemptId != null &&
            rawPendingAttemptId.trim().isNotEmpty)
        ? rawPendingAttemptId.trim()
        : null;
    final rawPendingSessionId = prefs.getInt(_prefPendingInstallSessionId);
    final normalizedPendingSessionId =
        (normalizedPendingVersionCode != null &&
            rawPendingSessionId != null &&
            rawPendingSessionId >= 0)
        ? rawPendingSessionId
        : null;
    final rawTrustedCert = normalizeSha256(
      prefs.getString(_prefTrustedSigningCertSha256),
    );
    final normalizedTrustedCert = _isValidSha256Hex(rawTrustedCert)
        ? rawTrustedCert
        : null;
    final lastVerifiedApkSha256 = prefs.getString(_prefLastVerifiedApkSha256);

    final loaded = LanUpdateSettings(
      channel: channel,
      autoCheckOnOpen: autoCheck,
      autoDownloadOnWifi: autoDownload,
      manualHost: (manualHost != null && manualHost.trim().isNotEmpty)
          ? manualHost.trim()
          : null,
      manualPort: (manualPort > 0 && manualPort <= 65535) ? manualPort : 8443,
      manualUseHttp: manualUseHttp,
      manualCertPinSha256:
          (manualCertPin != null && manualCertPin.trim().isNotEmpty)
          ? manualCertPin.trim()
          : null,
      lastCheckedAt: lastCheckedStr != null
          ? DateTime.tryParse(lastCheckedStr)
          : null,
      lastInstalledAt: lastInstalledStr != null
          ? DateTime.tryParse(lastInstalledStr)
          : null,
      highestVerifiedVersionCode: highestCode < 0 ? 0 : highestCode,
      highestInstalledVersionCode: normalizedHighestInstalled,
      pendingVersionCode: normalizedPendingVersionCode,
      pendingInstallAttemptId: normalizedPendingAttemptId,
      pendingInstallSessionId: normalizedPendingSessionId,
      trustedSigningCertSha256: normalizedTrustedCert,
      lastVerifiedApkSha256:
          (lastVerifiedApkSha256 != null &&
              lastVerifiedApkSha256.trim().isNotEmpty)
          ? lastVerifiedApkSha256.trim()
          : null,
    );

    _emit(
      state.copyWith(
        settings: loaded,
        lastCheckedAt: loaded.lastCheckedAt,
        lastInstalledAt: loaded.lastInstalledAt,
      ),
    );
    return loaded;
  }

  Future<void> saveSettings(LanUpdateSettings settings) async {
    final prefs = await _ensurePrefs();
    await prefs.setString(_prefChannel, settings.channel.wireValue);
    await prefs.setBool(_prefAutoCheckOnOpen, settings.autoCheckOnOpen);
    await prefs.setBool(_prefAutoDownloadOnWifi, settings.autoDownloadOnWifi);

    if (settings.hasManualServer) {
      await prefs.setString(_prefManualHost, settings.manualHost!.trim());
      await prefs.setInt(_prefManualPort, settings.manualPort);
      await prefs.setBool(_prefManualUseHttp, settings.manualUseHttp);
    } else {
      await prefs.remove(_prefManualHost);
      await prefs.remove(_prefManualPort);
      await prefs.remove(_prefManualUseHttp);
    }

    if (settings.manualCertPinSha256 != null &&
        settings.manualCertPinSha256!.trim().isNotEmpty) {
      await prefs.setString(
        _prefManualCertPin,
        settings.manualCertPinSha256!.trim(),
      );
    } else {
      await prefs.remove(_prefManualCertPin);
    }

    if (settings.lastCheckedAt != null) {
      await prefs.setString(
        _prefLastCheckedAt,
        settings.lastCheckedAt!.toUtc().toIso8601String(),
      );
    } else {
      await prefs.remove(_prefLastCheckedAt);
    }

    if (settings.lastInstalledAt != null) {
      await prefs.setString(
        _prefLastInstalledAt,
        settings.lastInstalledAt!.toUtc().toIso8601String(),
      );
    } else {
      await prefs.remove(_prefLastInstalledAt);
    }

    await prefs.setInt(
      _prefHighestVerifiedVersionCode,
      settings.highestVerifiedVersionCode,
    );
    await prefs.setInt(
      _prefHighestInstalledVersionCode,
      settings.highestInstalledVersionCode,
    );

    if (settings.pendingVersionCode != null &&
        settings.pendingVersionCode! > 0) {
      await prefs.setInt(_prefPendingVersionCode, settings.pendingVersionCode!);
    } else {
      await prefs.remove(_prefPendingVersionCode);
    }

    if (settings.pendingInstallAttemptId != null &&
        settings.pendingInstallAttemptId!.trim().isNotEmpty) {
      await prefs.setString(
        _prefPendingInstallAttemptId,
        settings.pendingInstallAttemptId!.trim(),
      );
    } else {
      await prefs.remove(_prefPendingInstallAttemptId);
    }

    if (settings.pendingInstallSessionId != null &&
        settings.pendingInstallSessionId! >= 0) {
      await prefs.setInt(
        _prefPendingInstallSessionId,
        settings.pendingInstallSessionId!,
      );
    } else {
      await prefs.remove(_prefPendingInstallSessionId);
    }

    final normalizedTrustedCert = normalizeSha256(
      settings.trustedSigningCertSha256,
    );
    if (_isValidSha256Hex(normalizedTrustedCert)) {
      await prefs.setString(
        _prefTrustedSigningCertSha256,
        normalizedTrustedCert!,
      );
    } else {
      await prefs.remove(_prefTrustedSigningCertSha256);
    }

    if (settings.lastVerifiedApkSha256 != null &&
        settings.lastVerifiedApkSha256!.trim().isNotEmpty) {
      await prefs.setString(
        _prefLastVerifiedApkSha256,
        settings.lastVerifiedApkSha256!.trim(),
      );
    } else {
      await prefs.remove(_prefLastVerifiedApkSha256);
    }

    final previous = state.settings;
    final endpointChanged =
        previous.channel != settings.channel ||
        previous.manualHost?.trim() != settings.manualHost?.trim() ||
        previous.manualPort != settings.manualPort ||
        previous.manualUseHttp != settings.manualUseHttp ||
        previous.manualCertPinSha256?.trim().toLowerCase() !=
            settings.manualCertPinSha256?.trim().toLowerCase();

    _emit(
      state.copyWith(
        settings: settings,
        lastCheckedAt: settings.lastCheckedAt,
        lastInstalledAt: settings.lastInstalledAt,
        clearDiscoveredServer: endpointChanged,
        clearAvailableManifest: previous.channel != settings.channel,
      ),
    );
  }

  Future<LanUpdateSettings> _persistTrustedCertIfMissing(
    LanUpdateSettings settings,
    InstalledAppInfo? installed,
  ) async {
    if (_isValidSha256Hex(normalizeSha256(settings.trustedSigningCertSha256))) {
      return settings;
    }
    final cert = normalizeSha256(installed?.signingCertSha256);
    if (!_isValidSha256Hex(cert)) {
      return settings;
    }
    final updated = settings.copyWith(trustedSigningCertSha256: cert);
    await saveSettings(updated);
    return updated;
  }

  Future<void> refreshEnvironmentStatus() async {
    var settings = await loadSettings();
    final installed = await _nativeBridge.getInstalledAppInfo();
    settings = await _persistTrustedCertIfMissing(settings, installed);
    final onWifi = _allowLoopbackForTesting || await _nativeBridge.isOnWifi();
    final localNetOk = await _nativeBridge.isLocalNetworkPermissionGranted();
    final canInstall = await _nativeBridge.canRequestPackageInstalls();
    _lastWifiFingerprint = await _nativeBridge.getWifiNetworkFingerprint();

    _emit(
      state.copyWith(
        settings: settings,
        installedInfo: installed ?? state.installedInfo,
        isOnWifi: onWifi,
        needsLocalNetworkPermission: !localNetOk,
        needsInstallPermission: !canInstall,
      ),
    );
  }

  Future<bool> requestLocalNetworkPermission() async {
    final granted = await _nativeBridge.requestLocalNetworkPermission();
    _emit(state.copyWith(needsLocalNetworkPermission: !granted));
    return granted;
  }

  Future<bool> openUnknownSourcesSettings() async {
    final opened = await _nativeBridge.openUnknownSourcesSettings();
    final canInstall = await _nativeBridge.canRequestPackageInstalls();
    _emit(state.copyWith(needsInstallPermission: !canInstall));
    return opened;
  }

  Future<void> refreshInstallPermission() async {
    final canInstall = await _nativeBridge.canRequestPackageInstalls();
    _emit(state.copyWith(needsInstallPermission: !canInstall));
  }

  DiscoveredUpdateServer? _buildManualFallbackServer(
    LanUpdateSettings settings,
  ) {
    if (!settings.hasManualServer) return null;
    final host = settings.manualHost!.trim();
    if (!LanAddressValidator.isAllowedLanHost(
      host,
      allowLoopback: _allowLoopbackForTesting,
    )) {
      return null;
    }
    return DiscoveredUpdateServer(
      serviceName: 'manual',
      host: host,
      port: settings.manualPort,
      protocol: settings.manualUseHttp ? 'http' : 'https',
      packageId: UpdatePublicKey.expectedPackageId,
      channel: settings.channel == UpdateChannel.lanDev ? 'lan_dev' : 'manual',
      certPinSha256: settings.manualCertPinSha256,
    );
  }

  // ---------------------------------------------------------------------------
  // LAN Server Discovery
  // ---------------------------------------------------------------------------

  Future<DiscoveredUpdateServer?> discoverServer({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final settings = await loadSettings();
    final onWifi = _allowLoopbackForTesting || await _nativeBridge.isOnWifi();
    if (!onWifi) {
      _emit(
        state.copyWith(
          stage: UpdateStage.error,
          isOnWifi: false,
          errorCode: 'wifi_required',
          errorMessage:
              'Wi-Fi connection is required for LAN update discovery.',
          diagnosticError: _buildUpdateDiagnostic(
            code: 'wifi_required',
            message: 'Wi-Fi connection is required for LAN update discovery.',
            phase: 'discover',
          ),
          discoveryStatus: 'wifi_required',
        ),
      );
      return null;
    }

    final localNetGranted =
        _allowLoopbackForTesting ||
        await _nativeBridge.isLocalNetworkPermissionGranted();
    _emit(
      state.copyWith(
        stage: UpdateStage.discovering,
        isOnWifi: true,
        needsLocalNetworkPermission: !localNetGranted,
        clearError: true,
        discoveryStatus: 'discovering',
      ),
    );

    DiscoveredUpdateServer? found;
    final completer = Completer<DiscoveredUpdateServer?>();
    StreamSubscription<Map<dynamic, dynamic>>? sub;
    Timer? timer;

    try {
      sub = _nativeBridge.updateEventsStream.listen((event) {
        final type = event['type']?.toString();
        if (type == 'server_discovered') {
          final candidate = DiscoveredUpdateServer.fromEventMap(event);
          final hostAllowed = LanAddressValidator.isAllowedLanHost(
            candidate.host,
            allowLoopback: _allowLoopbackForTesting,
          );
          final portValid = candidate.port > 0 && candidate.port <= 65535;
          final packageMatches =
              candidate.packageId == UpdatePublicKey.expectedPackageId;
          final channelMatches =
              candidate.channel.isEmpty ||
              candidate.channel == settings.channel.wireValue ||
              (settings.channel == UpdateChannel.manual &&
                  candidate.channel == 'lan_dev');

          if (hostAllowed && portValid && packageMatches && channelMatches) {
            found = candidate;
            if (!completer.isCompleted) {
              completer.complete(candidate);
            }
          }
        } else if (type == 'discovery_finished') {
          if (!completer.isCompleted) {
            completer.complete(found);
          }
        }
      });

      final started = await _nativeBridge.startLanDiscovery(
        timeoutMs: timeout.inMilliseconds,
      );
      if (!started && !completer.isCompleted) {
        completer.complete(null);
      }

      timer = Timer(timeout, () {
        if (!completer.isCompleted) {
          completer.complete(found);
        }
      });

      found = await completer.future;
    } catch (_) {
      found = null;
    } finally {
      timer?.cancel();
      await sub?.cancel();
      await _nativeBridge.stopLanDiscovery();
    }

    if (found == null) {
      final manual = _buildManualFallbackServer(settings);
      if (manual != null) {
        _emit(
          state.copyWith(
            stage: UpdateStage.idle,
            discoveredServer: manual,
            discoveryStatus: 'manual_fallback',
            clearError: true,
          ),
        );
        return manual;
      }
      _emit(
        state.copyWith(
          stage: UpdateStage.idle,
          clearDiscoveredServer: true,
          discoveryStatus: 'not_found',
        ),
      );
      return null;
    }

    _emit(
      state.copyWith(
        stage: UpdateStage.idle,
        discoveredServer: found,
        discoveryStatus: 'found',
        clearError: true,
      ),
    );
    return found;
  }

  // ---------------------------------------------------------------------------
  // Manifest Check & Verification
  // ---------------------------------------------------------------------------

  Future<UpdateManifest?> checkForUpdate({bool isManual = false}) async {
    if (_isChecking || _isDownloading) return null;
    _isChecking = true;

    try {
      var settings = await loadSettings();
      if (settings.channel == UpdateChannel.disabled) {
        return null;
      }
      if (settings.channel == UpdateChannel.manual && !isManual) {
        return null;
      }

      final onWifi = _allowLoopbackForTesting || await _nativeBridge.isOnWifi();
      if (!onWifi) {
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            isOnWifi: false,
            errorCode: 'wifi_required',
            errorMessage: 'Wi-Fi connection is required to check for updates.',
            diagnosticError: _buildUpdateDiagnostic(
              code: 'wifi_required',
              message: 'Wi-Fi connection is required to check for updates.',
              phase: 'check',
            ),
          ),
        );
        return null;
      }

      final installed = await _nativeBridge.getInstalledAppInfo();
      if (installed == null ||
          installed.packageId != UpdatePublicKey.expectedPackageId ||
          installed.versionCode <= 0) {
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'installed_info_unavailable',
            errorMessage: 'Could not read installed app version info.',
            diagnosticError: _buildUpdateDiagnostic(
              code: 'installed_info_unavailable',
              message: 'Could not read installed app version info.',
              phase: 'check',
            ),
          ),
        );
        return null;
      }

      settings = await _persistTrustedCertIfMissing(settings, installed);

      _emit(
        state.copyWith(
          installedInfo: installed,
          settings: settings,
          isOnWifi: true,
          clearError: true,
          stage: UpdateStage.checking,
        ),
      );

      var server = state.discoveredServer;
      if (server == null ||
          !LanAddressValidator.isAllowedLanHost(
            server.host,
            allowLoopback: _allowLoopbackForTesting,
          )) {
        server = _buildManualFallbackServer(settings);
      }
      server ??= await discoverServer();
      if (server == null) {
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'server_not_found',
            errorMessage:
                'Update server not found on the current Wi-Fi network.',
            diagnosticError: _buildUpdateDiagnostic(
              code: 'server_not_found',
              message: 'Update server not found on the current Wi-Fi network.',
              phase: 'discover',
            ),
            discoveryStatus: 'not_found',
          ),
        );
        return null;
      }

      if (!LanAddressValidator.isAllowedLanHost(
        server.host,
        allowLoopback: _allowLoopbackForTesting,
      )) {
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'disallowed_host',
            errorMessage: 'Update server host is not an allowed LAN address.',
            diagnosticError: _buildUpdateDiagnostic(
              code: 'disallowed_host',
              message: 'Update server host is not an allowed LAN address.',
              phase: 'check',
            ),
          ),
        );
        return null;
      }

      final channelName = settings.channel == UpdateChannel.lanDev
          ? 'lan_dev'
          : (RegExp(r'^[a-zA-Z0-9_-]{1,32}$').hasMatch(server.channel)
                ? server.channel
                : 'lan_dev');

      final manifestUri = Uri.parse(
        '${server.baseUrl}/channels/$channelName/manifest.json',
      );
      if (!LanAddressValidator.isAllowedLanHost(
        manifestUri.host,
        allowLoopback: _allowLoopbackForTesting,
      )) {
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'disallowed_host',
            errorMessage: 'Manifest URL resolved to a non-LAN host.',
            diagnosticError: _buildUpdateDiagnostic(
              code: 'disallowed_host',
              message: 'Manifest URL resolved to a non-LAN host.',
              phase: 'check',
            ),
          ),
        );
        return null;
      }

      _emit(
        state.copyWith(
          stage: UpdateStage.checking,
          discoveredServer: server,
          clearError: true,
        ),
      );

      final rawJsonText = await _fetchManifestJson(
        manifestUri,
        pinnedCertSha256: server.certPinSha256,
      );
      final decoded = jsonDecode(rawJsonText);
      if (decoded is! Map<String, dynamic>) {
        throw const _UpdateFlowException(
          'invalid_manifest',
          'Manifest response is not a JSON object.',
        );
      }

      final verification = await _manifestVerifier.verify(
        rawManifest: decoded,
        installedVersionCode: installed.versionCode,
        highestInstalledVersionCode: settings.highestInstalledVersionCode,
        expectedChannel: channelName,
        authorizedPendingVersionCode: settings.pendingVersionCode,
      );

      final now = DateTime.now().toUtc();
      if (!verification.isValid) {
        if (verification.errorCode == 'same_version') {
          final updatedSettings = settings.copyWith(lastCheckedAt: now);
          await saveSettings(updatedSettings);
          _emit(
            state.copyWith(
              stage: UpdateStage.upToDate,
              clearAvailableManifest: true,
              clearError: true,
              lastCheckedAt: now,
            ),
          );
          return null;
        }
        final vCode = verification.errorCode ?? 'invalid_manifest';
        final vMessage =
            verification.errorMessage ?? 'Manifest verification failed.';
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: vCode,
            errorMessage: vMessage,
            diagnosticError: _buildUpdateDiagnostic(
              code: vCode,
              message: vMessage,
              phase: 'manifest_verify',
              extraContext: {
                'installedVersionCode': installed.versionCode.toString(),
                'highestInstalledVersionCode': settings
                    .highestInstalledVersionCode
                    .toString(),
              },
            ),
          ),
        );
        return null;
      }

      final manifest = verification.manifest!;
      final updatedSettings = settings.copyWith(
        lastCheckedAt: now,
        pendingVersionCode: manifest.versionCode,
        clearPendingInstallSession: true,
      );
      await saveSettings(updatedSettings);

      _emit(
        state.copyWith(
          stage: UpdateStage.available,
          settings: updatedSettings,
          availableManifest: manifest,
          lastCheckedAt: now,
          clearError: true,
          clearDownloadedApkPath: true,
          bytesReceived: 0,
          totalBytes: manifest.apkFileSize,
        ),
      );
      return manifest;
    } on _UpdateFlowException catch (e) {
      _emit(
        state.copyWith(
          stage: UpdateStage.error,
          errorCode: e.code,
          errorMessage: e.message,
          diagnosticError: _buildUpdateDiagnostic(
            code: e.code,
            message: e.message,
            phase: 'check',
          ),
        ),
      );
      return null;
    } catch (e) {
      _emit(
        state.copyWith(
          stage: UpdateStage.error,
          errorCode: 'check_failed',
          errorMessage: e.toString(),
          diagnosticError: _buildUpdateDiagnostic(
            code: 'check_failed',
            message: e.toString(),
            phase: 'check',
          ),
        ),
      );
      return null;
    } finally {
      _isChecking = false;
    }
  }

  Future<String> _fetchManifestJson(Uri uri, {String? pinnedCertSha256}) async {
    final client = _createHttpClient(pinnedCertSha256: pinnedCertSha256);
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw _UpdateFlowException(
          'http_${response.statusCode}',
          'Server returned HTTP ${response.statusCode} for manifest.',
        );
      }

      final bytes = <int>[];
      await for (final chunk in response) {
        bytes.addAll(chunk);
        if (bytes.length > _maxManifestBytes) {
          throw const _UpdateFlowException(
            'manifest_too_large',
            'Manifest response exceeded maximum allowed size.',
          );
        }
      }
      return utf8.decode(bytes);
    } on HandshakeException catch (e) {
      throw _UpdateFlowException(
        'tls_pin_failed',
        'TLS certificate verification failed: ${e.message}',
      );
    } on SocketException catch (e) {
      throw _UpdateFlowException(
        'network_error',
        'Could not reach update server: ${e.message}',
      );
    } finally {
      client.close(force: true);
    }
  }

  // ---------------------------------------------------------------------------
  // Streaming Download & Multi-Layer Verification
  // ---------------------------------------------------------------------------

  void cancelActiveDownload({String reason = 'cancelled'}) {
    _downloadCancelled = true;
    _downloadCancelReason = reason;
    _activeHttpClient?.close(force: true);
    _activeHttpClient = null;
  }

  Future<String?> downloadAndVerifyUpdate(
    UpdateManifest manifest, {
    void Function(int received, int total)? onProgress,
  }) async {
    if (_isDownloading) return null;
    _isDownloading = true;
    _downloadCancelled = false;
    _downloadCancelReason = null;

    File? partFile;
    IOSink? sink;
    HttpClient? client;

    try {
      final settings = await loadSettings();
      final server =
          state.discoveredServer ?? _buildManualFallbackServer(settings);
      if (server == null) {
        throw const _UpdateFlowException(
          'server_not_found',
          'No LAN update server available for download.',
        );
      }
      if (!LanAddressValidator.isAllowedLanHost(
        server.host,
        allowLoopback: _allowLoopbackForTesting,
      )) {
        throw const _UpdateFlowException(
          'disallowed_host',
          'Download host is not an allowed LAN address.',
        );
      }

      if (manifest.apkFileSize <= 0) {
        throw const _UpdateFlowException(
          'invalid_file_size',
          'Invalid APK file size in manifest.',
        );
      }
      if (manifest.apkFilename.isEmpty ||
          !manifest.apkFilename.endsWith('.apk') ||
          manifest.apkFilename.contains('/') ||
          manifest.apkFilename.contains(r'\') ||
          manifest.apkFilename.contains('..')) {
        throw const _UpdateFlowException(
          'invalid_apk_filename',
          'Unsafe APK filename in manifest.',
        );
      }
      if (!manifest.apkEndpoint.startsWith('/') ||
          manifest.apkEndpoint.contains('..') ||
          manifest.apkEndpoint.contains('://') ||
          manifest.apkEndpoint.contains(r'\')) {
        throw const _UpdateFlowException(
          'invalid_apk_endpoint',
          'Unsafe APK endpoint in manifest.',
        );
      }

      final onWifi = _allowLoopbackForTesting || await _nativeBridge.isOnWifi();
      if (!onWifi) {
        throw const _UpdateFlowException(
          'wifi_required',
          'Wi-Fi connection is required to download updates.',
        );
      }

      _activeDownloadWifiFingerprint = await _nativeBridge
          .getWifiNetworkFingerprint();

      final requiredBytes = manifest.apkFileSize * 2 + _storageHeadroomBytes;
      final availableBytes = await _nativeBridge.getAvailableStorageBytes();
      if (availableBytes < requiredBytes) {
        throw const _UpdateFlowException(
          'insufficient_storage',
          'Insufficient free storage to safely download and verify the update.',
        );
      }

      final downloadUri = Uri.parse('${server.baseUrl}${manifest.apkEndpoint}');
      if (!LanAddressValidator.isAllowedLanHost(
        downloadUri.host,
        allowLoopback: _allowLoopbackForTesting,
      )) {
        throw const _UpdateFlowException(
          'disallowed_host',
          'Download URL resolved to a non-LAN host.',
        );
      }

      final dir = await _getDownloadDir();
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      partFile = File(p.join(dir.path, '${manifest.apkFilename}.part'));
      final finalFile = File(p.join(dir.path, manifest.apkFilename));
      if (await partFile.exists()) {
        await partFile.delete();
      }

      _emit(
        state.copyWith(
          stage: UpdateStage.downloading,
          discoveredServer: server,
          availableManifest: manifest,
          bytesReceived: 0,
          totalBytes: manifest.apkFileSize,
          clearError: true,
          clearDownloadedApkPath: true,
        ),
      );

      client = _createHttpClient(pinnedCertSha256: server.certPinSha256);
      _activeHttpClient = client;

      final request = await client.getUrl(downloadUri);
      request.followRedirects = false;
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw _UpdateFlowException(
          'http_${response.statusCode}',
          'Server returned HTTP ${response.statusCode} while downloading APK.',
        );
      }

      final hasherOutput = _DigestAccumulator();
      final hasherInput = crypto.sha256.startChunkedConversion(hasherOutput);
      sink = partFile.openWrite();

      var received = 0;
      await for (final chunk in response) {
        if (_downloadCancelled) {
          throw _UpdateFlowException(
            _downloadCancelReason ?? 'cancelled',
            'Download cancelled.',
            isCancelled: true,
          );
        }
        received += chunk.length;
        if (received > manifest.apkFileSize) {
          throw const _UpdateFlowException(
            'size_overflow',
            'Downloaded file exceeded declared manifest apkFileSize.',
          );
        }
        sink.add(chunk);
        hasherInput.add(chunk);
        onProgress?.call(received, manifest.apkFileSize);
        _emit(
          state.copyWith(
            stage: UpdateStage.downloading,
            bytesReceived: received,
            totalBytes: manifest.apkFileSize,
          ),
        );
      }

      hasherInput.close();
      await sink.flush();
      await sink.close();
      sink = null;

      if (_downloadCancelled) {
        throw _UpdateFlowException(
          _downloadCancelReason ?? 'cancelled',
          'Download cancelled.',
          isCancelled: true,
        );
      }

      _emit(
        state.copyWith(
          stage: UpdateStage.verifying,
          bytesReceived: received,
          totalBytes: manifest.apkFileSize,
        ),
      );

      if (received != manifest.apkFileSize) {
        throw _UpdateFlowException(
          'size_mismatch',
          'Downloaded size ($received) does not match manifest (${manifest.apkFileSize}).',
        );
      }

      final actualSha256 = hasherOutput.digest?.toString().toLowerCase() ?? '';
      final expectedSha256 = manifest.sha256.toLowerCase();
      if (!_constantTimeEquals(actualSha256, expectedSha256)) {
        throw const _UpdateFlowException(
          'sha256_mismatch',
          'Downloaded APK SHA-256 digest does not match signed manifest.',
        );
      }

      final apkVerification = await _nativeBridge.verifyDownloadedApk(
        partFile.path,
      );
      if (!apkVerification.valid) {
        throw _UpdateFlowException(
          apkVerification.errorCode ?? 'apk_verification_failed',
          apkVerification.errorMessage ?? 'APK archive verification failed.',
        );
      }

      if (apkVerification.packageId == null ||
          apkVerification.packageId!.isEmpty ||
          apkVerification.packageId != UpdatePublicKey.expectedPackageId) {
        throw _UpdateFlowException(
          'wrong_package_id',
          'APK package ID mismatch: ${apkVerification.packageId}.',
        );
      }

      if (apkVerification.versionCode == null ||
          apkVerification.versionCode != manifest.versionCode) {
        throw _UpdateFlowException(
          'version_mismatch',
          'APK versionCode (${apkVerification.versionCode}) does not match manifest (${manifest.versionCode}).',
        );
      }

      final apkCert = normalizeSha256(apkVerification.signingCertSha256);
      final expectedCert = normalizeSha256(
        apkVerification.installedSigningCertSha256 ??
            settings.trustedSigningCertSha256 ??
            state.installedInfo?.signingCertSha256 ??
            _trustedSigningCertFallback,
      );
      if (!_isValidSha256Hex(apkCert) ||
          !_isValidSha256Hex(expectedCert) ||
          !_constantTimeEquals(apkCert!, expectedCert!)) {
        throw const _UpdateFlowException(
          'signing_cert_mismatch',
          'APK signing certificate is missing or does not match the trusted certificate.',
        );
      }

      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(finalFile.path);
      partFile = null;

      final updatedSettings = settings.copyWith(
        pendingVersionCode: manifest.versionCode,
        clearPendingInstallSession: true,
        lastVerifiedApkSha256: manifest.sha256.toLowerCase(),
      );
      await saveSettings(updatedSettings);

      final canInstall = await _nativeBridge.canRequestPackageInstalls();
      _emit(
        state.copyWith(
          stage: UpdateStage.readyToInstall,
          settings: updatedSettings,
          downloadedApkPath: finalFile.path,
          bytesReceived: manifest.apkFileSize,
          totalBytes: manifest.apkFileSize,
          needsInstallPermission: !canInstall,
          clearError: true,
        ),
      );

      await _notificationService.showUpdateReadyNotification(
        isArabic: _isArabic(),
        versionName: manifest.versionName,
      );
      return finalFile.path;
    } on _UpdateFlowException catch (e) {
      await _safeCloseSink(sink);
      await _safeDeleteFile(partFile);
      _emit(
        state.copyWith(
          stage: e.isCancelled ? UpdateStage.cancelled : UpdateStage.error,
          errorCode: e.code,
          errorMessage: e.message,
          diagnosticError: _buildUpdateDiagnostic(
            code: e.code,
            message: e.message,
            phase: 'download',
            stateCode: e.isCancelled ? 'downloadCancelled' : 'downloadFailed',
          ),
          clearDownloadedApkPath: true,
        ),
      );
      if (!e.isCancelled) {
        await _notificationService.showUpdateFailedNotification(
          isArabic: _isArabic(),
          reason: e.message,
        );
      }
      return null;
    } catch (e) {
      await _safeCloseSink(sink);
      await _safeDeleteFile(partFile);
      if (_downloadCancelled) {
        final cancelCode = _downloadCancelReason ?? 'cancelled';
        _emit(
          state.copyWith(
            stage: UpdateStage.cancelled,
            errorCode: cancelCode,
            errorMessage: 'Download cancelled.',
            diagnosticError: _buildUpdateDiagnostic(
              code: cancelCode,
              message: 'Download cancelled.',
              phase: 'download',
              stateCode: 'downloadCancelled',
            ),
            clearDownloadedApkPath: true,
          ),
        );
      } else {
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'download_failed',
            errorMessage: e.toString(),
            diagnosticError: _buildUpdateDiagnostic(
              code: 'download_failed',
              message: e.toString(),
              phase: 'download',
              stateCode: 'downloadFailed',
            ),
            clearDownloadedApkPath: true,
          ),
        );
        await _notificationService.showUpdateFailedNotification(
          isArabic: _isArabic(),
          reason: e.toString(),
        );
      }
      return null;
    } finally {
      await _safeCloseSink(sink);
      client?.close(force: true);
      if (identical(_activeHttpClient, client)) {
        _activeHttpClient = null;
      }
      _activeDownloadWifiFingerprint = null;
      _isDownloading = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Pre-Update Backup & Assisted Android Installation
  // ---------------------------------------------------------------------------

  Future<bool> prepareAndInstallUpdate() async {
    if (_isPreparingInstall || state.stage == UpdateStage.installing) {
      return false;
    }
    _isPreparingInstall = true;
    try {
      final apkPath = state.downloadedApkPath;
      final manifest = state.availableManifest;
      if (apkPath == null || manifest == null) {
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'no_verified_apk',
            errorMessage: 'No verified update APK is ready to install.',
            diagnosticError: _buildUpdateDiagnostic(
              code: 'no_verified_apk',
              message: 'No verified update APK is ready to install.',
              phase: 'install_prepare',
            ),
            clearActiveInstallSession: true,
          ),
        );
        return false;
      }

      final apkFile = File(apkPath);
      if (!await apkFile.exists()) {
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'apk_missing',
            errorMessage: 'Verified update APK file is no longer present.',
            diagnosticError: _buildUpdateDiagnostic(
              code: 'apk_missing',
              message: 'Verified update APK file is no longer present.',
              phase: 'install_prepare',
            ),
            clearDownloadedApkPath: true,
            clearActiveInstallSession: true,
          ),
        );
        return false;
      }

      var settings = await loadSettings();
      final installed =
          state.installedInfo ?? await _nativeBridge.getInstalledAppInfo();
      settings = await _persistTrustedCertIfMissing(settings, installed);
      final trustedCert = normalizeSha256(
        settings.trustedSigningCertSha256 ??
            installed?.signingCertSha256 ??
            _trustedSigningCertFallback,
      );
      if (!_isValidSha256Hex(trustedCert)) {
        const msg =
            'Trusted signing certificate is unavailable; refusing to install.';
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'signing_cert_mismatch',
            errorMessage: msg,
            diagnosticError: _buildUpdateDiagnostic(
              code: 'signing_cert_mismatch',
              message: msg,
              phase: 'install_prepare',
            ),
            clearActiveInstallSession: true,
          ),
        );
        return false;
      }

      try {
        await _createVerifiedPreUpdateBackup(manifest.versionCode);
      } catch (e) {
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'pre_update_backup_failed',
            errorMessage: 'Pre-update backup failed: $e',
            diagnosticError: _buildUpdateDiagnostic(
              code: 'pre_update_backup_failed',
              message: 'Pre-update backup failed: $e',
              phase: 'pre_update_backup',
            ),
            clearActiveInstallSession: true,
          ),
        );
        return false;
      }

      await _db
          .into(_db.appSettings)
          .insertOnConflictUpdate(
            AppSettingsCompanion.insert(
              key: _settingPendingUpdateVersionCode,
              value: manifest.versionCode.toString(),
              updatedAt: Value(DateTime.now()),
            ),
          );

      final canInstall = await _nativeBridge.canRequestPackageInstalls();
      if (!canInstall) {
        _emit(
          state.copyWith(
            stage: UpdateStage.readyToInstall,
            needsInstallPermission: true,
            clearError: true,
            clearActiveInstallSession: true,
          ),
        );
        return false;
      }

      _cancelInstallTimeoutTimer();
      final attemptId = _generateInstallAttemptId();
      final preparedSettings = settings
          .copyWith(
            pendingVersionCode: manifest.versionCode,
            clearPendingInstallSession: true,
          )
          .copyWith(pendingInstallAttemptId: attemptId);
      await saveSettings(preparedSettings);

      _emit(
        state
            .copyWith(
              stage: UpdateStage.installing,
              settings: preparedSettings,
              installedInfo: installed ?? state.installedInfo,
              needsInstallPermission: false,
              clearError: true,
              clearActiveInstallSession: true,
            )
            .copyWith(
              activeInstallAttemptId: attemptId,
              pendingUserAction: false,
            ),
      );

      final launchResult = await _nativeBridge.installApkWithResult(
        apkPath: apkPath,
        versionName: manifest.versionName,
        attemptId: attemptId,
      );
      if (!launchResult.launched ||
          launchResult.sessionId == null ||
          launchResult.sessionId! < 0) {
        _cancelInstallTimeoutTimer();
        await saveSettings(
          preparedSettings.copyWith(clearPendingInstallSession: true),
        );
        final resolvedAttemptId = launchResult.attemptId ?? attemptId;
        final resolvedPhase =
            (launchResult.phase != null &&
                launchResult.phase!.trim().isNotEmpty)
            ? launchResult.phase!.trim()
            : 'install_launch';
        final missingSession =
            launchResult.launched &&
            (launchResult.sessionId == null || launchResult.sessionId! < 0);
        final diagnostic = launchResult.nativeStatusCode != null
            ? PackageInstallerStatusMapper.fromNativeStatus(
                launchResult.nativeStatusCode,
                nativeMessage: launchResult.nativeStatusMessage,
                phase: resolvedPhase,
                sessionId: launchResult.sessionId,
                attemptId: resolvedAttemptId,
                extraContext: {
                  'targetVersionCode': manifest.versionCode.toString(),
                  'targetVersionName': manifest.versionName,
                },
              )
            : AppDiagnosticError.create(
                stateCode: 'installLaunchFailed',
                errorCode: _semanticLaunchErrorCode(launchResult.errorCode),
                nativeStatusCode: launchResult.nativeStatusCode,
                nativeStatusName: launchResult.nativeStatusName,
                nativeStatusMessage: launchResult.nativeStatusMessage,
                domain: ErrorDomain.update,
                phase: resolvedPhase,
                retryable: true,
                severity: ErrorSeverity.recoverable,
                technicalCause: missingSession
                    ? 'Missing Android PackageInstaller session ID.'
                    : (launchResult.nativeStatusMessage ??
                          'Could not launch Android package installer.'),
                contextDetails: {
                  'attemptId': resolvedAttemptId,
                  if (launchResult.sessionId != null)
                    'sessionId': launchResult.sessionId.toString(),
                  'targetVersionCode': manifest.versionCode.toString(),
                  'targetVersionName': manifest.versionName,
                },
              );

        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: diagnostic.errorCode,
            errorMessage: diagnostic.technicalCause,
            diagnosticError: diagnostic,
            clearActiveInstallSession: true,
          ),
        );
        return false;
      }

      final resolvedAttemptId = launchResult.attemptId ?? attemptId;
      final resolvedSessionId = launchResult.sessionId!;
      final activeSettings = preparedSettings.copyWith(
        pendingInstallAttemptId: resolvedAttemptId,
        pendingInstallSessionId: resolvedSessionId,
      );
      await saveSettings(activeSettings);

      _emit(
        state.copyWith(
          stage: UpdateStage.installing,
          settings: activeSettings,
          activeInstallSessionId: resolvedSessionId,
          activeInstallAttemptId: resolvedAttemptId,
          pendingUserAction: false,
        ),
      );
      _startInstallTimeoutTimer(
        sessionId: resolvedSessionId,
        attemptId: resolvedAttemptId,
        targetVersionCode: manifest.versionCode,
        targetVersionName: manifest.versionName,
      );
      return true;
    } finally {
      _isPreparingInstall = false;
    }
  }

  String _semanticLaunchErrorCode(String? rawCode) {
    final trimmed = rawCode?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return WhatMashErrorCodes.updateInstallFailed;
    }
    final numeric = int.tryParse(trimmed);
    if (numeric != null) {
      return PackageInstallerStatusMapper.fromNativeStatus(numeric).errorCode;
    }
    final mappedStatus = _parseNativeStatusName(trimmed);
    if (mappedStatus != null) {
      return PackageInstallerStatusMapper.fromNativeStatus(
        mappedStatus,
      ).errorCode;
    }
    return switch (trimmed) {
      'install_permission_denied' ||
      'permission_denied' => WhatMashErrorCodes.updateInstallPermissionDenied,
      _ => WhatMashErrorCodes.updateInstallFailed,
    };
  }

  Future<File> _createVerifiedPreUpdateBackup(int targetVersionCode) async {
    final backupKey = await _getOrCreatePreUpdateBackupKey();
    final encryptedJson = await _backupService.exportToJsonString(
      password: backupKey,
    );

    // Verify the encrypted backup can actually be decrypted & validated.
    await _backupService.validateAndDecodeBackup(
      encryptedJson,
      password: backupKey,
    );

    final dir = await _getPreUpdateBackupDir();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final ts = DateTime.now().toUtc().millisecondsSinceEpoch;
    final targetPath = p.join(
      dir.path,
      'pre_update_v${targetVersionCode}_$ts.whatmash.enc',
    );
    final tempFile = File('$targetPath.tmp');
    final finalFile = File(targetPath);

    await tempFile.writeAsString(encryptedJson, flush: true);
    if (await finalFile.exists()) {
      await finalFile.delete();
    }
    await tempFile.rename(finalFile.path);

    // Keep only the newest pre-update backups; never touch active SQLite DB.
    final files =
        dir
            .listSync()
            .whereType<File>()
            .where(
              (f) =>
                  p.basename(f.path).startsWith('pre_update_') &&
                  f.path.endsWith('.whatmash.enc'),
            )
            .toList()
          ..sort((a, b) => b.path.compareTo(a.path));

    for (var i = _maxPreUpdateBackupsToKeep; i < files.length; i++) {
      await _safeDeleteFile(files[i]);
    }
    return finalFile;
  }

  Future<String> _getOrCreatePreUpdateBackupKey() async {
    final prefs = await _ensurePrefs();
    final existing = prefs.getString(_prefPreUpdateBackupKey);
    if (existing != null && existing.length >= 16) {
      return existing;
    }
    final rng = Random.secure();
    final keyBytes = List<int>.generate(32, (_) => rng.nextInt(256));
    final generated = base64UrlEncode(keyBytes);
    await prefs.setString(_prefPreUpdateBackupKey, generated);
    return generated;
  }

  // ---------------------------------------------------------------------------
  // Native Event Handling & Post-Update Integrity Verification
  // ---------------------------------------------------------------------------

  Future<void> handleUpdateEvent(Map<dynamic, dynamic> event) async {
    final type = event['type']?.toString();
    final sessionId = _parseNullableInt(event['sessionId']);
    final rawAttemptId = event['attemptId']?.toString().trim();
    final attemptId = (rawAttemptId != null && rawAttemptId.isNotEmpty)
        ? rawAttemptId
        : null;
    final nativeStatusCode =
        _parseNullableInt(event['nativeStatusCode']) ??
        _parseNullableInt(event['status']) ??
        _parseNativeStatusName(event['nativeStatusName']?.toString()) ??
        _parseNativeStatusName(event['status']?.toString());
    final nativeStatusMessage =
        (event['nativeStatusMessage'] ?? event['message'])?.toString();
    final androidSdkInt = _parseNullableInt(event['androidSdkInt']);
    final rawPhase = event['phase']?.toString().trim();
    final phase = (rawPhase != null && rawPhase.isNotEmpty)
        ? rawPhase
        : 'install';

    switch (type) {
      case 'wifi_changed':
        final connected = event['connected'] == true;
        final fingerprint = event['fingerprint']?.toString().trim();
        final networkChanged =
            _activeDownloadWifiFingerprint != null &&
            fingerprint != null &&
            fingerprint.isNotEmpty &&
            fingerprint != _activeDownloadWifiFingerprint;
        if (_isDownloading && (!connected || networkChanged)) {
          cancelActiveDownload(reason: 'wifi_changed');
        }
        _lastWifiFingerprint = fingerprint ?? _lastWifiFingerprint;
        _emit(state.copyWith(isOnWifi: connected));
        break;

      case 'install_pending_user_action':
        if (_isStaleInstallEvent(
          eventType: type!,
          sessionId: sessionId,
          attemptId: attemptId,
        )) {
          break;
        }
        _emit(
          state.copyWith(
            stage: UpdateStage.installing,
            pendingUserAction: true,
            activeInstallSessionId: sessionId ?? state.activeInstallSessionId,
            activeInstallAttemptId: attemptId ?? state.activeInstallAttemptId,
            clearError: true,
          ),
        );
        break;

      case 'install_success':
        if (_isStaleInstallEvent(
          eventType: type!,
          sessionId: sessionId,
          attemptId: attemptId,
        )) {
          break;
        }
        _cancelInstallTimeoutTimer();
        final currentInstalled = await _nativeBridge.getInstalledAppInfo();
        final currentSettings = await loadSettings();
        int? expectedVersionCode =
            currentSettings.pendingVersionCode ??
            state.availableManifest?.versionCode;
        if (expectedVersionCode == null) {
          final pendingRow =
              await (_db.select(_db.appSettings)..where(
                    (s) => s.key.equals(_settingPendingUpdateVersionCode),
                  ))
                  .getSingleOrNull();
          expectedVersionCode = int.tryParse(pendingRow?.value.trim() ?? '');
        }

        if (expectedVersionCode == null ||
            expectedVersionCode <= 0 ||
            expectedVersionCode <=
                currentSettings.highestInstalledVersionCode) {
          final msg =
              'Missing or invalid expected versionCode ($expectedVersionCode) '
              'for post-install verification.';
          await saveSettings(
            currentSettings.copyWith(clearPendingInstallSession: true),
          );
          _emit(
            state.copyWith(
              stage: UpdateStage.error,
              errorCode: 'install_version_mismatch',
              errorMessage: msg,
              diagnosticError: _buildUpdateDiagnostic(
                code: 'install_version_mismatch',
                message: msg,
                phase: 'post_install_verify',
                stateCode: 'postInstallVersionMismatch',
              ),
              clearActiveInstallSession: true,
            ),
          );
          break;
        }

        if (currentInstalled == null ||
            currentInstalled.packageId.isEmpty ||
            currentInstalled.packageId != UpdatePublicKey.expectedPackageId) {
          final msg =
              'Installed package ID "${currentInstalled?.packageId ?? ''}" '
              'does not match "${UpdatePublicKey.expectedPackageId}".';
          await saveSettings(
            currentSettings.copyWith(clearPendingInstallSession: true),
          );
          _emit(
            state.copyWith(
              stage: UpdateStage.error,
              errorCode: 'wrong_package_id',
              errorMessage: msg,
              diagnosticError: _buildUpdateDiagnostic(
                code: 'wrong_package_id',
                message: msg,
                phase: 'post_install_verify',
                stateCode: 'postInstallPackageMismatch',
              ),
              clearActiveInstallSession: true,
            ),
          );
          break;
        }

        if (currentInstalled.versionCode != expectedVersionCode) {
          final msg =
              'Installer reported success, but installed versionCode '
              '(${currentInstalled.versionCode}) does not match expected '
              '($expectedVersionCode).';
          await saveSettings(
            currentSettings.copyWith(clearPendingInstallSession: true),
          );
          _emit(
            state.copyWith(
              stage: UpdateStage.error,
              errorCode: 'install_version_mismatch',
              errorMessage: msg,
              diagnosticError: _buildUpdateDiagnostic(
                code: 'install_version_mismatch',
                message: msg,
                phase: 'post_install_verify',
                stateCode: 'postInstallVersionMismatch',
                extraContext: {
                  'installedVersionCode': currentInstalled.versionCode
                      .toString(),
                  'expectedVersionCode': expectedVersionCode.toString(),
                },
              ),
              clearActiveInstallSession: true,
            ),
          );
          break;
        }

        final installedCert = normalizeSha256(
          currentInstalled.signingCertSha256,
        );
        final expectedCert = normalizeSha256(
          currentSettings.trustedSigningCertSha256 ??
              state.installedInfo?.signingCertSha256 ??
              _trustedSigningCertFallback,
        );
        if (!_isValidSha256Hex(installedCert) ||
            !_isValidSha256Hex(expectedCert) ||
            !_constantTimeEquals(installedCert!, expectedCert!)) {
          const msg =
              'Installed APK signing certificate is missing or does not match the trusted certificate.';
          await saveSettings(
            currentSettings.copyWith(clearPendingInstallSession: true),
          );
          _emit(
            state.copyWith(
              stage: UpdateStage.error,
              errorCode: 'signing_cert_mismatch',
              errorMessage: msg,
              diagnosticError: _buildUpdateDiagnostic(
                code: 'signing_cert_mismatch',
                message: msg,
                phase: 'post_install_verify',
                stateCode: 'postInstallCertMismatch',
              ),
              clearActiveInstallSession: true,
            ),
          );
          break;
        }

        final dbHealthy = await verifyPostUpdateDatabaseIntegrity(
          clearPendingIfHealthy: false,
        );
        if (!dbHealthy) {
          await saveSettings(
            currentSettings.copyWith(clearPendingInstallSession: true),
          );
          _emit(state.copyWith(clearActiveInstallSession: true));
          break;
        }

        final existingApk = state.downloadedApkPath;
        if (existingApk != null && existingApk.isNotEmpty) {
          await _safeDeleteFile(File(existingApk));
        }

        await (_db.delete(
          _db.appSettings,
        )..where((s) => s.key.equals(_settingPendingUpdateVersionCode))).go();

        final now = DateTime.now().toUtc();
        final updatedSettings = currentSettings.copyWith(
          highestInstalledVersionCode: max(
            currentSettings.highestInstalledVersionCode,
            currentInstalled.versionCode,
          ),
          trustedSigningCertSha256: installedCert,
          lastInstalledAt: now,
          clearPendingVersionCode: true,
          clearPendingInstallSession: true,
        );
        await saveSettings(updatedSettings);
        _emit(
          state.copyWith(
            stage: UpdateStage.installed,
            settings: updatedSettings,
            installedInfo: currentInstalled,
            lastInstalledAt: now,
            clearDownloadedApkPath: true,
            clearAvailableManifest: true,
            clearError: true,
            clearActiveInstallSession: true,
          ),
        );
        break;

      case 'install_cancelled':
        if (_isStaleInstallEvent(
          eventType: type!,
          sessionId: sessionId,
          attemptId: attemptId,
        )) {
          break;
        }
        _cancelInstallTimeoutTimer();
        await saveSettings(
          state.settings.copyWith(clearPendingInstallSession: true),
        );
        final cancelMessage = nativeStatusMessage ?? 'Installation cancelled.';
        final cancelDiagnostic = PackageInstallerStatusMapper.fromNativeStatus(
          nativeStatusCode ?? PackageInstallerStatusMapper.statusFailureAborted,
          androidSdkInt: androidSdkInt,
          nativeMessage: cancelMessage,
          phase: phase,
          sessionId: sessionId ?? state.activeInstallSessionId,
          attemptId: attemptId ?? state.activeInstallAttemptId,
        );
        _emit(
          state.copyWith(
            stage: UpdateStage.cancelled,
            errorCode: 'install_cancelled',
            errorMessage: cancelMessage,
            diagnosticError: cancelDiagnostic,
            clearActiveInstallSession: true,
          ),
        );
        break;

      case 'install_failed':
        if (_isStaleInstallEvent(
          eventType: type!,
          sessionId: sessionId,
          attemptId: attemptId,
        )) {
          break;
        }
        _cancelInstallTimeoutTimer();
        await saveSettings(
          state.settings.copyWith(clearPendingInstallSession: true),
        );
        final diagnostic = PackageInstallerStatusMapper.fromNativeStatus(
          nativeStatusCode,
          androidSdkInt: androidSdkInt,
          nativeMessage: nativeStatusMessage,
          phase: phase,
          sessionId: sessionId ?? state.activeInstallSessionId,
          attemptId: attemptId ?? state.activeInstallAttemptId,
        );
        final displayMessage = nativeStatusMessage ?? diagnostic.technicalCause;
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: diagnostic.errorCode,
            errorMessage: displayMessage,
            diagnosticError: diagnostic,
            clearActiveInstallSession: true,
          ),
        );
        await _notificationService.showUpdateFailedNotification(
          isArabic: _isArabic(),
          reason: displayMessage,
        );
        break;
    }
  }

  /// Verifies SQLite integrity, foreign key consistency, and schema migration
  /// state after an update without ever overwriting or deleting the active DB.
  ///
  /// When [clearPendingIfHealthy] is true, any pending DB marker is cleared on
  /// a healthy DB, but `lastInstalledAt` and `highestInstalledVersionCode` are
  /// only advanced when the currently installed package/version matches the
  /// pending version code.
  Future<bool> verifyPostUpdateDatabaseIntegrity({
    bool clearPendingIfHealthy = true,
  }) async {
    try {
      final integrityRows = await _db
          .customSelect('PRAGMA integrity_check')
          .get();
      final integrityOk =
          integrityRows.isNotEmpty &&
          integrityRows.first.data.values.first?.toString().toLowerCase() ==
              'ok';

      final fkRows = await _db.customSelect('PRAGMA foreign_key_check').get();
      final fkOk = fkRows.isEmpty;

      final migrationRow = await (_db.select(
        _db.databaseMigrations,
      )..where((m) => m.version.equals(_db.schemaVersion))).getSingleOrNull();
      final migrationOk = migrationRow != null;

      final isHealthy = integrityOk && fkOk && migrationOk;

      if (isHealthy) {
        if (clearPendingIfHealthy) {
          final pending =
              await (_db.select(_db.appSettings)..where(
                    (s) => s.key.equals(_settingPendingUpdateVersionCode),
                  ))
                  .getSingleOrNull();
          if (pending != null) {
            final pendingVersionCode = int.tryParse(pending.value.trim());
            final currentSettings = await loadSettings();
            final currentInstalled = await _nativeBridge.getInstalledAppInfo();
            await (_db.delete(
                  _db.appSettings,
                )..where((s) => s.key.equals(_settingPendingUpdateVersionCode)))
                .go();

            final versionMatches =
                pendingVersionCode != null &&
                pendingVersionCode >
                    currentSettings.highestInstalledVersionCode &&
                currentInstalled != null &&
                currentInstalled.packageId ==
                    UpdatePublicKey.expectedPackageId &&
                currentInstalled.versionCode == pendingVersionCode;

            if (versionMatches) {
              final installedCert = normalizeSha256(
                currentInstalled.signingCertSha256,
              );
              final expectedCert = normalizeSha256(
                currentSettings.trustedSigningCertSha256 ??
                    state.installedInfo?.signingCertSha256 ??
                    _trustedSigningCertFallback,
              );
              if (!_isValidSha256Hex(installedCert) ||
                  !_isValidSha256Hex(expectedCert) ||
                  !_constantTimeEquals(installedCert!, expectedCert!)) {
                const msg =
                    'Post-update signing certificate is missing or does not match the trusted certificate.';
                await saveSettings(
                  currentSettings.copyWith(clearPendingInstallSession: true),
                );
                _emit(
                  state.copyWith(
                    stage: UpdateStage.error,
                    errorCode: 'signing_cert_mismatch',
                    errorMessage: msg,
                    diagnosticError: _buildUpdateDiagnostic(
                      code: 'signing_cert_mismatch',
                      message: msg,
                      phase: 'post_install_verify',
                      stateCode: 'postInstallCertMismatch',
                    ),
                    clearActiveInstallSession: true,
                  ),
                );
                return false;
              }

              final now = DateTime.now().toUtc();
              final updated = currentSettings.copyWith(
                highestInstalledVersionCode: max(
                  currentSettings.highestInstalledVersionCode,
                  currentInstalled.versionCode,
                ),
                trustedSigningCertSha256: installedCert,
                lastInstalledAt: now,
                clearPendingVersionCode: true,
                clearPendingInstallSession: true,
              );
              await saveSettings(updated);
              _emit(
                state.copyWith(
                  stage: UpdateStage.installed,
                  settings: updated,
                  installedInfo: currentInstalled,
                  lastInstalledAt: now,
                  clearError: true,
                  clearActiveInstallSession: true,
                ),
              );
            }
          }
        }
      } else {
        const msg =
            'Post-update database integrity verification detected an issue.';
        _emit(
          state.copyWith(
            stage: UpdateStage.error,
            errorCode: 'db_integrity_failed',
            errorMessage: msg,
            diagnosticError: _buildUpdateDiagnostic(
              code: 'db_integrity_failed',
              message: msg,
              phase: 'post_install_db_integrity',
              stateCode: 'postInstallDbIntegrityFailed',
            ),
            clearActiveInstallSession: true,
          ),
        );
      }
      return isHealthy;
    } catch (e) {
      _emit(
        state.copyWith(
          stage: UpdateStage.error,
          errorCode: 'db_integrity_error',
          errorMessage: e.toString(),
          diagnosticError: _buildUpdateDiagnostic(
            code: 'db_integrity_error',
            message: e.toString(),
            phase: 'post_install_db_integrity',
            stateCode: 'postInstallDbIntegrityError',
          ),
          clearActiveInstallSession: true,
        ),
      );
      return false;
    }
  }

  /// Current known Wi-Fi fingerprint from last refresh/event.
  String? get lastWifiFingerprint => _lastWifiFingerprint;

  // ---------------------------------------------------------------------------
  // Paths & Cleanup Helpers
  // ---------------------------------------------------------------------------

  Future<Directory> _getDownloadDir() async {
    if (_downloadDirOverride != null) return _downloadDirOverride;
    final supportDir = await getApplicationSupportDirectory();
    return Directory(p.join(supportDir.path, 'lan_updates'));
  }

  Future<Directory> _getPreUpdateBackupDir() async {
    if (_preUpdateBackupDirOverride != null) {
      return _preUpdateBackupDirOverride;
    }
    final supportDir = await getApplicationSupportDirectory();
    return Directory(p.join(supportDir.path, 'pre_update_backups'));
  }

  Future<void> _safeCloseSink(IOSink? sink) async {
    if (sink == null) return;
    try {
      await sink.close();
    } catch (_) {
      // Ignore close failures during cleanup.
    }
  }

  Future<void> _safeDeleteFile(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Ignore cleanup failures.
    }
  }
}

class _DigestAccumulator implements Sink<crypto.Digest> {
  crypto.Digest? digest;

  @override
  void add(crypto.Digest data) {
    digest = data;
  }

  @override
  void close() {}
}
