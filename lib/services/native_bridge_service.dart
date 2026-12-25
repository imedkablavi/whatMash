import 'dart:async';

import 'package:flutter/services.dart';

import '../core/updates/update_models.dart';

class RawBankEvent {
  const RawBankEvent({
    required this.sourceType,
    required this.senderIdentifier,
    required this.text,
    required this.receivedAt,
  });

  factory RawBankEvent.fromMap(Map<dynamic, dynamic> map) {
    final source = (map['sourceType'] ?? map['source'] ?? 'notification')
        .toString()
        .trim()
        .toLowerCase();
    final sender =
        (map['senderIdentifier'] ?? map['sender'] ?? map['packageName'] ?? '')
            .toString()
            .trim();
    final text = (map['textSnippet'] ?? map['text'] ?? map['body'] ?? '')
        .toString();
    final rawTs = map['receivedAtMs'] ?? map['receivedAt'] ?? map['timestamp'];
    DateTime receivedAt;
    if (rawTs is int) {
      receivedAt = DateTime.fromMillisecondsSinceEpoch(rawTs);
    } else if (rawTs is num) {
      receivedAt = DateTime.fromMillisecondsSinceEpoch(rawTs.toInt());
    } else if (rawTs is String) {
      receivedAt = DateTime.tryParse(rawTs) ?? DateTime.now();
    } else {
      receivedAt = DateTime.now();
    }

    return RawBankEvent(
      sourceType: source == 'sms' ? 'sms' : 'notification',
      senderIdentifier: sender,
      text: text,
      receivedAt: receivedAt,
    );
  }

  final String sourceType;
  final String senderIdentifier;
  final String text;
  final DateTime receivedAt;
}

class NativeBridgeService {
  NativeBridgeService({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    EventChannel? navigationEventChannel,
    EventChannel? updateEventChannel,
  }) : _methodChannel =
           methodChannel ?? const MethodChannel('com.whatmash.app/native'),
       _eventChannel =
           eventChannel ?? const EventChannel('com.whatmash.app/bank_events'),
       _navigationEventChannel =
           navigationEventChannel ??
           const EventChannel('com.whatmash.app/navigation'),
       _updateEventChannel =
           updateEventChannel ??
           const EventChannel('com.whatmash.app/update_events');

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final EventChannel _navigationEventChannel;
  final EventChannel _updateEventChannel;

  Stream<RawBankEvent>? _bankEventsStream;
  Stream<String>? _navigationRouteStream;
  Stream<Map<dynamic, dynamic>>? _updateEventsStream;

  Future<String> getDeviceTimezone() async {
    try {
      final tz = await _methodChannel.invokeMethod<String>('getDeviceTimezone');
      if (tz != null && tz.trim().isNotEmpty) {
        return tz.trim();
      }
      return 'UTC';
    } on MissingPluginException {
      return 'UTC';
    } on PlatformException {
      return 'UTC';
    }
  }

  Future<bool> isSmsPermissionGranted() async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'isSmsPermissionGranted',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> requestSmsPermission() async {
    try {
      return await _methodChannel.invokeMethod<bool>('requestSmsPermission') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> isNotificationListenerEnabled() async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'isNotificationListenerEnabled',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> openNotificationListenerSettings() async {
    try {
      await _methodChannel.invokeMethod<void>(
        'openNotificationListenerSettings',
      );
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> openAppSettings() async {
    try {
      await _methodChannel.invokeMethod<void>('openAppSettings');
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> isNotificationPermissionGranted() async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'isNotificationPermissionGranted',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> requestNotificationPermission() async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'requestNotificationPermission',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> canScheduleExactAlarms() async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'canScheduleExactAlarms',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> openExactAlarmSettings() async {
    try {
      await _methodChannel.invokeMethod<void>('openExactAlarmSettings');
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<int> getAndroidSdkInt() async {
    try {
      return await _methodChannel.invokeMethod<int>('getAndroidSdkInt') ?? 0;
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
    }
  }

  Future<bool> syncMonitoringConfig({
    required bool smsEnabled,
    required bool notificationEnabled,
    required List<String> allowedSmsSenders,
    required List<String> allowedNotificationPackages,
  }) async {
    try {
      await _methodChannel.invokeMethod<void>('syncMonitoringConfig', {
        'smsEnabled': smsEnabled,
        'notificationEnabled': notificationEnabled,
        'smsSenders': allowedSmsSenders,
        'packages': allowedNotificationPackages,
      });
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<List<RawBankEvent>> drainPendingBankEvents() async {
    try {
      final raw = await _methodChannel.invokeMethod<List<dynamic>>(
        'drainPendingBankEvents',
      );
      if (raw == null || raw.isEmpty) return const [];
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map(RawBankEvent.fromMap)
          .where((e) => e.text.trim().isNotEmpty)
          .toList();
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  Future<bool> updateWidgetSnapshot(Map<String, dynamic> snapshot) async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'updateWidgetSnapshot',
            snapshot,
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<String?> consumeInitialRoute() async {
    try {
      final route = await _methodChannel.invokeMethod<String>(
        'consumeInitialRoute',
      );
      if (route == null || route.trim().isEmpty) return null;
      return route.trim();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Stream<String> get navigationRouteStream {
    return _navigationRouteStream ??= _navigationEventChannel
        .receiveBroadcastStream()
        .where((event) => event is String)
        .map((event) => (event as String).trim())
        .where((route) => route.isNotEmpty)
        .handleError((Object _) {
          // Ignore platform/missing plugin errors gracefully.
        });
  }

  Stream<RawBankEvent> get bankEventsStream {
    return _bankEventsStream ??= _eventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => RawBankEvent.fromMap(event as Map<dynamic, dynamic>))
        .handleError((Object _) {
          // Ignore platform/missing plugin errors gracefully.
        });
  }

  // ---------------------------------------------------------------------------
  // Secure LAN Auto-Update Bridge (v1.2.0+)
  // ---------------------------------------------------------------------------

  Future<InstalledAppInfo?> getInstalledAppInfo() async {
    try {
      final raw = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        'getInstalledAppInfo',
      );
      if (raw == null) return null;
      return InstalledAppInfo.fromMap(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<bool> isOnWifi() async {
    try {
      return await _methodChannel.invokeMethod<bool>('isOnWifi') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<String?> getWifiNetworkFingerprint() async {
    try {
      final fp = await _methodChannel.invokeMethod<String>(
        'getWifiNetworkFingerprint',
      );
      if (fp == null || fp.trim().isEmpty) return null;
      return fp.trim();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<int> getAvailableStorageBytes() async {
    try {
      return await _methodChannel.invokeMethod<int>(
            'getAvailableStorageBytes',
          ) ??
          0;
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
    }
  }

  Future<bool> isLocalNetworkPermissionGranted() async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'isLocalNetworkPermissionGranted',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> requestLocalNetworkPermission() async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'requestLocalNetworkPermission',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> startLanDiscovery({int timeoutMs = 10000}) async {
    try {
      return await _methodChannel.invokeMethod<bool>('startLanDiscovery', {
            'timeoutMs': timeoutMs,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> stopLanDiscovery() async {
    try {
      return await _methodChannel.invokeMethod<bool>('stopLanDiscovery') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<ApkVerificationResult> verifyDownloadedApk(String apkPath) async {
    try {
      final raw = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        'verifyDownloadedApk',
        {'apkPath': apkPath},
      );
      if (raw == null) {
        return const ApkVerificationResult(
          valid: false,
          errorCode: 'verification_unavailable',
          errorMessage: 'Native APK verification returned no result.',
        );
      }
      return ApkVerificationResult.fromMap(raw);
    } on MissingPluginException {
      return const ApkVerificationResult(
        valid: false,
        errorCode: 'missing_plugin',
        errorMessage: 'Native APK verification plugin unavailable.',
      );
    } on PlatformException catch (e) {
      return ApkVerificationResult(
        valid: false,
        errorCode: e.code,
        errorMessage: e.message ?? 'Native APK verification failed.',
      );
    }
  }

  Future<bool> canRequestPackageInstalls() async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'canRequestPackageInstalls',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> openUnknownSourcesSettings() async {
    try {
      return await _methodChannel.invokeMethod<bool>(
            'openUnknownSourcesSettings',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> installApk({
    required String apkPath,
    required String versionName,
  }) async {
    try {
      return await _methodChannel.invokeMethod<bool>('installApk', {
            'apkPath': apkPath,
            'versionName': versionName,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Stream<Map<dynamic, dynamic>> get updateEventsStream {
    return _updateEventsStream ??= _updateEventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => event as Map<dynamic, dynamic>)
        .handleError((Object _) {
          // Ignore platform/missing plugin errors gracefully.
        });
  }

  // ---------------------------------------------------------------------------
  // Receipt Camera & Thumbnail Bridge
  // ---------------------------------------------------------------------------

  Future<String?> captureReceiptPhoto() async {
    try {
      final path = await _methodChannel.invokeMethod<String>(
        'captureReceiptPhoto',
      );
      if (path == null || path.trim().isEmpty) return null;
      return path.trim();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<bool> generateImageThumbnail({
    required String sourcePath,
    required String outputPath,
    int maxDim = 320,
  }) async {
    try {
      return await _methodChannel.invokeMethod<bool>('generateImageThumbnail', {
            'sourcePath': sourcePath,
            'outputPath': outputPath,
            'maxDim': maxDim,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
