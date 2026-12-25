import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../core/diagnostics/ephemeral_tls_cert.dart';
import '../data/database/app_database.dart';
import 'balance_service.dart';

/// Immutable snapshot of the active LAN diagnostic session exposed to UI.
class DiagnosticSessionInfo {
  const DiagnosticSessionInfo({
    required this.sessionId,
    required this.host,
    required this.port,
    required this.certFingerprintSha256,
    required this.pairingSecret,
    required this.pairingUri,
    required this.expiresAt,
    required this.optInScopes,
    required this.connectedClientInfo,
    required this.isActive,
    required this.isPaired,
  });

  final String sessionId;
  final String host;
  final int port;
  final String certFingerprintSha256;

  /// One-time pairing secret; cleared to `''` as soon as a client pairs.
  final String pairingSecret;

  /// `whatmash-diag://v1?host=...&port=...&fp=...&sid=...&secret=...`;
  /// cleared to `''` once paired so the consumed secret is not re-displayed.
  final String pairingUri;

  final DateTime expiresAt;
  final Set<String> optInScopes;
  final String? connectedClientInfo;
  final bool isActive;
  final bool isPaired;

  DiagnosticSessionInfo copyWith({
    String? pairingSecret,
    String? pairingUri,
    String? connectedClientInfo,
    bool? isActive,
    bool? isPaired,
  }) {
    return DiagnosticSessionInfo(
      sessionId: sessionId,
      host: host,
      port: port,
      certFingerprintSha256: certFingerprintSha256,
      pairingSecret: pairingSecret ?? this.pairingSecret,
      pairingUri: pairingUri ?? this.pairingUri,
      expiresAt: expiresAt,
      optInScopes: optInScopes,
      connectedClientInfo: connectedClientInfo ?? this.connectedClientInfo,
      isActive: isActive ?? this.isActive,
      isPaired: isPaired ?? this.isPaired,
    );
  }
}

/// OFF-by-default, read-only, TLS-pinned, one-time-paired, rate-limited,
/// auto-expiring local HTTPS diagnostic server exposing strictly 11 allowlisted
/// non-PII diagnostic tools.
class LanDiagnosticService {
  LanDiagnosticService(
    this._db, {
    this._appVersion = defaultAppVersion,
    DateTime Function()? clock,
    this._maxRequestsPerWindow = defaultMaxRequestsPerWindow,
    this._rateLimitWindow = defaultRateLimitWindow,
    BalanceService? balanceService,
  }) : _clock = clock ?? DateTime.now,
       _balanceService = balanceService ?? BalanceService(_db);

  final AppDatabase _db;
  final BalanceService _balanceService;
  final String _appVersion;
  final DateTime Function() _clock;
  final int _maxRequestsPerWindow;
  final Duration _rateLimitWindow;

  static const String defaultAppVersion = '2.1.4+11';
  static const int defaultMaxRequestsPerWindow = 60;
  static const Duration defaultRateLimitWindow = Duration(seconds: 60);
  static const int _maxPairAttemptsPerWindow = 10;
  static const int _maxPairBodyBytes = 4096;
  static const Duration _maxSessionTtl = Duration(hours: 2);

  /// Opt-in scope allowing redacted sample import rows in
  /// `export_redacted_diagnostic_bundle`.
  static const String scopeIncludeRedactedImportSamples =
      'include_redacted_import_samples';

  static const Set<String> supportedOptInScopes = {
    scopeIncludeRedactedImportSamples,
  };

  /// Strictly allowlisted read-only diagnostic tool names (11 total).
  static const List<String> allowedTools = [
    'get_app_health',
    'get_app_version',
    'get_database_schema_status',
    'run_database_integrity_check',
    'get_migration_status',
    'get_entity_counts',
    'get_masked_account_summary',
    'get_latest_import_diagnostics',
    'validate_statement_balance_chain',
    'get_duplicate_detection_report',
    'export_redacted_diagnostic_bundle',
  ];

  static final Set<String> _allowedToolSet = allowedTools.toSet();

  static final RegExp _trailingDigitsOrAlnumRegex = RegExp(
    r'([A-Za-z0-9]{4})$',
  );
  static final RegExp _ibanRegex = RegExp(
    r'\b[A-Z]{2}[0-9]{2}[A-Z0-9]{10,30}\b',
    caseSensitive: false,
  );
  static final RegExp _emailRegex = RegExp(
    r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}',
  );
  static final RegExp _longDigitsRegex = RegExp(r'\d{4,}');

  /// Live session state for UI subscribers. Always `null` when stopped.
  final ValueNotifier<DiagnosticSessionInfo?> sessionNotifier =
      ValueNotifier<DiagnosticSessionInfo?>(null);

  DiagnosticSessionInfo? get currentSession => sessionNotifier.value;

  HttpServer? _server;
  Timer? _expiryTimer;
  DateTime? _sessionStartedAt;
  DateTime? _expiresAt;
  String? _sessionId;
  Uint8List? _pairingSecretBytes;
  bool _pairingConsumed = false;
  Uint8List? _sessionTokenHash;
  Set<String> _activeOptInScopes = const {};
  String? _connectedClientInfo;
  bool _disposed = false;
  bool _stopping = false;

  final Map<String, List<DateTime>> _toolRateWindows = {};
  final Map<String, List<DateTime>> _pairRateWindows = {};

  /// Starts a new ephemeral HTTPS diagnostic session.
  ///
  /// Throws [ArgumentError] if [ttl] is out of range, or if [bindAddress] is
  /// not an RFC-1918 LAN IPv4 address (or explicit `127.0.0.1` for local tests).
  Future<DiagnosticSessionInfo> startSession({
    Duration ttl = const Duration(minutes: 15),
    String? bindAddress,
    Set<String> optInScopes = const {},
  }) async {
    if (_disposed) {
      throw StateError('LanDiagnosticService has been disposed.');
    }
    if (ttl <= Duration.zero || ttl > _maxSessionTtl) {
      throw ArgumentError.value(
        ttl,
        'ttl',
        'Session TTL must be positive and at most ${_maxSessionTtl.inMinutes} minutes.',
      );
    }

    final resolvedIp = await _resolveBindAddress(bindAddress);
    final sanitizedScopes = optInScopes
        .where(supportedOptInScopes.contains)
        .toSet();

    // Ensure no previous listener stays bound.
    if (_server != null) {
      await stopSession(reason: 'replaced_by_new_session');
    }

    final cert = await EphemeralTlsCert.generate(
      ipAddress: resolvedIp,
      validity: ttl,
    );

    final securityContext = cert.toSecurityContext();
    final server = await HttpServer.bindSecure(resolvedIp, 0, securityContext);

    final now = _clock().toUtc();
    final expiresAt = now.add(ttl);
    final sessionId = _generateBase64UrlSecret(32);
    final pairingSecret = _generateBase64UrlSecret(32);
    final pairingUri = buildPairingUri(
      host: resolvedIp,
      port: server.port,
      certFingerprintSha256: cert.fingerprintSha256,
      sessionId: sessionId,
      pairingSecret: pairingSecret,
    );

    _server = server;
    _sessionStartedAt = now;
    _expiresAt = expiresAt;
    _sessionId = sessionId;
    _pairingSecretBytes = Uint8List.fromList(utf8.encode(pairingSecret));
    _pairingConsumed = false;
    _sessionTokenHash = null;
    _activeOptInScopes = Set.unmodifiable(sanitizedScopes);
    _connectedClientInfo = null;
    _toolRateWindows.clear();
    _pairRateWindows.clear();

    _expiryTimer = Timer(ttl, () {
      unawaited(stopSession(reason: 'expired'));
    });

    final info = DiagnosticSessionInfo(
      sessionId: sessionId,
      host: resolvedIp,
      port: server.port,
      certFingerprintSha256: cert.fingerprintSha256,
      pairingSecret: pairingSecret,
      pairingUri: pairingUri,
      expiresAt: expiresAt,
      optInScopes: _activeOptInScopes,
      connectedClientInfo: null,
      isActive: true,
      isPaired: false,
    );
    _emit(info);

    unawaited(_serveRequests(server, sessionId));

    await _logEvent(
      sessionId: sessionId,
      eventType: 'session_started',
      scope: _activeOptInScopes.isEmpty
          ? 'read_only'
          : 'read_only,${_activeOptInScopes.join(',')}',
      details: {
        'host': resolvedIp,
        'port': server.port,
        'ttlSeconds': ttl.inSeconds,
        'expiresAt': expiresAt.toIso8601String(),
        'certFingerprintPrefix': cert.fingerprintSha256.substring(0, 16),
      },
    );

    return info;
  }

  /// Stops and cleans up the active session, clearing all in-memory secrets.
  Future<void> stopSession({String reason = 'stopped_by_user'}) async {
    if (_stopping) return;
    _stopping = true;
    try {
      _expiryTimer?.cancel();
      _expiryTimer = null;

      final server = _server;
      final sessionId = _sessionId;
      final clientInfo = _connectedClientInfo;

      // Invalidate credentials immediately before awaiting server close.
      _server = null;
      _wipeBytes(_pairingSecretBytes);
      _pairingSecretBytes = null;
      _pairingConsumed = true;
      _wipeBytes(_sessionTokenHash);
      _sessionTokenHash = null;
      _sessionId = null;
      _sessionStartedAt = null;
      _expiresAt = null;
      _activeOptInScopes = const {};
      _connectedClientInfo = null;
      _toolRateWindows.clear();
      _pairRateWindows.clear();

      _emit(null);

      if (server != null) {
        try {
          await server.close(force: true);
        } catch (_) {
          // Best-effort close.
        }
      }

      if (sessionId != null) {
        await _safeLogEvent(
          sessionId: sessionId,
          eventType: reason,
          clientInfo: clientInfo,
          details: {'reason': reason},
        );
      }
    } finally {
      _stopping = false;
    }
  }

  /// Immediately revokes any paired token and stops the diagnostic server.
  Future<void> revokeSession() => stopSession(reason: 'revoked_by_user');

  /// Fetches recent diagnostic audit log entries, newest first.
  Future<List<DiagnosticSessionLog>> getRecentLogs({int limit = 50}) {
    final safeLimit = limit.clamp(1, 500);
    final query = _db.select(_db.diagnosticSessionLogs)
      ..orderBy([
        (t) => OrderingTerm.desc(t.createdAt),
        (t) => OrderingTerm.desc(t.id),
      ])
      ..limit(safeLimit);
    return query.get();
  }

  /// Watches recent diagnostic audit log entries, newest first.
  Stream<List<DiagnosticSessionLog>> watchRecentLogs({int limit = 50}) {
    final safeLimit = limit.clamp(1, 500);
    final query = _db.select(_db.diagnosticSessionLogs)
      ..orderBy([
        (t) => OrderingTerm.desc(t.createdAt),
        (t) => OrderingTerm.desc(t.id),
      ])
      ..limit(safeLimit);
    return query.watch();
  }

  /// Releases server resources and disposes [sessionNotifier].
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stopSession(reason: 'service_disposed');
    sessionNotifier.dispose();
  }

  /// Builds the `whatmash-diag://v1?...` pairing URI.
  static String buildPairingUri({
    required String host,
    required int port,
    required String certFingerprintSha256,
    required String sessionId,
    required String pairingSecret,
  }) {
    return Uri(
      scheme: 'whatmash-diag',
      host: 'v1',
      queryParameters: {
        'host': host,
        'port': port.toString(),
        'fp': certFingerprintSha256.toLowerCase(),
        'sid': sessionId,
        'secret': pairingSecret,
      },
    ).toString();
  }

  /// Returns `true` if [ipAddress] is an RFC-1918 private LAN IPv4 address.
  static bool isRfc1918LanIpv4(String ipAddress) {
    final addr = InternetAddress.tryParse(ipAddress);
    if (addr == null || addr.type != InternetAddressType.IPv4) return false;
    final b = addr.rawAddress;
    if (b.length != 4) return false;
    if (b[0] == 10) return true;
    if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
    if (b[0] == 192 && b[1] == 168) return true;
    return false;
  }

  // ---------------------------------------------------------------------------
  // Request handling
  // ---------------------------------------------------------------------------

  Future<void> _serveRequests(HttpServer server, String sessionId) async {
    try {
      await for (final request in server) {
        unawaited(_handleRequest(request, sessionId));
      }
    } catch (_) {
      // Server was closed.
    }
  }

  Future<void> _handleRequest(HttpRequest request, String sessionId) async {
    final method = request.method.toUpperCase();
    final path = request.uri.path;
    final remoteIp = request.connectionInfo?.remoteAddress.address ?? 'unknown';

    try {
      if (_isSessionExpired(sessionId)) {
        await _sendJson(request.response, HttpStatus.unauthorized, {
          'error': 'session_expired',
          'message': 'Diagnostic session has expired or been stopped.',
        });
        return;
      }

      // Pairing endpoint: POST /pair
      if (path == '/pair') {
        if (method != 'POST') {
          await _safeLogEvent(
            sessionId: sessionId,
            eventType: 'unauthorized_write_attempt',
            clientInfo: remoteIp,
            details: {'method': method, 'path': _sanitizeForLog(path)},
          );
          await _sendJson(request.response, HttpStatus.forbidden, {
            'error': 'forbidden_method',
            'message': 'Only POST is allowed on /pair.',
          });
          return;
        }
        await _handlePair(request, sessionId, remoteIp);
        return;
      }

      // Tool endpoints: GET /api/v1/tools/<toolName>
      if (path.startsWith('/api/v1/tools/')) {
        if (method != 'GET') {
          await _safeLogEvent(
            sessionId: sessionId,
            eventType: 'unauthorized_write_attempt',
            clientInfo: _connectedClientInfo ?? remoteIp,
            details: {'method': method, 'path': _sanitizeForLog(path)},
          );
          await _sendJson(request.response, HttpStatus.forbidden, {
            'error': 'read_only_violation',
            'message': 'Diagnostic server is strictly read-only (GET only).',
          });
          return;
        }

        // Authenticate bearer token with constant-time comparison.
        if (!_verifyBearerToken(
          request.headers.value(HttpHeaders.authorizationHeader),
        )) {
          await _safeLogEvent(
            sessionId: sessionId,
            eventType: 'unauthorized_access',
            clientInfo: remoteIp,
            details: {'path': _sanitizeForLog(path)},
          );
          await _sendJson(request.response, HttpStatus.unauthorized, {
            'error': 'unauthorized',
            'message': 'Missing, invalid, expired, or revoked bearer token.',
          });
          return;
        }

        // Per-IP sliding-window rate limit (60 req / 60s default).
        final retryAfterSeconds = _checkRateLimit(
          _toolRateWindows,
          remoteIp,
          _maxRequestsPerWindow,
        );
        if (retryAfterSeconds != null) {
          request.response.headers.set(
            HttpHeaders.retryAfterHeader,
            retryAfterSeconds.toString(),
          );
          await _safeLogEvent(
            sessionId: sessionId,
            eventType: 'rate_limited',
            clientInfo: _connectedClientInfo ?? remoteIp,
            details: {'retryAfterSeconds': retryAfterSeconds},
          );
          await _sendJson(request.response, HttpStatus.tooManyRequests, {
            'error': 'rate_limited',
            'message': 'Rate limit exceeded. Try again later.',
            'retryAfterSeconds': retryAfterSeconds,
          });
          return;
        }

        final toolName = path.substring('/api/v1/tools/'.length);
        if (!_allowedToolSet.contains(toolName)) {
          await _safeLogEvent(
            sessionId: sessionId,
            eventType: 'forbidden_tool_request',
            clientInfo: _connectedClientInfo ?? remoteIp,
            toolName: _sanitizeForLog(toolName, maxLength: 64),
            details: {'reason': 'not_allowlisted'},
          );
          await _sendJson(request.response, HttpStatus.forbidden, {
            'error': 'tool_not_allowed',
            'message': 'Requested diagnostic tool is not on the allowlist.',
          });
          return;
        }

        final result = await _executeTool(toolName);
        await _safeLogEvent(
          sessionId: sessionId,
          eventType: 'tool_called',
          clientInfo: _connectedClientInfo ?? remoteIp,
          toolName: toolName,
          scope:
              _activeOptInScopes.contains(scopeIncludeRedactedImportSamples) &&
                  toolName == 'export_redacted_diagnostic_bundle'
              ? 'read_only,$scopeIncludeRedactedImportSamples'
              : 'read_only',
        );
        await _sendJson(request.response, HttpStatus.ok, {
          'tool': toolName,
          'readOnly': true,
          'timestamp': _clock().toUtc().toIso8601String(),
          'data': result,
        });
        return;
      }

      // Reject any non-GET on unknown paths as forbidden write attempt.
      if (method != 'GET') {
        await _safeLogEvent(
          sessionId: sessionId,
          eventType: 'unauthorized_write_attempt',
          clientInfo: remoteIp,
          details: {'method': method, 'path': _sanitizeForLog(path)},
        );
        await _sendJson(request.response, HttpStatus.forbidden, {
          'error': 'read_only_violation',
          'message': 'Diagnostic server is strictly read-only.',
        });
        return;
      }

      // Unknown route.
      await _safeLogEvent(
        sessionId: sessionId,
        eventType: 'unknown_route',
        clientInfo: remoteIp,
        details: {'path': _sanitizeForLog(path)},
      );
      await _sendJson(request.response, HttpStatus.notFound, {
        'error': 'not_found',
        'message': 'Unknown diagnostic endpoint.',
      });
    } catch (e) {
      try {
        await _sendJson(request.response, HttpStatus.internalServerError, {
          'error': 'internal_error',
          'message': 'Diagnostic request failed.',
        });
      } catch (_) {
        // Response may already be closed.
      }
    }
  }

  Future<void> _handlePair(
    HttpRequest request,
    String sessionId,
    String remoteIp,
  ) async {
    final retryAfterSeconds = _checkRateLimit(
      _pairRateWindows,
      remoteIp,
      _maxPairAttemptsPerWindow,
    );
    if (retryAfterSeconds != null) {
      request.response.headers.set(
        HttpHeaders.retryAfterHeader,
        retryAfterSeconds.toString(),
      );
      await _sendJson(request.response, HttpStatus.tooManyRequests, {
        'error': 'rate_limited',
        'message': 'Too many pairing attempts.',
        'retryAfterSeconds': retryAfterSeconds,
      });
      return;
    }

    if (_pairingConsumed || _pairingSecretBytes == null) {
      await _safeLogEvent(
        sessionId: sessionId,
        eventType: 'pairing_rejected',
        clientInfo: remoteIp,
        details: {'reason': 'already_paired'},
      );
      await _sendJson(request.response, HttpStatus.unauthorized, {
        'error': 'pairing_already_used',
        'message': 'Pairing secret has already been consumed.',
      });
      return;
    }

    final bodyBytes = await _readBoundedBody(request, _maxPairBodyBytes);
    if (bodyBytes == null) {
      await _sendJson(request.response, HttpStatus.requestEntityTooLarge, {
        'error': 'payload_too_large',
        'message': 'Pairing payload exceeds maximum allowed size.',
      });
      return;
    }

    Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(utf8.decode(bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Expected JSON object.');
      }
      payload = decoded;
    } on FormatException {
      await _sendJson(request.response, HttpStatus.unauthorized, {
        'error': 'invalid_pairing_payload',
        'message': 'Invalid pairing JSON payload.',
      });
      return;
    }

    final providedSid = payload['sessionId'];
    final providedSecret = payload['pairingSecret'];
    if (providedSid is! String || providedSecret is! String) {
      await _safeLogEvent(
        sessionId: sessionId,
        eventType: 'pairing_rejected',
        clientInfo: remoteIp,
        details: {'reason': 'missing_credentials'},
      );
      await _sendJson(request.response, HttpStatus.unauthorized, {
        'error': 'invalid_credentials',
        'message': 'Missing sessionId or pairingSecret.',
      });
      return;
    }

    final expectedSidBytes = utf8.encode(sessionId);
    final providedSidBytes = utf8.encode(providedSid);
    final providedSecretBytes = utf8.encode(providedSecret);

    final sidOk = _constantTimeEquals(expectedSidBytes, providedSidBytes);
    final secretOk = _constantTimeEquals(
      _pairingSecretBytes!,
      providedSecretBytes,
    );

    if (!sidOk || !secretOk) {
      await _safeLogEvent(
        sessionId: sessionId,
        eventType: 'pairing_rejected',
        clientInfo: remoteIp,
        details: {'reason': 'credential_mismatch'},
      );
      await _sendJson(request.response, HttpStatus.unauthorized, {
        'error': 'invalid_credentials',
        'message': 'Invalid sessionId or pairingSecret.',
      });
      return;
    }

    // Consume the one-time pairing secret synchronously before any awaits.
    _pairingConsumed = true;
    _wipeBytes(_pairingSecretBytes);
    _pairingSecretBytes = null;

    final sessionToken = _generateBase64UrlSecret(32);
    _sessionTokenHash = Uint8List.fromList(
      crypto.sha256.convert(utf8.encode(sessionToken)).bytes,
    );

    final rawClientName = payload['clientName'];
    final clientLabel =
        rawClientName is String && rawClientName.trim().isNotEmpty
        ? '${_sanitizeForLog(rawClientName.trim(), maxLength: 64)} ($remoteIp)'
        : remoteIp;
    _connectedClientInfo = clientLabel;

    final current = sessionNotifier.value;
    if (current != null && current.sessionId == sessionId) {
      _emit(
        current.copyWith(
          pairingSecret: '',
          pairingUri: '',
          connectedClientInfo: clientLabel,
          isPaired: true,
        ),
      );
    }

    await _safeLogEvent(
      sessionId: sessionId,
      eventType: 'client_paired',
      clientInfo: clientLabel,
      scope: _activeOptInScopes.isEmpty
          ? 'read_only'
          : 'read_only,${_activeOptInScopes.join(',')}',
      details: {'role': 'read_only'},
    );

    await _sendJson(request.response, HttpStatus.ok, {
      'sessionToken': sessionToken,
      'expiresAt': _expiresAt?.toIso8601String(),
      'role': 'read_only',
      'scopes': _activeOptInScopes.toList()..sort(),
    });
  }

  // ---------------------------------------------------------------------------
  // 11 Allowlisted Non-PII Diagnostic Tools
  // ---------------------------------------------------------------------------

  Future<Map<String, Object?>> _executeTool(String toolName) async {
    return switch (toolName) {
      'get_app_health' => _toolGetAppHealth(),
      'get_app_version' => _toolGetAppVersion(),
      'get_database_schema_status' => _toolGetDatabaseSchemaStatus(),
      'run_database_integrity_check' => _toolRunDatabaseIntegrityCheck(),
      'get_migration_status' => _toolGetMigrationStatus(),
      'get_entity_counts' => _toolGetEntityCounts(),
      'get_masked_account_summary' => _toolGetMaskedAccountSummary(),
      'get_latest_import_diagnostics' => _toolGetLatestImportDiagnostics(),
      'validate_statement_balance_chain' =>
        _toolValidateStatementBalanceChain(),
      'get_duplicate_detection_report' => _toolGetDuplicateDetectionReport(),
      'export_redacted_diagnostic_bundle' =>
        _toolExportRedactedDiagnosticBundle(),
      _ => throw StateError('Unreachable non-allowlisted tool: $toolName'),
    };
  }

  Future<Map<String, Object?>> _toolGetAppHealth() async {
    final ping = await _db.customSelect('SELECT 1 AS ok').getSingle();
    final dbOk = ping.read<int>('ok') == 1;
    final startedAt = _sessionStartedAt;
    final uptimeSeconds = startedAt == null
        ? 0
        : _clock().toUtc().difference(startedAt).inSeconds;
    return {
      'status': dbOk ? 'ok' : 'degraded',
      'databaseConnected': dbOk,
      'schemaVersion': _db.schemaVersion,
      'readOnly': true,
      'sessionExpiresAt': _expiresAt?.toIso8601String(),
      'uptimeSeconds': uptimeSeconds,
    };
  }

  Future<Map<String, Object?>> _toolGetAppVersion() async {
    return {
      'appName': 'WhatMash',
      'version': _appVersion,
      'schemaVersion': _db.schemaVersion,
      'platform': Platform.operatingSystem,
      'dartVersion': Platform.version.split(' ').first,
    };
  }

  Future<Map<String, Object?>> _toolGetDatabaseSchemaStatus() async {
    final userVersionRows = await _db.customSelect('PRAGMA user_version').get();
    final journalRows = await _db.customSelect('PRAGMA journal_mode').get();
    final fkRows = await _db.customSelect('PRAGMA foreign_keys').get();
    final tableRows = await _db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
        )
        .get();
    final migrations = await _db.select(_db.databaseMigrations).get();

    return {
      'expectedSchemaVersion': _db.schemaVersion,
      'currentUserVersion': userVersionRows.isEmpty
          ? null
          : userVersionRows.first.data.values.first,
      'journalMode': journalRows.isEmpty
          ? null
          : journalRows.first.data.values.first?.toString(),
      'foreignKeysEnabled':
          fkRows.isNotEmpty && fkRows.first.data.values.first == 1,
      'migrationCount': migrations.length,
      'tableCount': tableRows.length,
      'tables': tableRows.map((r) => r.read<String>('name')).toList(),
    };
  }

  Future<Map<String, Object?>> _toolRunDatabaseIntegrityCheck() async {
    final integrityRows = await _db
        .customSelect('PRAGMA integrity_check')
        .get();
    final integrityMessages = integrityRows
        .map((r) => r.data.values.first?.toString() ?? '')
        .toList();
    final integrityOk =
        integrityMessages.length == 1 && integrityMessages.first == 'ok';

    final fkCheckRows = await _db
        .customSelect('PRAGMA foreign_key_check')
        .get();
    final fkCountsByTable = <String, int>{};
    for (final row in fkCheckRows) {
      final tableName = row.data['table']?.toString() ?? 'unknown';
      fkCountsByTable.update(tableName, (v) => v + 1, ifAbsent: () => 1);
    }

    return {
      'integrityOk': integrityOk,
      'integrityCheck': integrityMessages,
      'foreignKeysOk': fkCheckRows.isEmpty,
      'foreignKeyViolationsCount': fkCheckRows.length,
      'foreignKeyViolationsByTable': fkCountsByTable,
    };
  }

  Future<Map<String, Object?>> _toolGetMigrationStatus() async {
    final query = _db.select(_db.databaseMigrations)
      ..orderBy([(m) => OrderingTerm.asc(m.version)]);
    final migrations = await query.get();
    return {
      'schemaVersion': _db.schemaVersion,
      'appliedCount': migrations.length,
      'migrations': migrations
          .map(
            (m) => {
              'version': m.version,
              'description': m.description,
              'appliedAt': m.appliedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
    };
  }

  Future<Map<String, Object?>> _toolGetEntityCounts() async {
    Future<int> count(String sql) async {
      final row = await _db.customSelect(sql).getSingle();
      return row.read<int>('c');
    }

    return {
      'banks': await count('SELECT COUNT(*) AS c FROM banks'),
      'accounts': await count('SELECT COUNT(*) AS c FROM accounts'),
      'activeAccounts': await count(
        'SELECT COUNT(*) AS c FROM accounts WHERE is_active = 1 AND is_archived = 0',
      ),
      'archivedAccounts': await count(
        'SELECT COUNT(*) AS c FROM accounts WHERE is_archived = 1',
      ),
      'categories': await count('SELECT COUNT(*) AS c FROM categories'),
      'transactions': await count('SELECT COUNT(*) AS c FROM transactions'),
      'voidedTransactions': await count(
        'SELECT COUNT(*) AS c FROM transactions WHERE is_voided = 1',
      ),
      'transfers': await count('SELECT COUNT(*) AS c FROM transfers'),
      'debts': await count('SELECT COUNT(*) AS c FROM debts'),
      'debtInstallments': await count(
        'SELECT COUNT(*) AS c FROM debt_installments',
      ),
      'debtPayments': await count('SELECT COUNT(*) AS c FROM debt_payments'),
      'recurringIncomeRules': await count(
        'SELECT COUNT(*) AS c FROM recurring_income_rules',
      ),
      'recurringExpenseRules': await count(
        'SELECT COUNT(*) AS c FROM recurring_expense_rules',
      ),
      'recurringOccurrences': await count(
        'SELECT COUNT(*) AS c FROM recurring_occurrences',
      ),
      'subscriptions': await count('SELECT COUNT(*) AS c FROM subscriptions'),
      'subscriptionBillingPeriods': await count(
        'SELECT COUNT(*) AS c FROM subscription_billing_periods',
      ),
      'statementImportBatches': await count(
        'SELECT COUNT(*) AS c FROM statement_import_batches',
      ),
      'statementImportFiles': await count(
        'SELECT COUNT(*) AS c FROM statement_import_files',
      ),
      'statementImportRows': await count(
        'SELECT COUNT(*) AS c FROM statement_import_rows',
      ),
      'budgets': await count('SELECT COUNT(*) AS c FROM budgets'),
      'savingsGoals': await count('SELECT COUNT(*) AS c FROM savings_goals'),
      'receiptAttachments': await count(
        'SELECT COUNT(*) AS c FROM receipt_attachments',
      ),
      'calendarEvents': await count(
        'SELECT COUNT(*) AS c FROM calendar_events',
      ),
      'todoTasks': await count('SELECT COUNT(*) AS c FROM todo_tasks'),
      'exchangeRates': await count('SELECT COUNT(*) AS c FROM exchange_rates'),
      'diagnosticSessionLogs': await count(
        'SELECT COUNT(*) AS c FROM diagnostic_session_logs',
      ),
    };
  }

  Future<Map<String, Object?>> _toolGetMaskedAccountSummary() async {
    final snapshots = await _balanceService.computeAllSnapshots(asOf: _clock());
    final ordered = [...snapshots]
      ..sort((a, b) => a.account.id.compareTo(b.account.id));

    // Group non-PII bank summaries using the exact same inclusion policy.
    final bankAccs = <int, List<AccountBalanceSnapshot>>{};
    final bankActiveFlag = <int, bool>{};
    for (final s in ordered) {
      bankAccs.putIfAbsent(s.bank.id, () => []).add(s);
      bankActiveFlag[s.bank.id] = s.bank.isActive;
    }
    final bankIds = bankAccs.keys.toList()..sort();
    final bankSummaries = <Map<String, Object?>>[];
    for (final bankId in bankIds) {
      final list = bankAccs[bankId]!;
      var activeCount = 0;
      var excludedCount = 0;
      var activeTryMinor = 0;
      var activeUsdMinor = 0;
      for (final s in list) {
        if (BalanceService.isActiveNonArchivedAccount(s.account)) {
          activeCount++;
          if (s.account.currency == 'TRY') {
            activeTryMinor += s.currentBalanceMinor;
          } else if (s.account.currency == 'USD') {
            activeUsdMinor += s.currentBalanceMinor;
          }
        } else {
          excludedCount++;
        }
      }
      bankSummaries.add({
        'bankId': bankId,
        'isActive': bankActiveFlag[bankId] ?? true,
        'activeAccountCount': activeCount,
        'excludedAccountCount': excludedCount,
        'activeTotalsTryMinor': activeTryMinor,
        'activeTotalsUsdMinor': activeUsdMinor,
      });
    }

    final availableTotals = BalanceService.sumAvailableTotals(ordered);

    // Strictly ZERO bank names, account names, IBANs, or descriptions.
    final summaries = ordered.map((s) {
      return {
        'accountId': s.account.id,
        'bankId': s.bank.id,
        'currency': s.account.currency,
        'maskedSuffix': _maskSuffix(
          s.account.maskedAccountNumber,
          s.account.accountIdentifier,
        ),
        'isActive': s.account.isActive,
        'isArchived': s.account.isArchived,
        'isIncludedInAvailableBalance': s.isIncludedInAvailableBalance,
        'openingBalanceMinor': s.openingBalanceMinor,
        'openingBalanceDate': s.openingBalanceDate?.toUtc().toIso8601String(),
        'openingBalanceSource': s.openingBalanceSource,
        'postedIncomeMinor': s.postedIncomeMinor,
        'postedExpenseMinor': s.postedExpenseMinor,
        'transferInMinor': s.transferInMinor,
        'transferOutMinor': s.transferOutMinor,
        'postedDeltaMinor': s.postedDeltaMinor,
        'voidedMovementCount': s.voidedMovementCount,
        'preAnchorMovementCount': s.preAnchorMovementCount,
        'futureScheduledDeltaMinor': s.futureScheduledDeltaMinor,
        'futureScheduledMovementCount': s.futureScheduledMovementCount,
        'currentBalanceMinor': s.currentBalanceMinor,
        'projectedBalanceMinor': s.projectedBalanceMinor,
        'lastStatementBalanceMinor': s.lastStatementBalanceMinor,
        'lastStatementBalanceDate': s.lastStatementBalanceDate
            ?.toUtc()
            .toIso8601String(),
        'reconciliationDifferenceMinor': s.reconciliationDifferenceMinor,
        'isReconciled': s.isReconciled,
      };
    }).toList();

    return {
      'accountCount': summaries.length,
      'accounts': summaries,
      'bankSummaries': bankSummaries,
      'activeAvailableTotals': {
        'tryMinor': availableTotals.tryMinor,
        'usdMinor': availableTotals.usdMinor,
      },
    };
  }

  Future<Map<String, Object?>> _toolGetLatestImportDiagnostics() async {
    final batches =
        await (_db.select(_db.statementImportBatches)
              ..orderBy([
                (b) => OrderingTerm.desc(b.createdAt),
                (b) => OrderingTerm.desc(b.id),
              ])
              ..limit(20))
            .get();

    final files =
        await (_db.select(_db.statementImportFiles)
              ..orderBy([
                (f) => OrderingTerm.desc(f.createdAt),
                (f) => OrderingTerm.desc(f.id),
              ])
              ..limit(20))
            .get();

    final rowCountRows = await _db
        .customSelect(
          'SELECT file_id, COUNT(*) AS c FROM statement_import_rows GROUP BY file_id',
        )
        .get();
    final rowCountByFile = <int, int>{
      for (final r in rowCountRows) r.read<int>('file_id'): r.read<int>('c'),
    };

    final batchStatusRows = await _db.customSelect('''
          SELECT f.batch_id AS batch_id,
                 SUM(CASE WHEN r.approval_status = 'approved' THEN 1 ELSE 0 END) AS approved_rows,
                 SUM(CASE WHEN r.approval_status = 'pending' THEN 1 ELSE 0 END) AS pending_rows,
                 SUM(CASE WHEN r.approval_status = 'excluded' THEN 1 ELSE 0 END) AS excluded_rows,
                 SUM(CASE WHEN r.transfer_match_status = 'matched_pair' THEN 1 ELSE 0 END) AS matched_pair_rows,
                 SUM(CASE WHEN r.transfer_match_status = 'unmatched_candidate' THEN 1 ELSE 0 END) AS unmatched_rows
          FROM statement_import_rows r
          JOIN statement_import_files f ON f.id = r.file_id
          GROUP BY f.batch_id
        ''').get();
    final batchStatsById = {
      for (final r in batchStatusRows) r.read<int>('batch_id'): r,
    };

    final batchSummaries = batches.map((b) {
      final stat = batchStatsById[b.id];
      return {
        'batchId': b.id,
        'status': b.status,
        'totalFiles': b.totalFiles,
        'totalRows': b.totalRows,
        'committedRows': b.committedRows,
        'skippedRows': b.skippedRows,
        'approvedRows': stat?.read<int>('approved_rows') ?? 0,
        'pendingRows': stat?.read<int>('pending_rows') ?? 0,
        'excludedRows': stat?.read<int>('excluded_rows') ?? 0,
        'matchedTransferPairs':
            (stat?.read<int>('matched_pair_rows') ?? 0) ~/ 2,
        'unmatchedTransferCandidates': stat?.read<int>('unmatched_rows') ?? 0,
      };
    }).toList();

    final unmatchedRows =
        await (_db.select(_db.statementImportRows)
              ..where(
                (r) => r.transferMatchStatus.equals('unmatched_candidate'),
              )
              ..orderBy([(r) => OrderingTerm.desc(r.id)])
              ..limit(50))
            .get();
    final fileMap = <int, StatementImportFile>{
      for (final f in await _db.select(_db.statementImportFiles).get()) f.id: f,
    };
    final batchMap = <int, StatementImportBatche>{
      for (final b in batches) b.id: b,
    };
    final accountMap = <int, Account>{
      for (final a in await _db.select(_db.accounts).get()) a.id: a,
    };

    final unmatchedTransfers = unmatchedRows.map((row) {
      final file = fileMap[row.fileId];
      final batch = file != null ? batchMap[file.batchId] : null;
      final acc = file?.selectedAccountId != null
          ? accountMap[file!.selectedAccountId!]
          : null;
      final credit = row.creditMinor ?? 0;
      final debit = row.debitMinor ?? 0;
      final signedAmountMinor = credit > 0 && debit == 0
          ? credit
          : (debit > 0 && credit == 0 ? -debit : 0);
      return {
        'rowId': row.id,
        'batchId': file?.batchId,
        'batchStatus': batch?.status,
        'fileId': row.fileId,
        'accountId': file?.selectedAccountId,
        'maskedSuffix': acc != null
            ? _maskSuffix(acc.maskedAccountNumber, acc.accountIdentifier)
            : 'none',
        'currency': file?.selectedCurrency ?? row.currency,
        'transactionDate': row.transactionDate?.toUtc().toIso8601String(),
        'signedAmountMinor': signedAmountMinor,
        'approvalStatus': row.approvalStatus,
        'linkedDestinationAccountId': row.transferDestinationAccountId,
      };
    }).toList();

    // Strictly ZERO file names, account identifiers, or raw descriptions.
    final diagnostics = files.map((f) {
      return {
        'fileId': f.id,
        'batchId': f.batchId,
        'fileFormat': f.fileFormat,
        'parserName': f.parserName,
        'rowCount': rowCountByFile[f.id] ?? 0,
        'chainMismatchCount': f.chainMismatchCount,
        'openingBalanceProvenance': f.openingBalanceProvenance,
        'status': f.status,
      };
    }).toList();

    return {
      'fileCount': diagnostics.length,
      'files': diagnostics,
      'batches': batchSummaries,
      'unmatchedTransfers': unmatchedTransfers,
    };
  }

  Future<Map<String, Object?>> _toolValidateStatementBalanceChain() async {
    final files =
        await (_db.select(_db.statementImportFiles)
              ..orderBy([
                (f) => OrderingTerm.desc(f.createdAt),
                (f) => OrderingTerm.desc(f.id),
              ])
              ..limit(50))
            .get();
    final reconciliations = await _db
        .select(_db.statementReconciliationResults)
        .get();

    final reconByFile = <int, StatementReconciliationResult>{};
    for (final rec in reconciliations) {
      final prev = reconByFile[rec.fileId];
      if (prev == null || rec.id > prev.id) {
        reconByFile[rec.fileId] = rec;
      }
    }

    var totalMismatchFiles = 0;
    var totalChainMismatches = 0;

    final fileReports = files.map((f) {
      final rec = reconByFile[f.id];
      if (f.chainMismatchCount > 0) {
        totalMismatchFiles++;
        totalChainMismatches += f.chainMismatchCount;
      }
      return {
        'fileId': f.id,
        'status': f.status,
        'reconciliationStatus': rec?.status ?? 'unavailable',
        'chainMismatchCount': f.chainMismatchCount,
        'openingBalanceMinor':
            rec?.reportedOpeningMinor ?? f.reportedOpeningBalanceMinor,
        'closingBalanceMinor':
            rec?.reportedClosingMinor ?? f.reportedClosingBalanceMinor,
        'expectedClosingMinor': rec?.expectedClosingMinor,
        'differenceMinor': rec?.differenceMinor,
        'openingBalanceProvenance': f.openingBalanceProvenance,
      };
    }).toList();

    return {
      'fileCount': fileReports.length,
      'filesWithMismatches': totalMismatchFiles,
      'totalChainMismatches': totalChainMismatches,
      'files': fileReports,
    };
  }

  Future<Map<String, Object?>> _toolGetDuplicateDetectionReport() async {
    final dupStatusRows = await _db
        .customSelect(
          'SELECT duplicate_status, COUNT(*) AS c FROM statement_import_rows GROUP BY duplicate_status',
        )
        .get();
    final dupDecisionRows = await _db
        .customSelect(
          'SELECT duplicate_decision, COUNT(*) AS c FROM statement_import_rows GROUP BY duplicate_decision',
        )
        .get();
    final totalRow = await _db
        .customSelect('SELECT COUNT(*) AS c FROM statement_import_rows')
        .getSingle();

    final byDuplicateStatus = <String, int>{
      for (final r in dupStatusRows)
        r.read<String>('duplicate_status'): r.read<int>('c'),
    };
    final byDuplicateDecision = <String, int>{
      for (final r in dupDecisionRows)
        r.read<String>('duplicate_decision'): r.read<int>('c'),
    };

    // Strictly ZERO descriptions, counterparties, or raw row payloads.
    return {
      'totalRows': totalRow.read<int>('c'),
      'byDuplicateStatus': byDuplicateStatus,
      'byDuplicateDecision': byDuplicateDecision,
    };
  }

  Future<Map<String, Object?>> _toolExportRedactedDiagnosticBundle() async {
    final includeSamples = _activeOptInScopes.contains(
      scopeIncludeRedactedImportSamples,
    );

    final bundle = <String, Object?>{
      'bundleVersion': 1,
      'redacted': true,
      'redactedSamplesIncluded': includeSamples,
      'appHealth': await _toolGetAppHealth(),
      'appVersion': await _toolGetAppVersion(),
      'databaseSchemaStatus': await _toolGetDatabaseSchemaStatus(),
      'integrityCheck': await _toolRunDatabaseIntegrityCheck(),
      'migrationStatus': await _toolGetMigrationStatus(),
      'entityCounts': await _toolGetEntityCounts(),
      'maskedAccountSummary': await _toolGetMaskedAccountSummary(),
      'latestImportDiagnostics': await _toolGetLatestImportDiagnostics(),
      'statementBalanceChain': await _toolValidateStatementBalanceChain(),
      'duplicateDetectionReport': await _toolGetDuplicateDetectionReport(),
    };

    if (includeSamples) {
      final sampleRows =
          await (_db.select(_db.statementImportRows)
                ..orderBy([
                  (r) => OrderingTerm.desc(r.createdAt),
                  (r) => OrderingTerm.desc(r.id),
                ])
                ..limit(10))
              .get();

      bundle['redactedImportSamples'] = sampleRows.map((row) {
        return {
          'rowIndex': row.rowIndex,
          'descriptionRedacted': _redactText(row.rawDescription),
          'creditMinor': row.creditMinor,
          'debitMinor': row.debitMinor,
          'currency': row.currency,
          'runningBalanceMinor': row.runningBalanceMinor,
          'duplicateStatus': row.duplicateStatus,
          'duplicateDecision': row.duplicateDecision,
          'transferMatchStatus': row.transferMatchStatus,
          'approvalStatus': row.approvalStatus,
        };
      }).toList();
    }

    return bundle;
  }

  // ---------------------------------------------------------------------------
  // Security & utility helpers
  // ---------------------------------------------------------------------------

  bool _isSessionExpired(String sessionId) {
    if (_sessionId != sessionId || _server == null) return true;
    final expiresAt = _expiresAt;
    if (expiresAt == null) return true;
    if (!_clock().toUtc().isBefore(expiresAt)) {
      unawaited(stopSession(reason: 'expired'));
      return true;
    }
    return false;
  }

  bool _verifyBearerToken(String? authHeader) {
    final expectedHash = _sessionTokenHash;
    if (expectedHash == null || authHeader == null) return false;
    if (!authHeader.startsWith('Bearer ')) return false;
    final token = authHeader.substring('Bearer '.length).trim();
    if (token.isEmpty) return false;
    final providedHash = crypto.sha256.convert(utf8.encode(token)).bytes;
    return _constantTimeEquals(expectedHash, providedHash);
  }

  /// Sliding-window rate limiter. Returns `Retry-After` seconds when limited,
  /// or `null` when allowed.
  int? _checkRateLimit(
    Map<String, List<DateTime>> windows,
    String ip,
    int maxRequests,
  ) {
    final now = _clock().toUtc();
    final cutoff = now.subtract(_rateLimitWindow);
    final timestamps = windows.putIfAbsent(ip, () => <DateTime>[]);
    timestamps.removeWhere((t) => !t.isAfter(cutoff));
    if (timestamps.length >= maxRequests) {
      final oldest = timestamps.first;
      final retryMs = oldest
          .add(_rateLimitWindow)
          .difference(now)
          .inMilliseconds;
      return max(1, (retryMs / 1000).ceil());
    }
    timestamps.add(now);
    return null;
  }

  Future<String> _resolveBindAddress(String? requested) async {
    if (requested != null && requested.trim().isNotEmpty) {
      final ip = requested.trim();
      if (ip == '127.0.0.1' || isRfc1918LanIpv4(ip)) {
        return ip;
      }
      throw ArgumentError.value(
        ip,
        'bindAddress',
        'Only RFC-1918 LAN IPv4 addresses (or explicit 127.0.0.1 for local tests) are allowed.',
      );
    }

    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        if (isRfc1918LanIpv4(addr.address)) {
          return addr.address;
        }
      }
    }
    throw StateError(
      'No active RFC-1918 Wi-Fi/LAN IPv4 interface found. Connect to a local network first.',
    );
  }

  static Future<Uint8List?> _readBoundedBody(
    HttpRequest request,
    int maxBytes,
  ) async {
    if (request.contentLength > maxBytes) return null;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (builder.length + chunk.length > maxBytes) {
        return null;
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static Future<void> _sendJson(
    HttpResponse response,
    int statusCode,
    Map<String, Object?> body,
  ) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.set('X-Frame-Options', 'DENY');
    response.write(jsonEncode(body));
    await response.close();
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    final maxLen = max(a.length, b.length);
    var diff = a.length ^ b.length;
    for (var i = 0; i < maxLen; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      diff |= av ^ bv;
    }
    return diff == 0;
  }

  static String _generateBase64UrlSecret(int byteLength) {
    final rng = Random.secure();
    final bytes = Uint8List(byteLength);
    for (var i = 0; i < byteLength; i++) {
      bytes[i] = rng.nextInt(256);
    }
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static void _wipeBytes(Uint8List? bytes) {
    if (bytes == null) return;
    bytes.fillRange(0, bytes.length, 0);
  }

  static String _maskSuffix(String? maskedAccountNumber, String? identifier) {
    for (final candidate in [maskedAccountNumber, identifier]) {
      if (candidate == null) continue;
      final compact = candidate.replaceAll(RegExp(r'[\s\-]'), '');
      final match = _trailingDigitsOrAlnumRegex.firstMatch(compact);
      if (match != null) {
        return '****${match.group(1)}';
      }
    }
    return 'none';
  }

  static String _redactText(String input) {
    var out = input
        .replaceAll(_ibanRegex, 'IBAN****')
        .replaceAll(_emailRegex, '[email]')
        .replaceAll(_longDigitsRegex, '****')
        .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
        .trim();
    if (out.length > 60) {
      out = '${out.substring(0, 60)}...';
    }
    return out;
  }

  static String _sanitizeForLog(String value, {int maxLength = 80}) {
    final cleaned = value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
    if (cleaned.length <= maxLength) return cleaned;
    return cleaned.substring(0, maxLength);
  }

  void _emit(DiagnosticSessionInfo? info) {
    if (_disposed) return;
    sessionNotifier.value = info;
  }

  Future<void> _logEvent({
    required String sessionId,
    required String eventType,
    String? clientInfo,
    String? toolName,
    String scope = 'read_only',
    Map<String, Object?> details = const {},
  }) async {
    await _db
        .into(_db.diagnosticSessionLogs)
        .insert(
          DiagnosticSessionLogsCompanion.insert(
            sessionId: _sanitizeForLog(sessionId, maxLength: 120),
            eventType: _sanitizeForLog(eventType, maxLength: 80),
            clientInfo: Value(
              clientInfo == null
                  ? null
                  : _sanitizeForLog(clientInfo, maxLength: 200),
            ),
            toolName: Value(
              toolName == null
                  ? null
                  : _sanitizeForLog(toolName, maxLength: 80),
            ),
            scope: Value(_sanitizeForLog(scope, maxLength: 120)),
            detailsJson: Value(jsonEncode(details)),
            createdAt: Value(_clock().toUtc()),
          ),
        );
  }

  Future<void> _safeLogEvent({
    required String sessionId,
    required String eventType,
    String? clientInfo,
    String? toolName,
    String scope = 'read_only',
    Map<String, Object?> details = const {},
  }) async {
    try {
      await _logEvent(
        sessionId: sessionId,
        eventType: eventType,
        clientInfo: clientInfo,
        toolName: toolName,
        scope: scope,
        details: details,
      );
    } catch (_) {
      // Avoid crashing request handlers/shutdown if DB is closing.
    }
  }
}
