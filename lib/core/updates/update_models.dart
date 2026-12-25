import 'dart:io';

import '../errors/diagnostic_error.dart';

enum UpdateChannel {
  lanDev('lan_dev'),
  manual('manual'),
  disabled('disabled');

  const UpdateChannel(this.wireValue);

  final String wireValue;

  static UpdateChannel fromWire(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'lan_dev' => UpdateChannel.lanDev,
      'manual' => UpdateChannel.manual,
      _ => UpdateChannel.disabled,
    };
  }
}

enum UpdateStage {
  idle,
  discovering,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  installing,
  installed,
  cancelled,
  error,
}

class UpdateManifest {
  const UpdateManifest({
    required this.packageId,
    required this.versionName,
    required this.versionCode,
    required this.apkFilename,
    required this.apkEndpoint,
    required this.apkFileSize,
    required this.sha256,
    required this.minCompatibleVersionCode,
    required this.dbSchemaVersion,
    required this.releaseDate,
    required this.changelog,
    required this.channel,
    required this.signatureAlgorithm,
    required this.signature,
  });

  factory UpdateManifest.fromJson(Map<String, dynamic> json) {
    int requireInt(String key) {
      final value = json[key];
      if (value is int) return value;
      throw FormatException('Manifest field "$key" must be an integer.');
    }

    String requireString(String key) {
      final value = json[key];
      if (value is String) return value;
      throw FormatException('Manifest field "$key" must be a string.');
    }

    return UpdateManifest(
      packageId: requireString('packageId'),
      versionName: requireString('versionName'),
      versionCode: requireInt('versionCode'),
      apkFilename: requireString('apkFilename'),
      apkEndpoint: requireString('apkEndpoint'),
      apkFileSize: requireInt('apkFileSize'),
      sha256: requireString('sha256'),
      minCompatibleVersionCode: requireInt('minCompatibleVersionCode'),
      dbSchemaVersion: requireInt('dbSchemaVersion'),
      releaseDate: requireString('releaseDate'),
      changelog: requireString('changelog'),
      channel: requireString('channel'),
      signatureAlgorithm: requireString('signatureAlgorithm'),
      signature: requireString('signature'),
    );
  }

  final String packageId;
  final String versionName;
  final int versionCode;
  final String apkFilename;
  final String apkEndpoint;
  final int apkFileSize;
  final String sha256;
  final int minCompatibleVersionCode;
  final int dbSchemaVersion;
  final String releaseDate;
  final String changelog;
  final String channel;
  final String signatureAlgorithm;
  final String signature;

  /// Payload map matching scripts/lan-update-server/sign-manifest.mjs verbatim.
  Map<String, dynamic> toSignedPayloadMap() => <String, dynamic>{
    'apkEndpoint': apkEndpoint,
    'apkFileSize': apkFileSize,
    'apkFilename': apkFilename,
    'channel': channel,
    'changelog': changelog,
    'dbSchemaVersion': dbSchemaVersion,
    'minCompatibleVersionCode': minCompatibleVersionCode,
    'packageId': packageId,
    'releaseDate': releaseDate,
    'sha256': sha256,
    'versionCode': versionCode,
    'versionName': versionName,
  };

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...toSignedPayloadMap(),
    'signatureAlgorithm': signatureAlgorithm,
    'signature': signature,
  };
}

class DiscoveredUpdateServer {
  const DiscoveredUpdateServer({
    required this.serviceName,
    required this.host,
    required this.port,
    required this.protocol,
    required this.packageId,
    required this.channel,
    this.certPinSha256,
    this.versionCode,
    this.versionName,
  });

  factory DiscoveredUpdateServer.fromEventMap(Map<dynamic, dynamic> map) {
    final rawPort = map['port'];
    final port = rawPort is int
        ? rawPort
        : (rawPort is num
              ? rawPort.toInt()
              : int.tryParse(rawPort?.toString() ?? '') ?? 0);

    final rawCode = map['versionCode'];
    final versionCode = rawCode is int
        ? rawCode
        : (rawCode is num
              ? rawCode.toInt()
              : int.tryParse(rawCode?.toString() ?? ''));

    final rawPin = map['certPinSha256']?.toString().trim();
    final protocolRaw = (map['protocol'] ?? 'https')
        .toString()
        .trim()
        .toLowerCase();

    return DiscoveredUpdateServer(
      serviceName: (map['serviceName'] ?? '').toString().trim(),
      host: (map['host'] ?? '').toString().trim(),
      port: port,
      protocol: protocolRaw == 'http' ? 'http' : 'https',
      packageId: (map['packageId'] ?? '').toString().trim(),
      channel: (map['channel'] ?? '').toString().trim(),
      certPinSha256: (rawPin != null && rawPin.isNotEmpty) ? rawPin : null,
      versionCode: versionCode,
      versionName: map['versionName']?.toString().trim(),
    );
  }

  final String serviceName;
  final String host;
  final int port;
  final String protocol;
  final String packageId;
  final String channel;
  final String? certPinSha256;
  final int? versionCode;
  final String? versionName;

  String get baseUrl {
    final cleanHost = host.trim();
    final formattedHost = cleanHost.contains(':') && !cleanHost.startsWith('[')
        ? '[$cleanHost]'
        : cleanHost;
    return '$protocol://$formattedHost:$port';
  }
}

class InstalledAppInfo {
  const InstalledAppInfo({
    required this.packageId,
    required this.versionName,
    required this.versionCode,
    this.signingCertSha256,
  });

  factory InstalledAppInfo.fromMap(Map<dynamic, dynamic> map) {
    final rawCode = map['versionCode'];
    final versionCode = rawCode is int
        ? rawCode
        : (rawCode is num
              ? rawCode.toInt()
              : int.tryParse(rawCode?.toString() ?? '') ?? 0);
    final rawCert = map['signingCertSha256']?.toString().trim();

    return InstalledAppInfo(
      packageId: (map['packageId'] ?? '').toString().trim(),
      versionName: (map['versionName'] ?? '').toString().trim(),
      versionCode: versionCode,
      signingCertSha256: (rawCert != null && rawCert.isNotEmpty)
          ? rawCert
          : null,
    );
  }

  final String packageId;
  final String versionName;
  final int versionCode;
  final String? signingCertSha256;
}

class ApkVerificationResult {
  const ApkVerificationResult({
    required this.valid,
    this.packageId,
    this.versionName,
    this.versionCode,
    this.signingCertSha256,
    this.installedSigningCertSha256,
    this.errorCode,
    this.errorMessage,
  });

  factory ApkVerificationResult.fromMap(Map<dynamic, dynamic> map) {
    final rawCode = map['versionCode'];
    final versionCode = rawCode is int
        ? rawCode
        : (rawCode is num
              ? rawCode.toInt()
              : int.tryParse(rawCode?.toString() ?? ''));

    return ApkVerificationResult(
      valid: map['valid'] == true,
      packageId: map['packageId']?.toString().trim(),
      versionName: map['versionName']?.toString().trim(),
      versionCode: versionCode,
      signingCertSha256: map['signingCertSha256']?.toString().trim(),
      installedSigningCertSha256: map['installedSigningCertSha256']
          ?.toString()
          .trim(),
      errorCode: map['errorCode']?.toString().trim(),
      errorMessage: map['errorMessage']?.toString().trim(),
    );
  }

  final bool valid;
  final String? packageId;
  final String? versionName;
  final int? versionCode;
  final String? signingCertSha256;
  final String? installedSigningCertSha256;
  final String? errorCode;
  final String? errorMessage;
}

/// SHA-256 fingerprint of the production WhatMash release signing certificate.
/// Used ONLY as a legacy fallback when upgrading from versions that did not yet
/// persist `trustedSigningCertSha256` (e.g., `2.1.0+7`).
const String kDefaultReleaseSigningCertSha256 =
    '2ebe242a500eb752a3f88fbe221540a694a1d1508b61d352ad8607f1bb9ccfc7';

class LanUpdateSettings {
  const LanUpdateSettings({
    this.channel = UpdateChannel.disabled,
    this.autoCheckOnOpen = false,
    this.autoDownloadOnWifi = false,
    this.manualHost,
    this.manualPort = 8443,
    this.manualUseHttp = false,
    this.manualCertPinSha256,
    this.lastCheckedAt,
    this.lastInstalledAt,
    @Deprecated(
      'Legacy field kept for backward compatibility only. '
      'Use highestInstalledVersionCode; manifest verification must NOT block '
      'retrying unfinished updates.',
    )
    this.highestVerifiedVersionCode = 0,
    this.highestInstalledVersionCode = 0,
    this.pendingVersionCode,
    this.pendingInstallAttemptId,
    this.pendingInstallSessionId,
    this.trustedSigningCertSha256,
    this.lastVerifiedApkSha256,
  });

  factory LanUpdateSettings.fromJson(Map<String, dynamic> json) {
    int parseInt(dynamic raw, int fallback) {
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      if (raw is String) return int.tryParse(raw) ?? fallback;
      return fallback;
    }

    int? parseNullableInt(dynamic raw) {
      if (raw == null) return null;
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      if (raw is String) return int.tryParse(raw);
      return null;
    }

    String? parseNullableString(dynamic raw) {
      if (raw is! String) return null;
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    DateTime? parseDate(dynamic raw) {
      if (raw is! String) return null;
      return DateTime.tryParse(raw);
    }

    String? parseSha256(dynamic raw) {
      if (raw is! String) return null;
      final normalized = raw
          .replaceAll(':', '')
          .replaceAll(' ', '')
          .trim()
          .toLowerCase();
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(normalized)) return null;
      return normalized;
    }

    final rawPort = parseInt(json['manualPort'], 8443);
    final rawHighestVerified = parseInt(json['highestVerifiedVersionCode'], 0);
    final rawHighestInstalled = parseInt(
      json['highestInstalledVersionCode'],
      0,
    );
    final normalizedHighestInstalled = rawHighestInstalled < 0
        ? 0
        : rawHighestInstalled;
    final rawPending = parseNullableInt(json['pendingVersionCode']);
    final normalizedPending =
        (rawPending != null &&
            rawPending > 0 &&
            rawPending > normalizedHighestInstalled)
        ? rawPending
        : null;
    final rawPendingSessionId = parseNullableInt(
      json['pendingInstallSessionId'],
    );
    final normalizedPendingSessionId =
        (rawPendingSessionId != null && rawPendingSessionId >= 0)
        ? rawPendingSessionId
        : null;

    return LanUpdateSettings(
      channel: UpdateChannel.fromWire(json['channel']?.toString()),
      autoCheckOnOpen: json['autoCheckOnOpen'] == true,
      autoDownloadOnWifi: json['autoDownloadOnWifi'] == true,
      manualHost: parseNullableString(json['manualHost']),
      manualPort: (rawPort > 0 && rawPort <= 65535) ? rawPort : 8443,
      manualUseHttp: json['manualUseHttp'] == true,
      manualCertPinSha256: parseNullableString(json['manualCertPinSha256']),
      lastCheckedAt: parseDate(json['lastCheckedAt']),
      lastInstalledAt: parseDate(json['lastInstalledAt']),
      highestVerifiedVersionCode: rawHighestVerified < 0
          ? 0
          : rawHighestVerified,
      highestInstalledVersionCode: normalizedHighestInstalled,
      pendingVersionCode: normalizedPending,
      pendingInstallAttemptId: parseNullableString(
        json['pendingInstallAttemptId'],
      ),
      pendingInstallSessionId: normalizedPendingSessionId,
      trustedSigningCertSha256: parseSha256(json['trustedSigningCertSha256']),
      lastVerifiedApkSha256: parseNullableString(json['lastVerifiedApkSha256']),
    );
  }

  final UpdateChannel channel;
  final bool autoCheckOnOpen;
  final bool autoDownloadOnWifi;
  final String? manualHost;
  final int manualPort;
  final bool manualUseHttp;
  final String? manualCertPinSha256;
  final DateTime? lastCheckedAt;
  final DateTime? lastInstalledAt;

  /// Deprecated/legacy field kept for backward compatibility only.
  /// It is NOT used to block retrying unfinished updates.
  final int highestVerifiedVersionCode;

  /// Highest versionCode that has actually been verified as installed after
  /// install_success checks (package ID, version match, signing cert, DB health).
  final int highestInstalledVersionCode;

  /// VersionCode of an update whose manifest/download is pending installation.
  /// Does not block retrying the same release if download or install fails.
  final int? pendingVersionCode;

  /// Persisted attempt correlation ID for the currently active installer launch.
  final String? pendingInstallAttemptId;

  /// Persisted Android PackageInstaller session ID for the active launch.
  final int? pendingInstallSessionId;

  /// Persisted SHA-256 hex digest of the trusted installed app signing certificate.
  final String? trustedSigningCertSha256;

  /// SHA-256 hex digest of the most recently downloaded and verified APK.
  final String? lastVerifiedApkSha256;

  bool get hasManualServer =>
      manualHost != null &&
      manualHost!.trim().isNotEmpty &&
      manualPort > 0 &&
      manualPort <= 65535;

  String? get manualBaseUrl {
    if (!hasManualServer) return null;
    final cleanHost = manualHost!.trim();
    final formattedHost = cleanHost.contains(':') && !cleanHost.startsWith('[')
        ? '[$cleanHost]'
        : cleanHost;
    final scheme = manualUseHttp ? 'http' : 'https';
    return '$scheme://$formattedHost:$manualPort';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'channel': channel.wireValue,
    'autoCheckOnOpen': autoCheckOnOpen,
    'autoDownloadOnWifi': autoDownloadOnWifi,
    'manualHost': manualHost,
    'manualPort': manualPort,
    'manualUseHttp': manualUseHttp,
    'manualCertPinSha256': manualCertPinSha256,
    'lastCheckedAt': lastCheckedAt?.toUtc().toIso8601String(),
    'lastInstalledAt': lastInstalledAt?.toUtc().toIso8601String(),
    'highestVerifiedVersionCode': highestVerifiedVersionCode,
    'highestInstalledVersionCode': highestInstalledVersionCode,
    'pendingVersionCode': pendingVersionCode,
    'pendingInstallAttemptId': pendingInstallAttemptId,
    'pendingInstallSessionId': pendingInstallSessionId,
    'trustedSigningCertSha256': trustedSigningCertSha256,
    'lastVerifiedApkSha256': lastVerifiedApkSha256,
  };

  LanUpdateSettings copyWith({
    UpdateChannel? channel,
    bool? autoCheckOnOpen,
    bool? autoDownloadOnWifi,
    String? manualHost,
    bool clearManualServer = false,
    int? manualPort,
    bool? manualUseHttp,
    String? manualCertPinSha256,
    bool clearManualCertPin = false,
    DateTime? lastCheckedAt,
    bool clearLastCheckedAt = false,
    DateTime? lastInstalledAt,
    bool clearLastInstalledAt = false,
    int? highestVerifiedVersionCode,
    int? highestInstalledVersionCode,
    int? pendingVersionCode,
    bool clearPendingVersionCode = false,
    String? pendingInstallAttemptId,
    int? pendingInstallSessionId,
    bool clearPendingInstallSession = false,
    String? trustedSigningCertSha256,
    bool clearTrustedSigningCertSha256 = false,
    String? lastVerifiedApkSha256,
    bool clearLastVerifiedApkSha256 = false,
  }) {
    return LanUpdateSettings(
      channel: channel ?? this.channel,
      autoCheckOnOpen: autoCheckOnOpen ?? this.autoCheckOnOpen,
      autoDownloadOnWifi: autoDownloadOnWifi ?? this.autoDownloadOnWifi,
      manualHost: clearManualServer ? null : (manualHost ?? this.manualHost),
      manualPort: clearManualServer ? 8443 : (manualPort ?? this.manualPort),
      manualUseHttp: clearManualServer
          ? false
          : (manualUseHttp ?? this.manualUseHttp),
      manualCertPinSha256: (clearManualServer || clearManualCertPin)
          ? null
          : (manualCertPinSha256 ?? this.manualCertPinSha256),
      lastCheckedAt: clearLastCheckedAt
          ? null
          : (lastCheckedAt ?? this.lastCheckedAt),
      lastInstalledAt: clearLastInstalledAt
          ? null
          : (lastInstalledAt ?? this.lastInstalledAt),
      highestVerifiedVersionCode:
          highestVerifiedVersionCode ?? this.highestVerifiedVersionCode,
      highestInstalledVersionCode:
          highestInstalledVersionCode ?? this.highestInstalledVersionCode,
      pendingVersionCode: clearPendingVersionCode
          ? null
          : (pendingVersionCode ?? this.pendingVersionCode),
      pendingInstallAttemptId:
          (clearPendingVersionCode || clearPendingInstallSession)
          ? null
          : (pendingInstallAttemptId ?? this.pendingInstallAttemptId),
      pendingInstallSessionId:
          (clearPendingVersionCode || clearPendingInstallSession)
          ? null
          : (pendingInstallSessionId ?? this.pendingInstallSessionId),
      trustedSigningCertSha256: clearTrustedSigningCertSha256
          ? null
          : (trustedSigningCertSha256 ?? this.trustedSigningCertSha256),
      lastVerifiedApkSha256: clearLastVerifiedApkSha256
          ? null
          : (lastVerifiedApkSha256 ?? this.lastVerifiedApkSha256),
    );
  }
}

class LanUpdateState {
  const LanUpdateState({
    this.stage = UpdateStage.idle,
    this.settings = const LanUpdateSettings(),
    this.installedInfo,
    this.discoveredServer,
    this.availableManifest,
    this.downloadedApkPath,
    this.bytesReceived = 0,
    this.totalBytes = 0,
    this.errorMessage,
    this.errorCode,
    this.diagnosticError,
    this.activeInstallSessionId,
    this.activeInstallAttemptId,
    this.pendingUserAction = false,
    this.discoveryStatus,
    this.isOnWifi = false,
    this.lastCheckedAt,
    this.lastInstalledAt,
    this.needsInstallPermission = false,
    this.needsLocalNetworkPermission = false,
  });

  final UpdateStage stage;
  final LanUpdateSettings settings;
  final InstalledAppInfo? installedInfo;
  final DiscoveredUpdateServer? discoveredServer;
  final UpdateManifest? availableManifest;
  final String? downloadedApkPath;
  final int bytesReceived;
  final int totalBytes;
  final String? errorMessage;
  final String? errorCode;
  final AppDiagnosticError? diagnosticError;
  final int? activeInstallSessionId;
  final String? activeInstallAttemptId;
  final bool pendingUserAction;
  final String? discoveryStatus;
  final bool isOnWifi;
  final DateTime? lastCheckedAt;
  final DateTime? lastInstalledAt;
  final bool needsInstallPermission;
  final bool needsLocalNetworkPermission;

  double? get progress {
    if (totalBytes <= 0) return null;
    final ratio = bytesReceived / totalBytes;
    if (ratio < 0) return 0;
    if (ratio > 1) return 1;
    return ratio;
  }

  bool get isBusy =>
      stage == UpdateStage.discovering ||
      stage == UpdateStage.checking ||
      stage == UpdateStage.downloading ||
      stage == UpdateStage.verifying ||
      stage == UpdateStage.installing;

  LanUpdateState copyWith({
    UpdateStage? stage,
    LanUpdateSettings? settings,
    InstalledAppInfo? installedInfo,
    DiscoveredUpdateServer? discoveredServer,
    bool clearDiscoveredServer = false,
    UpdateManifest? availableManifest,
    bool clearAvailableManifest = false,
    String? downloadedApkPath,
    bool clearDownloadedApkPath = false,
    int? bytesReceived,
    int? totalBytes,
    String? errorMessage,
    bool clearError = false,
    String? errorCode,
    AppDiagnosticError? diagnosticError,
    bool clearDiagnosticError = false,
    int? activeInstallSessionId,
    String? activeInstallAttemptId,
    bool clearActiveInstallSession = false,
    bool? pendingUserAction,
    String? discoveryStatus,
    bool clearDiscoveryStatus = false,
    bool? isOnWifi,
    DateTime? lastCheckedAt,
    DateTime? lastInstalledAt,
    bool? needsInstallPermission,
    bool? needsLocalNetworkPermission,
  }) {
    return LanUpdateState(
      stage: stage ?? this.stage,
      settings: settings ?? this.settings,
      installedInfo: installedInfo ?? this.installedInfo,
      discoveredServer: clearDiscoveredServer
          ? null
          : (discoveredServer ?? this.discoveredServer),
      availableManifest: clearAvailableManifest
          ? null
          : (availableManifest ?? this.availableManifest),
      downloadedApkPath: clearDownloadedApkPath
          ? null
          : (downloadedApkPath ?? this.downloadedApkPath),
      bytesReceived: bytesReceived ?? this.bytesReceived,
      totalBytes: totalBytes ?? this.totalBytes,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      errorCode: clearError ? null : (errorCode ?? this.errorCode),
      diagnosticError: (clearError || clearDiagnosticError)
          ? diagnosticError
          : (diagnosticError ?? this.diagnosticError),
      activeInstallSessionId: clearActiveInstallSession
          ? null
          : (activeInstallSessionId ?? this.activeInstallSessionId),
      activeInstallAttemptId: clearActiveInstallSession
          ? null
          : (activeInstallAttemptId ?? this.activeInstallAttemptId),
      pendingUserAction: clearActiveInstallSession
          ? false
          : (pendingUserAction ?? this.pendingUserAction),
      discoveryStatus: clearDiscoveryStatus
          ? null
          : (discoveryStatus ?? this.discoveryStatus),
      isOnWifi: isOnWifi ?? this.isOnWifi,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      lastInstalledAt: lastInstalledAt ?? this.lastInstalledAt,
      needsInstallPermission:
          needsInstallPermission ?? this.needsInstallPermission,
      needsLocalNetworkPermission:
          needsLocalNetworkPermission ?? this.needsLocalNetworkPermission,
    );
  }
}

class ParsedLanEndpoint {
  const ParsedLanEndpoint({
    required this.host,
    required this.port,
    required this.useHttp,
  });

  final String host;
  final int port;
  final bool useHttp;

  String get protocol => useHttp ? 'http' : 'https';

  String get baseUrl {
    final formattedHost = host.contains(':') && !host.startsWith('[')
        ? '[$host]'
        : host;
    return '$protocol://$formattedHost:$port';
  }
}

class LanAddressValidator {
  LanAddressValidator._();

  static final RegExp _ipv4Regex = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

  /// Returns true ONLY for RFC-1918 IPv4 addresses, IPv6 link-local (fe80::/10),
  /// IPv6 ULA (fc00::/7), and loopback ONLY when [allowLoopback] is true.
  /// Public IPs, hostnames, and empty strings are always rejected.
  static bool isAllowedLanHost(String host, {bool allowLoopback = false}) {
    var clean = host.trim();
    if (clean.isEmpty) return false;

    if (clean.startsWith('[') && clean.endsWith(']')) {
      clean = clean.substring(1, clean.length - 1).trim();
    }
    if (clean.isEmpty) return false;

    // Strip IPv6 zone identifier (e.g. fe80::1%wlan0) if present.
    final zoneIndex = clean.indexOf('%');
    if (zoneIndex != -1) {
      clean = clean.substring(0, zoneIndex);
    }

    if (_ipv4Regex.hasMatch(clean)) {
      final parts = clean.split('.');
      final octets = <int>[];
      for (final part in parts) {
        if (part.length > 1 && part.startsWith('0')) return false;
        final value = int.tryParse(part);
        if (value == null || value < 0 || value > 255) return false;
        octets.add(value);
      }
      return _isAllowedIpv4Octets(
        octets[0],
        octets[1],
        allowLoopback: allowLoopback,
      );
    }

    // Reject hostnames before calling InternetAddress.tryParse.
    if (!clean.contains(':')) return false;

    final parsed = InternetAddress.tryParse(clean);
    if (parsed == null || parsed.type != InternetAddressType.IPv6) {
      return false;
    }

    final bytes = parsed.rawAddress;
    if (bytes.length != 16) return false;

    // Loopback ::1
    var isLoopback = bytes[15] == 1;
    if (isLoopback) {
      for (var i = 0; i < 15; i++) {
        if (bytes[i] != 0) {
          isLoopback = false;
          break;
        }
      }
    }
    if (isLoopback) return allowLoopback;

    // IPv4-mapped IPv6 ::ffff:a.b.c.d
    var isIpv4Mapped = bytes[10] == 0xff && bytes[11] == 0xff;
    if (isIpv4Mapped) {
      for (var i = 0; i < 10; i++) {
        if (bytes[i] != 0) {
          isIpv4Mapped = false;
          break;
        }
      }
    }
    if (isIpv4Mapped) {
      return _isAllowedIpv4Octets(
        bytes[12],
        bytes[13],
        allowLoopback: allowLoopback,
      );
    }

    // Link-local fe80::/10
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
      return true;
    }

    // Unique local address fc00::/7
    if ((bytes[0] & 0xfe) == 0xfc) {
      return true;
    }

    return false;
  }

  static bool _isAllowedIpv4Octets(
    int a,
    int b, {
    required bool allowLoopback,
  }) {
    if (a == 127) return allowLoopback;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    return false;
  }

  /// Parses a manual LAN server endpoint such as:
  /// - `192.168.1.108:8443`
  /// - `https://192.168.1.108:8443`
  /// - `http://192.168.1.108:8080`
  ///
  /// Rejects credentials-in-URL, non-http/https schemes, paths, query strings,
  /// fragments, invalid ports, and non-LAN hosts.
  static ParsedLanEndpoint? parseManualEndpoint(
    String input, {
    int defaultPort = 8443,
    bool allowLoopback = false,
  }) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;
    if (RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(trimmed)) return null;
    if (trimmed.contains('@')) return null;

    if (trimmed.contains('://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null) return null;

      final scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return null;
      if (uri.userInfo.isNotEmpty) return null;
      if (uri.hasQuery || uri.hasFragment) return null;
      if (uri.path.isNotEmpty && uri.path != '/') return null;

      final port = uri.hasPort ? uri.port : defaultPort;
      if (port < 1 || port > 65535) return null;

      var host = uri.host.trim();
      if (host.startsWith('[') && host.endsWith(']')) {
        host = host.substring(1, host.length - 1).trim();
      }
      if (!isAllowedLanHost(host, allowLoopback: allowLoopback)) return null;

      return ParsedLanEndpoint(
        host: host,
        port: port,
        useHttp: scheme == 'http',
      );
    }

    if (trimmed.contains('/') ||
        trimmed.contains('?') ||
        trimmed.contains('#')) {
      return null;
    }

    // Handle bare IPv6 literal without brackets/port.
    if (isAllowedLanHost(trimmed, allowLoopback: allowLoopback) &&
        trimmed.contains(':') &&
        !trimmed.startsWith('[')) {
      if (defaultPort < 1 || defaultPort > 65535) return null;
      return ParsedLanEndpoint(
        host: trimmed,
        port: defaultPort,
        useHttp: false,
      );
    }

    final uri = Uri.tryParse('https://$trimmed');
    if (uri == null) return null;
    if (uri.userInfo.isNotEmpty) return null;
    if (uri.hasQuery || uri.hasFragment) return null;
    if (uri.path.isNotEmpty) return null;

    final port = uri.hasPort ? uri.port : defaultPort;
    if (port < 1 || port > 65535) return null;

    var host = uri.host.trim();
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1).trim();
    }
    if (!isAllowedLanHost(host, allowLoopback: allowLoopback)) return null;

    return ParsedLanEndpoint(host: host, port: port, useHttp: false);
  }
}
