import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/exchange_rate_service.dart';
import 'package:whatmash/services/lan_diagnostic_service.dart';

class _RawSchemaUser extends QueryExecutorUser {
  _RawSchemaUser(this.version);

  final int version;

  @override
  int get schemaVersion => version;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}

class _PinnedResponse {
  const _PinnedResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyText,
  });

  final int statusCode;
  final HttpHeaders headers;
  final String bodyText;

  Map<String, dynamic> get json => jsonDecode(bodyText) as Map<String, dynamic>;
}

/// Sends a real HTTPS request to [host]:[port] enforcing SHA-256 leaf DER
/// certificate fingerprint pinning via `HttpClient.badCertificateCallback`.
Future<_PinnedResponse> _pinnedRequest({
  required String host,
  required int port,
  required String method,
  required String path,
  required String expectedFingerprintSha256,
  String? bearerToken,
  Object? jsonBody,
  bool reuseClient = false,
  HttpClient? sharedClient,
}) async {
  final client = sharedClient ?? HttpClient();
  String? observedFingerprint;
  client.badCertificateCallback =
      (X509Certificate cert, String certHost, int certPort) {
        observedFingerprint = crypto.sha256
            .convert(cert.der)
            .toString()
            .toLowerCase();
        return observedFingerprint == expectedFingerprintSha256.toLowerCase();
      };

  try {
    final uri = Uri(scheme: 'https', host: host, port: port, path: path);
    final req = await client.openUrl(method, uri);
    if (bearerToken != null) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
    }
    if (jsonBody != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(jsonBody));
    }
    final res = await req.close();
    final bodyText = await utf8.decodeStream(res);
    return _PinnedResponse(
      statusCode: res.statusCode,
      headers: res.headers,
      bodyText: bodyText,
    );
  } finally {
    if (!reuseClient && sharedClient == null) {
      client.close(force: true);
    }
  }
}

/// Canonical JSON serializer matching [BackupService]'s SHA-256 checksum rules.
dynamic _canonicalize(dynamic value) {
  if (value is Map) {
    final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
    return {for (final k in sortedKeys) k: _canonicalize(value[k])};
  }
  if (value is List) {
    return value.map(_canonicalize).toList();
  }
  return value;
}

String _computeBackupChecksum(Map<String, List<Map<String, dynamic>>> data) {
  final encoded = utf8.encode(jsonEncode(_canonicalize(data)));
  return crypto.sha256.convert(encoded).toString();
}

Future<void> _seedPrivacySensitiveData(AppDatabase db) async {
  final now = DateTime(2026, 4, 20, 12, 0);
  final bankId = await db
      .into(db.banks)
      .insert(
        BanksCompanion.insert(
          name: 'Ziraat Secret Name',
          type: const Value('bank'),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  final accountId = await db
      .into(db.accounts)
      .insert(
        AccountsCompanion.insert(
          bankId: bankId,
          name: 'Secret Main Account',
          currency: 'TRY',
          openingBalanceMinor: const Value(500000),
          openingBalanceSource: const Value('bank_confirmed'),
          openingBalanceDate: Value(now),
          maskedAccountNumber: const Value('****5001'),
          accountIdentifier: const Value('TR991234567890123456789012'),
          description: const Value('Private Salary Account Desc'),
          lastReconciledAt: Value(now),
          lastStatementBalanceMinor: const Value(750000),
          lastStatementBalanceDate: Value(now),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  final txId = await db
      .into(db.transactions)
      .insert(
        TransactionsCompanion.insert(
          type: 'income',
          accountId: accountId,
          amountMinor: 250000,
          currency: 'TRY',
          description: const Value('Private Salary Description'),
          date: now,
          reference: const Value('REF-SECRET-001'),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  final batchId = await db
      .into(db.statementImportBatches)
      .insert(
        StatementImportBatchesCompanion.insert(
          status: const Value('committed'),
          totalFiles: const Value(1),
          totalRows: const Value(2),
          committedRows: const Value(1),
          notes: const Value('Secret batch note'),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  final fileId = await db
      .into(db.statementImportFiles)
      .insert(
        StatementImportFilesCompanion.insert(
          batchId: batchId,
          fileName: 'Ziraat Secret Name TR991234567890123456789012.xlsx',
          fileFormat: 'xlsx',
          fileSha256: 'a' * 64,
          selectedBankId: Value(bankId),
          selectedAccountId: Value(accountId),
          selectedCurrency: const Value('TRY'),
          parserName: 'ziraat_excel',
          detectedAccountIdentifier: const Value('TR991234567890123456789012'),
          reportedOpeningBalanceMinor: const Value(500000),
          reportedClosingBalanceMinor: const Value(750000),
          openingBalanceProvenance: const Value('explicit_statement'),
          chainMismatchCount: const Value(1),
          status: const Value('committed'),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  await db
      .into(db.statementImportRows)
      .insert(
        StatementImportRowsCompanion.insert(
          fileId: fileId,
          rowIndex: 0,
          rawDescription: const Value(
            'Private Salary Description TR991234567890123456789012',
          ),
          normalizedDescription: const Value('private salary description'),
          counterparty: const Value('Ziraat Secret Name'),
          creditMinor: const Value(250000),
          currency: const Value('TRY'),
          runningBalanceMinor: const Value(750000),
          duplicateStatus: const Value('none'),
          duplicateDecision: const Value('pending'),
          approvalStatus: const Value('approved'),
          committedTransactionId: Value(txId),
          createdAt: Value(now),
        ),
      );
  await db
      .into(db.statementImportRows)
      .insert(
        StatementImportRowsCompanion.insert(
          fileId: fileId,
          rowIndex: 1,
          rawDescription: const Value(
            'Private Salary Description duplicate TR991234567890123456789012',
          ),
          normalizedDescription: const Value(
            'private salary description duplicate',
          ),
          counterparty: const Value('Ziraat Secret Name'),
          creditMinor: const Value(250000),
          currency: const Value('TRY'),
          runningBalanceMinor: const Value(750000),
          duplicateStatus: const Value('exact_reference'),
          duplicateExistingTxId: Value(txId),
          duplicateDecision: const Value('exclude_verified_duplicate'),
          approvalStatus: const Value('excluded'),
          createdAt: Value(now),
        ),
      );
  await db
      .into(db.statementReconciliationResults)
      .insert(
        StatementReconciliationResultsCompanion.insert(
          fileId: fileId,
          reportedOpeningMinor: const Value(500000),
          reportedClosingMinor: const Value(750000),
          totalCreditsMinor: const Value(250000),
          totalDebitsMinor: const Value(0),
          expectedClosingMinor: const Value(750000),
          differenceMinor: const Value(0),
          status: const Value('reconciled'),
          diagnosticNotes: const Value(
            'Ziraat Secret Name TR991234567890123456789012 Private Salary Description',
          ),
          computedAt: Value(now),
        ),
      );
}

void main() {
  group('LAN Diagnostic Service (real local HTTPS on 127.0.0.1)', () {
    late AppDatabase db;
    late LanDiagnosticService service;

    setUp(() async {
      db = AppDatabase.forTesting(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
      await _seedPrivacySensitiveData(db);
      service = LanDiagnosticService(db, appVersion: '2.1.0+7');
    });

    tearDown(() async {
      await service.dispose();
      await db.close();
    });

    test('is OFF by default and rejects public bind IP 8.8.8.8', () async {
      expect(service.sessionNotifier.value, isNull);
      expect(service.currentSession, isNull);

      await expectLater(
        () => service.startSession(bindAddress: '8.8.8.8'),
        throwsA(isA<ArgumentError>()),
      );
      expect(service.sessionNotifier.value, isNull);
    });

    test(
      'starts HTTPS session on 127.0.0.1, enforces TLS cert pinning, one-time pairing, bearer auth, all 11 read-only tools, privacy redaction, write blocking, unknown route rejection, and audit logging',
      () async {
        final session = await service.startSession(
          bindAddress: '127.0.0.1',
          ttl: const Duration(minutes: 5),
        );
        addTearDown(() => service.stopSession(reason: 'test_cleanup'));

        expect(service.sessionNotifier.value, isNotNull);
        expect(session.host, '127.0.0.1');
        expect(session.port, greaterThan(0));
        expect(
          RegExp(r'^[0-9a-f]{64}$').hasMatch(session.certFingerprintSha256),
          isTrue,
        );

        final parsedUri = Uri.parse(session.pairingUri);
        expect(parsedUri.scheme, 'whatmash-diag');
        expect(parsedUri.host, 'v1');
        expect(parsedUri.queryParameters['host'], '127.0.0.1');
        expect(parsedUri.queryParameters['port'], session.port.toString());
        expect(parsedUri.queryParameters['fp'], session.certFingerprintSha256);
        expect(parsedUri.queryParameters['sid'], session.sessionId);
        expect(parsedUri.queryParameters['secret'], session.pairingSecret);

        // TLS cert pinning mismatch must fail handshake.
        final wrongFingerprint = '0' * 64;
        await expectLater(
          () => _pinnedRequest(
            host: session.host,
            port: session.port,
            method: 'POST',
            path: '/pair',
            expectedFingerprintSha256: wrongFingerprint,
            jsonBody: {
              'sessionId': session.sessionId,
              'pairingSecret': session.pairingSecret,
            },
          ),
          throwsA(isA<HandshakeException>()),
        );

        // POST /pair with invalid secret -> 401.
        final badPair = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'POST',
          path: '/pair',
          expectedFingerprintSha256: session.certFingerprintSha256,
          jsonBody: {
            'sessionId': session.sessionId,
            'pairingSecret': 'wrong-secret',
          },
        );
        expect(badPair.statusCode, HttpStatus.unauthorized);

        // POST /pair with valid one-time secret -> 200 + sessionToken + read_only.
        final goodPair = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'POST',
          path: '/pair',
          expectedFingerprintSha256: session.certFingerprintSha256,
          jsonBody: {
            'sessionId': session.sessionId,
            'pairingSecret': session.pairingSecret,
            'clientName': 'qa-integration-test',
          },
        );
        expect(goodPair.statusCode, HttpStatus.ok);
        final token = goodPair.json['sessionToken'] as String;
        expect(token, isNotEmpty);
        expect(goodPair.json['role'], 'read_only');

        // UI snapshot clears consumed one-time secret immediately.
        expect(service.currentSession?.isPaired, isTrue);
        expect(service.currentSession?.pairingSecret, isEmpty);
        expect(service.currentSession?.pairingUri, isEmpty);

        // Replaying consumed pairing secret -> 401.
        final replayPair = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'POST',
          path: '/pair',
          expectedFingerprintSha256: session.certFingerprintSha256,
          jsonBody: {
            'sessionId': session.sessionId,
            'pairingSecret': session.pairingSecret,
          },
        );
        expect(replayPair.statusCode, HttpStatus.unauthorized);

        // Missing & invalid Bearer token -> 401.
        final missingAuth = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'GET',
          path: '/api/v1/tools/get_app_health',
          expectedFingerprintSha256: session.certFingerprintSha256,
        );
        expect(missingAuth.statusCode, HttpStatus.unauthorized);

        final invalidAuth = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'GET',
          path: '/api/v1/tools/get_app_health',
          bearerToken: 'invalid-bearer-token',
          expectedFingerprintSha256: session.certFingerprintSha256,
        );
        expect(invalidAuth.statusCode, HttpStatus.unauthorized);

        // Call ALL 11 allowlisted read-only tools -> 200 valid JSON.
        expect(LanDiagnosticService.allowedTools, hasLength(11));
        final privacyToolsToCheck = <String>{
          'get_masked_account_summary',
          'get_latest_import_diagnostics',
          'validate_statement_balance_chain',
          'get_duplicate_detection_report',
          'export_redacted_diagnostic_bundle',
        };
        const forbiddenPiiTokens = [
          'Ziraat Secret Name',
          'TR991234567890123456789012',
          'Private Salary Description',
        ];

        for (final tool in LanDiagnosticService.allowedTools) {
          final res = await _pinnedRequest(
            host: session.host,
            port: session.port,
            method: 'GET',
            path: '/api/v1/tools/$tool',
            bearerToken: token,
            expectedFingerprintSha256: session.certFingerprintSha256,
          );
          expect(
            res.statusCode,
            HttpStatus.ok,
            reason: 'Expected 200 for allowlisted tool $tool',
          );
          final decoded = res.json;
          expect(decoded['tool'], tool);
          expect(decoded['readOnly'], isTrue);
          expect(decoded['data'], isA<Map<String, dynamic>>());

          if (privacyToolsToCheck.contains(tool)) {
            for (final secret in forbiddenPiiTokens) {
              expect(
                res.bodyText.contains(secret),
                isFalse,
                reason: 'PII "$secret" leaked in tool $tool response',
              );
            }
          }
          if (tool == 'get_masked_account_summary') {
            final accounts =
                (decoded['data'] as Map<String, dynamic>)['accounts']
                    as List<dynamic>;
            expect(accounts, hasLength(1));
            final first = accounts.single as Map<String, dynamic>;
            expect(first['maskedSuffix'], '****5001');
            expect(first['currentBalanceMinor'], 750000);
          }
          if (tool == 'export_redacted_diagnostic_bundle') {
            final data = decoded['data'] as Map<String, dynamic>;
            expect(data['redacted'], isTrue);
            expect(data['redactedSamplesIncluded'], isFalse);
            expect(data.containsKey('redactedImportSamples'), isFalse);
          }
        }

        // Write attempts (POST / DELETE) on read-only tool -> 403.
        final postAttempt = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'POST',
          path: '/api/v1/tools/get_entity_counts',
          bearerToken: token,
          expectedFingerprintSha256: session.certFingerprintSha256,
        );
        expect(postAttempt.statusCode, HttpStatus.forbidden);

        final deleteAttempt = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'DELETE',
          path: '/api/v1/tools/get_entity_counts',
          bearerToken: token,
          expectedFingerprintSha256: session.certFingerprintSha256,
        );
        expect(deleteAttempt.statusCode, HttpStatus.forbidden);

        // Unknown / SQL injection tool route -> 403 / 404.
        final execSqlAttempt = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'GET',
          path: '/api/v1/tools/exec_sql',
          bearerToken: token,
          expectedFingerprintSha256: session.certFingerprintSha256,
        );
        expect(
          execSqlAttempt.statusCode,
          anyOf(HttpStatus.forbidden, HttpStatus.notFound),
        );

        final unknownPath = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'GET',
          path: '/api/v1/unknown',
          bearerToken: token,
          expectedFingerprintSha256: session.certFingerprintSha256,
        );
        expect(unknownPath.statusCode, HttpStatus.notFound);

        // Audit logs persisted in diagnostic_session_logs.
        final logs = await service.getRecentLogs(limit: 100);
        final eventTypes = logs.map((l) => l.eventType).toSet();
        expect(eventTypes, contains('session_started'));
        expect(eventTypes, contains('pairing_rejected'));
        expect(eventTypes, contains('client_paired'));
        expect(eventTypes, contains('unauthorized_access'));
        expect(eventTypes, contains('tool_called'));
        expect(eventTypes, contains('unauthorized_write_attempt'));
        expect(eventTypes, contains('forbidden_tool_request'));
        expect(eventTypes, contains('unknown_route'));
        // Confirm paired session secret is never persisted in logs.
        final allDetails = logs.map((l) => l.detailsJson).join('\n');
        expect(allDetails.contains(session.pairingSecret), isFalse);
        expect(allDetails.contains(token), isFalse);
      },
    );

    test(
      'enforces rate limit (>60 req/min -> 429) and records rate_limited log',
      () async {
        final session = await service.startSession(
          bindAddress: '127.0.0.1',
          ttl: const Duration(minutes: 5),
        );
        final pairRes = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'POST',
          path: '/pair',
          expectedFingerprintSha256: session.certFingerprintSha256,
          jsonBody: {
            'sessionId': session.sessionId,
            'pairingSecret': session.pairingSecret,
          },
        );
        expect(pairRes.statusCode, HttpStatus.ok);
        final token = pairRes.json['sessionToken'] as String;

        final sharedClient = HttpClient();
        sharedClient.badCertificateCallback = (cert, _, _) =>
            crypto.sha256.convert(cert.der).toString().toLowerCase() ==
            session.certFingerprintSha256.toLowerCase();
        try {
          for (var i = 0; i < 60; i++) {
            final res = await _pinnedRequest(
              host: session.host,
              port: session.port,
              method: 'GET',
              path: '/api/v1/tools/get_app_version',
              bearerToken: token,
              expectedFingerprintSha256: session.certFingerprintSha256,
              sharedClient: sharedClient,
            );
            expect(
              res.statusCode,
              HttpStatus.ok,
              reason: 'Request ${i + 1}/60',
            );
          }

          final limited = await _pinnedRequest(
            host: session.host,
            port: session.port,
            method: 'GET',
            path: '/api/v1/tools/get_app_version',
            bearerToken: token,
            expectedFingerprintSha256: session.certFingerprintSha256,
            sharedClient: sharedClient,
          );
          expect(limited.statusCode, HttpStatus.tooManyRequests);
          expect(
            limited.headers.value(HttpHeaders.retryAfterHeader),
            isNotNull,
          );
        } finally {
          sharedClient.close(force: true);
        }

        final logs = await service.getRecentLogs(limit: 100);
        expect(logs.any((l) => l.eventType == 'rate_limited'), isTrue);
      },
    );

    test(
      'revokeSession stops server cleanly and rejects subsequent requests',
      () async {
        final session = await service.startSession(
          bindAddress: '127.0.0.1',
          ttl: const Duration(minutes: 5),
        );
        final pairRes = await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'POST',
          path: '/pair',
          expectedFingerprintSha256: session.certFingerprintSha256,
          jsonBody: {
            'sessionId': session.sessionId,
            'pairingSecret': session.pairingSecret,
          },
        );
        final token = pairRes.json['sessionToken'] as String;

        await service.revokeSession();
        expect(service.sessionNotifier.value, isNull);
        expect(service.currentSession, isNull);

        Object? caught;
        try {
          await _pinnedRequest(
            host: session.host,
            port: session.port,
            method: 'GET',
            path: '/api/v1/tools/get_app_health',
            bearerToken: token,
            expectedFingerprintSha256: session.certFingerprintSha256,
          );
        } catch (e) {
          caught = e;
        }
        expect(caught, isNotNull);

        final logs = await service.getRecentLogs(limit: 20);
        expect(logs.any((l) => l.eventType == 'revoked_by_user'), isTrue);
      },
    );

    test('auto-expires cleanly after short TTL (120ms)', () async {
      final session = await service.startSession(
        bindAddress: '127.0.0.1',
        ttl: const Duration(milliseconds: 120),
      );
      expect(service.currentSession, isNotNull);

      // Wait for expiry timer and shutdown to finish.
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (service.currentSession != null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      expect(service.sessionNotifier.value, isNull);
      Object? caught;
      try {
        await _pinnedRequest(
          host: session.host,
          port: session.port,
          method: 'GET',
          path: '/api/v1/tools/get_app_health',
          expectedFingerprintSha256: session.certFingerprintSha256,
        );
      } catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);

      final logs = await service.getRecentLogs(limit: 20);
      expect(logs.any((l) => l.eventType == 'expired'), isTrue);
    });
  });

  group('ExchangeRateService', () {
    late AppDatabase db;
    late ExchangeRateService service;

    setUp(() {
      db = AppDatabase.forTesting(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
      service = ExchangeRateService(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('parseTcmbTodayXml parses realistic TCMB XML bulletin', () {
      const sampleXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<Tarih_Date Tarih="24.12.2026" Date="12/24/2026" Bulten_No="2026/245">
  <Currency CrossOrder="0" Kod="USD" CurrencyCode="USD">
    <Unit>1</Unit>
    <Isim>ABD DOLARI</Isim>
    <CurrencyName>US DOLLAR</CurrencyName>
    <ForexBuying>35.2100</ForexBuying>
    <ForexSelling>35.4250</ForexSelling>
    <BanknoteBuying>35.1850</BanknoteBuying>
    <BanknoteSelling>35.4780</BanknoteSelling>
  </Currency>
  <Currency CrossOrder="9" Kod="EUR" CurrencyCode="EUR">
    <Unit>1</Unit>
    <ForexBuying>37.0000</ForexBuying>
    <ForexSelling>37.1500</ForexSelling>
    <BanknoteSelling>37.2100</BanknoteSelling>
  </Currency>
</Tarih_Date>
''';
      final fetchedAt = DateTime.utc(2026, 12, 24, 15, 30);
      final parsed = ExchangeRateService.parseTcmbTodayXml(
        sampleXml,
        fetchedAt: fetchedAt,
      );
      expect(parsed, isNotNull);
      expect(parsed!.baseCurrency, 'USD');
      expect(parsed.quoteCurrency, 'TRY');
      expect(parsed.buyingRateScaled10000, 352100);
      expect(parsed.sellingRateScaled10000, 354250);
      expect(parsed.banknoteSellingScaled10000, 354780);
      expect(parsed.rateScaled10000, 354250);
      expect(parsed.rateType, ExchangeRateService.rateTypeForexSelling);
      expect(parsed.publishedDate, DateTime(2026, 12, 24));
      expect(parsed.fetchedAt, fetchedAt);
      expect(parsed.bulletinNo, '2026/245');

      expect(ExchangeRateService.parseTcmbTodayXml('<invalid'), isNull);
      expect(ExchangeRateService.parseTcmbTodayXml(''), isNull);
    });

    test(
      'exact integer BigInt TRY/USD conversions handle negatives and half-up rounding',
      () {
        // Rate = 40.0000 (400000) -> 100.00 TRY = 2.50 USD (250 cents)
        expect(ExchangeRateService.convertTryToUsdMinor(10000, 400000), 250);
        expect(ExchangeRateService.convertUsdToTryMinor(250, 400000), 10000);

        // Exact half-up boundary: 1 * 10000 / 20000 = 0.5 -> rounds up to 1
        expect(ExchangeRateService.convertTryToUsdMinor(1, 20000), 1);
        // Symmetric half-away-from-zero for negative values: -0.5 -> -1
        expect(ExchangeRateService.convertTryToUsdMinor(-1, 20000), -1);

        // USD -> TRY half-up boundary: 1 * 25000 / 10000 = 2.5 -> 3; -2.5 -> -3
        expect(ExchangeRateService.convertUsdToTryMinor(1, 25000), 3);
        expect(ExchangeRateService.convertUsdToTryMinor(-1, 25000), -3);

        // Zero and invalid rate handling
        expect(ExchangeRateService.convertTryToUsdMinor(0, 354250), 0);
        expect(ExchangeRateService.convertUsdToTryMinor(0, 354250), 0);
        expect(
          () => ExchangeRateService.convertTryToUsdMinor(100, 0),
          throwsA(isA<ArgumentError>()),
        );
        expect(
          () => ExchangeRateService.convertUsdToTryMinor(100, -100),
          throwsA(isA<ArgumentError>()),
        );

        // Large value precision check (no IEEE-754 float drift)
        expect(
          ExchangeRateService.convertTryToUsdMinor(1000000000000, 354250),
          28228652082,
        );
      },
    );

    test(
      'setManualRate overrides active rate while preserving full history',
      () async {
        final firstDate = DateTime.utc(2026, 12, 10);
        final secondDate = DateTime.utc(2026, 12, 20);

        final first = await service.setManualRate(
          rateScaled10000: 350000,
          publishedDate: firstDate,
          sourceLabel: 'Custom Desk',
          notes: 'Initial rate',
        );
        expect(first.rateScaled10000, 350000);
        expect(first.isManualOverride, isTrue);
        expect(first.isCachedOffline, isTrue);
        expect(first.notes, contains('Custom Desk'));
        expect(first.notes, contains('Initial rate'));

        final second = await service.setManualRate(
          rateScaled10000: 361250,
          publishedDate: secondDate,
          sourceLabel: 'manual',
          notes: 'Updated rate',
        );
        expect(second.rateScaled10000, 361250);

        final active = await service.getActiveRate(nowOverride: secondDate);
        expect(active, isNotNull);
        expect(active!.rateScaled10000, 361250);
        expect(active.isStale, isFalse);
        expect(active.isCachedOffline, isTrue);

        final history = await service.getRateHistory(limit: 10);
        expect(history, hasLength(2));
        expect(history.where((r) => r.isActive), hasLength(1));
        expect(history.firstWhere((r) => r.isActive).rateScaled10000, 361250);
        expect(history.firstWhere((r) => !r.isActive).rateScaled10000, 350000);
      },
    );

    test(
      'honest staleness detection for tcmb (>24h fetched / >3d published) and manual (>7d)',
      () async {
        final base = DateTime.utc(2026, 12, 20, 12, 0);

        // Insert TCMB cached row directly (no live network call).
        await db
            .into(db.exchangeRates)
            .insert(
              ExchangeRatesCompanion.insert(
                rateScaled10000: 354250,
                buyingRateScaled10000: const Value(352100),
                sellingRateScaled10000: const Value(354250),
                source: const Value(ExchangeRateService.sourceTcmb),
                rateType: const Value(ExchangeRateService.rateTypeForexSelling),
                publishedDate: base,
                fetchedAt: base,
                isManualOverride: const Value(false),
                isActive: const Value(true),
              ),
            );

        // Fresh within 24h fetch and 3d publish.
        final fresh = await service.getActiveRate(
          nowOverride: base.add(const Duration(hours: 12)),
        );
        expect(fresh!.isCachedOffline, isTrue);
        expect(fresh.isStale, isFalse);
        expect(fresh.stalenessReason, isNull);

        // Stale after 24h fetch age.
        final staleFetch = await service.getActiveRate(
          nowOverride: base.add(const Duration(hours: 25)),
        );
        expect(staleFetch!.isStale, isTrue);
        expect(staleFetch.stalenessReason, 'fetched_over_24h');

        // Replace with row fetched recently but published >3d ago.
        await db.delete(db.exchangeRates).go();
        await db
            .into(db.exchangeRates)
            .insert(
              ExchangeRatesCompanion.insert(
                rateScaled10000: 354250,
                source: const Value(ExchangeRateService.sourceTcmb),
                rateType: const Value(ExchangeRateService.rateTypeForexSelling),
                publishedDate: base.subtract(const Duration(days: 4)),
                fetchedAt: base,
                isManualOverride: const Value(false),
                isActive: const Value(true),
              ),
            );
        final stalePub = await service.getActiveRate(
          nowOverride: base.add(const Duration(hours: 2)),
        );
        expect(stalePub!.isStale, isTrue);
        expect(stalePub.stalenessReason, 'published_over_3d');

        // Manual rate staleness after >7 days.
        final manualRow = await service.setManualRate(
          rateScaled10000: 355000,
          publishedDate: base.subtract(const Duration(days: 8)),
        );
        final staleManual = await service.getActiveRate(nowOverride: base);
        expect(staleManual!.id, manualRow.id);
        expect(staleManual.isCachedOffline, isTrue);
        expect(staleManual.isStale, isTrue);
        expect(staleManual.stalenessReason, 'manual_older_than_7d');
      },
    );

    test(
      'computeInformationalAssetsInUsd never mutates account balances or transactions',
      () async {
        final now = DateTime(2026, 12, 20);
        final bankRepo = BankAccountRepository(db);
        final bankId = await bankRepo.createBank(name: 'Test Bank');
        final tryAccId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'TRY Acc',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 400000, // 4,000.00 TRY
        );
        final usdAccId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'USD Acc',
          currency: CurrencyCode.usd,
          openingBalanceMinor: 50000, // 500.00 USD
        );
        await db
            .into(db.transactions)
            .insert(
              TransactionsCompanion.insert(
                type: 'income',
                accountId: tryAccId,
                amountMinor: 100000, // +1,000.00 TRY -> 5,000.00 TRY
                currency: 'TRY',
                description: const Value('Bonus'),
                date: now,
              ),
            );

        final beforeTotals = await bankRepo.computeTotalsByCurrency();
        final beforeTxCount = (await db.select(db.transactions).get()).length;
        final beforeTryBal = await bankRepo.computeAccountBalanceMinor(
          tryAccId,
        );
        final beforeUsdBal = await bankRepo.computeAccountBalanceMinor(
          usdAccId,
        );

        final rateView = await service.setManualRate(
          rateScaled10000: 400000, // 40.0000 TRY/USD
          publishedDate: now,
        );
        final summary = service.computeInformationalAssetsInUsd(
          totals: beforeTotals,
          rateView: rateView,
        );

        expect(summary.isInformationalOnly, isTrue);
        expect(summary.tryBalanceMinor, 500000);
        expect(summary.usdBalanceMinor, 50000);
        expect(summary.convertedTryInUsdMinor, 12500); // 5000 / 40 = $125.00
        expect(summary.combinedTotalUsdMinor, 62500); // $625.00

        // DB state is 100% untouched.
        expect(
          await bankRepo.computeAccountBalanceMinor(tryAccId),
          beforeTryBal,
        );
        expect(
          await bankRepo.computeAccountBalanceMinor(usdAccId),
          beforeUsdBal,
        );
        expect((await db.select(db.transactions).get()).length, beforeTxCount);
      },
    );
  });

  group('Real temp-file v5 -> v6 SQLite migration', () {
    test(
      'migrates populated 34-table v5 DB to 36-table v6 with 100% data preservation',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('wm_mig_v5_v6_');
        try {
          final dbFile = File(p.join(tempDir.path, 'whatmash_v5.db'));
          final epoch =
              DateTime(2026, 4, 15, 10, 0).millisecondsSinceEpoch ~/ 1000;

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
              CREATE TABLE accounts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                bank_id INTEGER NOT NULL REFERENCES banks(id),
                name TEXT NOT NULL,
                account_type TEXT NOT NULL DEFAULT 'current',
                currency TEXT NOT NULL,
                opening_balance_minor INTEGER NOT NULL DEFAULT 0,
                masked_account_number TEXT,
                account_identifier TEXT,
                description TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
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
              CREATE TABLE app_settings (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL,
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE database_migrations (
                version INTEGER PRIMARY KEY NOT NULL,
                description TEXT NOT NULL,
                applied_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_income_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_expense_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_occurrences (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rule_kind TEXT NOT NULL,
                rule_id INTEGER NOT NULL,
                scheduled_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                status TEXT NOT NULL DEFAULT 'pending',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                resolved_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscriptions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                billing_frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                start_date INTEGER NOT NULL,
                next_billing_date INTEGER NOT NULL,
                cancellation_date INTEGER,
                account_id INTEGER REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                status TEXT NOT NULL DEFAULT 'active',
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                reminder_enabled INTEGER NOT NULL DEFAULT 1,
                reminder_days_before INTEGER NOT NULL DEFAULT 2,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscription_billing_periods (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                subscription_id INTEGER NOT NULL REFERENCES subscriptions(id) ON DELETE CASCADE,
                period_start INTEGER NOT NULL,
                period_end INTEGER NOT NULL,
                due_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'upcoming',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                paid_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_batches (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                status TEXT NOT NULL DEFAULT 'staging',
                total_files INTEGER NOT NULL DEFAULT 0,
                total_rows INTEGER NOT NULL DEFAULT 0,
                committed_rows INTEGER NOT NULL DEFAULT 0,
                skipped_rows INTEGER NOT NULL DEFAULT 0,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_files (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id INTEGER NOT NULL REFERENCES statement_import_batches(id) ON DELETE CASCADE,
                file_name TEXT NOT NULL,
                file_format TEXT NOT NULL,
                file_sha256 TEXT NOT NULL,
                selected_bank_id INTEGER REFERENCES banks(id),
                selected_account_id INTEGER REFERENCES accounts(id),
                selected_currency TEXT,
                parser_name TEXT NOT NULL,
                parser_confidence REAL NOT NULL DEFAULT 0.0,
                unsupported_fields_json TEXT NOT NULL DEFAULT '[]',
                detected_account_identifier TEXT,
                account_identity_status TEXT NOT NULL DEFAULT 'unmapped',
                detected_currency TEXT,
                period_start INTEGER,
                period_end INTEGER,
                reported_opening_balance_minor INTEGER,
                reported_closing_balance_minor INTEGER,
                raw_headers_json TEXT NOT NULL DEFAULT '[]',
                column_mapping_json TEXT,
                section_label TEXT,
                status TEXT NOT NULL DEFAULT 'pending_mapping',
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_rows (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                file_id INTEGER NOT NULL REFERENCES statement_import_files(id) ON DELETE CASCADE,
                row_index INTEGER NOT NULL,
                transaction_date INTEGER,
                posting_date INTEGER,
                raw_description TEXT NOT NULL DEFAULT '',
                normalized_description TEXT NOT NULL DEFAULT '',
                reference_id TEXT,
                counterparty TEXT,
                credit_minor INTEGER,
                debit_minor INTEGER,
                currency TEXT,
                running_balance_minor INTEGER,
                raw_row_json TEXT NOT NULL DEFAULT '{}',
                suggested_classification TEXT NOT NULL DEFAULT 'unclassified',
                user_classification TEXT,
                category_id INTEGER REFERENCES categories(id),
                duplicate_status TEXT NOT NULL DEFAULT 'none',
                duplicate_existing_tx_id INTEGER REFERENCES transactions(id),
                duplicate_decision TEXT NOT NULL DEFAULT 'pending',
                transfer_match_status TEXT NOT NULL DEFAULT 'none',
                matched_counterpart_row_id INTEGER,
                transfer_destination_account_id INTEGER REFERENCES accounts(id),
                is_reversal_or_cancelled INTEGER NOT NULL DEFAULT 0,
                is_uncertain INTEGER NOT NULL DEFAULT 0,
                uncertainty_reason TEXT,
                approval_status TEXT NOT NULL DEFAULT 'pending',
                committed_transaction_id INTEGER REFERENCES transactions(id),
                committed_transfer_id INTEGER REFERENCES transfers(id),
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_reconciliation_results (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                file_id INTEGER NOT NULL REFERENCES statement_import_files(id) ON DELETE CASCADE,
                reported_opening_minor INTEGER,
                reported_closing_minor INTEGER,
                total_credits_minor INTEGER NOT NULL DEFAULT 0,
                total_debits_minor INTEGER NOT NULL DEFAULT 0,
                expected_closing_minor INTEGER,
                difference_minor INTEGER,
                account_period_expected_minor INTEGER,
                status TEXT NOT NULL DEFAULT 'unavailable',
                suspicious_row_indices_json TEXT NOT NULL DEFAULT '[]',
                diagnostic_notes TEXT NOT NULL DEFAULT '',
                exceptional_override_confirmed INTEGER NOT NULL DEFAULT 0,
                exceptional_override_reason TEXT,
                computed_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_audit_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id INTEGER NOT NULL REFERENCES statement_import_batches(id) ON DELETE CASCADE,
                file_id INTEGER REFERENCES statement_import_files(id),
                row_id INTEGER REFERENCES statement_import_rows(id),
                event_type TEXT NOT NULL,
                details_json TEXT NOT NULL DEFAULT '{}',
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE todo_categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name_ar TEXT NOT NULL,
                name_tr TEXT NOT NULL,
                custom_name TEXT,
                icon_name TEXT NOT NULL DEFAULT 'checklist',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                sort_order INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                is_system INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE todo_tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                description TEXT,
                category_id INTEGER REFERENCES todo_categories(id) ON DELETE SET NULL,
                custom_category TEXT,
                priority TEXT NOT NULL DEFAULT 'medium',
                status TEXT NOT NULL DEFAULT 'pending',
                due_date INTEGER,
                reminder_at INTEGER,
                completed_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE todo_notification_settings (
                id INTEGER PRIMARY KEY NOT NULL,
                reminders_enabled INTEGER NOT NULL DEFAULT 1,
                upcoming_enabled INTEGER NOT NULL DEFAULT 1,
                upcoming_minutes_before INTEGER NOT NULL DEFAULT 60,
                overdue_enabled INTEGER NOT NULL DEFAULT 1,
                overdue_notify_hour INTEGER NOT NULL DEFAULT 9,
                overdue_notify_minute INTEGER NOT NULL DEFAULT 0,
                custom_templates_json TEXT NOT NULL DEFAULT '[]',
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE budgets (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,
                account_id INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
                currency TEXT NOT NULL,
                limit_minor INTEGER NOT NULL,
                warning_threshold_percent INTEGER NOT NULL DEFAULT 80,
                rollover_enabled INTEGER NOT NULL DEFAULT 0,
                is_active INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE budget_periods (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                budget_id INTEGER NOT NULL REFERENCES budgets(id) ON DELETE CASCADE,
                year INTEGER NOT NULL,
                month INTEGER NOT NULL,
                base_limit_minor INTEGER NOT NULL,
                rollover_minor INTEGER NOT NULL DEFAULT 0,
                effective_limit_minor INTEGER NOT NULL,
                alert80_sent_at INTEGER,
                alert100_sent_at INTEGER,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                UNIQUE (budget_id, year, month)
              );
              CREATE TABLE calendar_events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                description TEXT,
                event_type TEXT NOT NULL DEFAULT 'personal',
                start_at INTEGER NOT NULL,
                end_at INTEGER,
                is_all_day INTEGER NOT NULL DEFAULT 0,
                recurrence TEXT NOT NULL DEFAULT 'none',
                anchor_day INTEGER,
                reminder_minutes_before INTEGER,
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                status TEXT NOT NULL DEFAULT 'active',
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE savings_goals (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                target_amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                target_date INTEGER,
                allocation_mode TEXT NOT NULL DEFAULT 'virtual',
                linked_account_id INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
                status TEXT NOT NULL DEFAULT 'active',
                icon_name TEXT NOT NULL DEFAULT 'savings',
                color_hex TEXT NOT NULL DEFAULT '#059669',
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE savings_contributions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                goal_id INTEGER NOT NULL REFERENCES savings_goals(id) ON DELETE CASCADE,
                kind TEXT NOT NULL DEFAULT 'deposit',
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                contribution_date INTEGER NOT NULL,
                contribution_mode TEXT NOT NULL DEFAULT 'virtual_allocation',
                transfer_id INTEGER REFERENCES transfers(id) ON DELETE SET NULL,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE receipt_attachments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                transaction_id INTEGER REFERENCES transactions(id) ON DELETE SET NULL,
                category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,
                file_name TEXT NOT NULL,
                mime_type TEXT NOT NULL,
                relative_path TEXT NOT NULL,
                thumbnail_relative_path TEXT,
                file_size_bytes INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                receipt_date INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE transaction_allocations (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                transaction_id INTEGER NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
                category_id INTEGER NOT NULL REFERENCES categories(id),
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE monthly_review_snapshots (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                year INTEGER NOT NULL,
                month INTEGER NOT NULL,
                payload_json TEXT NOT NULL,
                data_fingerprint TEXT NOT NULL,
                is_outdated INTEGER NOT NULL DEFAULT 0,
                generated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                UNIQUE (year, month)
              );
            ''');

              // Record v1..v5 migrations.
              for (var v = 1; v <= 5; v++) {
                rawDb.execute(
                  "INSERT INTO database_migrations (version, description, applied_at) VALUES ($v, 'v$v migration', $epoch);",
                );
              }

              // Populate banks, TRY/USD accounts, categories, transactions, transfers.
              rawDb.execute(
                "INSERT INTO banks (id, name, type, created_at, updated_at) VALUES (1, 'Ziraat Bankası', 'bank', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO banks (id, name, type, created_at, updated_at) VALUES (2, 'Yapı Kredi', 'bank', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO accounts (id, bank_id, name, account_type, currency, opening_balance_minor, masked_account_number, created_at, updated_at) VALUES (1, 1, 'Ziraat TL', 'current', 'TRY', 1000000, '****1111', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO accounts (id, bank_id, name, account_type, currency, opening_balance_minor, masked_account_number, created_at, updated_at) VALUES (2, 1, 'Ziraat USD', 'savings', 'USD', 50000, '****2222', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO accounts (id, bank_id, name, account_type, currency, opening_balance_minor, masked_account_number, created_at, updated_at) VALUES (3, 2, 'YKB TL', 'current', 'TRY', 200000, '****3333', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO categories (id, name_ar, name_tr, kind, is_system, created_at, updated_at) VALUES (1, 'الراتب', 'Maaş', 'income', 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO categories (id, name_ar, name_tr, kind, is_system, created_at, updated_at) VALUES (2, 'الطعام', 'Yemek', 'expense', 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO categories (id, name_ar, name_tr, kind, is_system, created_at, updated_at) VALUES (3, 'الفواتير', 'Faturalar', 'expense', 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, category_id, amount_minor, currency, description, date, created_at, updated_at) VALUES (1, 'income', 1, 1, 500000, 'TRY', 'April Salary', $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, category_id, amount_minor, currency, description, date, created_at, updated_at) VALUES (2, 'expense', 2, 2, 10000, 'USD', 'USD Groceries', $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, category_id, amount_minor, currency, description, date, created_at, updated_at) VALUES (3, 'debt_repayment', 1, NULL, 50000, 'TRY', 'Repayment to Mehmet', $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transfers (id, source_account_id, destination_account_id, source_amount_minor, source_currency, destination_amount_minor, destination_currency, description, date, created_at, updated_at) VALUES (1, 1, 3, 100000, 'TRY', 100000, 'TRY', 'Ziraat -> YKB', $epoch, $epoch, $epoch);",
              );

              // Debts, installments, payments.
              rawDb.execute(
                "INSERT INTO debts (id, counterparty, principal_minor, currency, direction, created_date, linked_account_id, status, created_at, updated_at) VALUES (1, 'Mehmet', 200000, 'TRY', 'owed_by_me', $epoch, 1, 'partially_paid', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO debt_installments (id, debt_id, installment_number, amount_minor, paid_minor, due_date, status, created_at, updated_at) VALUES (1, 1, 1, 100000, 50000, $epoch, 'partially_paid', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO debt_payments (id, debt_id, installment_id, account_id, amount_minor, currency, payment_date, cash_transaction_id, created_at) VALUES (1, 1, 1, 1, 50000, 'TRY', $epoch, 3, $epoch);",
              );

              // Settings, statements, todo.
              rawDb.execute(
                "INSERT INTO app_settings (key, value, updated_at) VALUES ('locale', 'tr', $epoch);",
              );
              rawDb.execute(
                "INSERT INTO statement_import_batches (id, status, total_files, total_rows, committed_rows, skipped_rows, notes, created_at, updated_at) VALUES (1, 'committed', 1, 1, 1, 0, 'v5 batch', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO statement_import_files (id, batch_id, file_name, file_format, file_sha256, selected_bank_id, selected_account_id, selected_currency, parser_name, status, created_at, updated_at) VALUES (1, 1, 'ziraat_v5.csv', 'csv', '${'b' * 64}', 1, 1, 'TRY', 'ziraat_csv', 'committed', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO todo_categories (id, name_ar, name_tr, is_system, created_at, updated_at) VALUES (1, 'عمل', 'İş', 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO todo_tasks (id, title, category_id, priority, status, due_date, created_at, updated_at) VALUES (1, 'Finish v5 migration QA', 1, 'high', 'pending', $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO todo_notification_settings (id, reminders_enabled, updated_at) VALUES (1, 1, $epoch);",
              );

              // v5 tables populated: budgets, budget_periods, calendar_events, savings_goals,
              // savings_contributions, receipt_attachments, transaction_allocations, monthly_review_snapshots.
              rawDb.execute(
                "INSERT INTO budgets (id, name, category_id, account_id, currency, limit_minor, warning_threshold_percent, rollover_enabled, is_active, created_at, updated_at) VALUES (1, 'Monthly Food', 2, 1, 'TRY', 150000, 80, 1, 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO budget_periods (id, budget_id, year, month, base_limit_minor, rollover_minor, effective_limit_minor, created_at) VALUES (1, 1, 2026, 4, 150000, 10000, 160000, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO calendar_events (id, title, event_type, start_at, is_all_day, recurrence, status, created_at, updated_at) VALUES (1, 'Rent Due', 'bill', $epoch, 1, 'monthly', 'active', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO savings_goals (id, name, target_amount_minor, currency, allocation_mode, linked_account_id, status, created_at, updated_at) VALUES (1, 'Emergency Fund', 1000000, 'TRY', 'virtual', NULL, 'active', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO savings_contributions (id, goal_id, kind, amount_minor, currency, contribution_date, contribution_mode, created_at) VALUES (1, 1, 'deposit', 250000, 'TRY', $epoch, 'virtual_allocation', $epoch);",
              );
              rawDb.execute(
                "INSERT INTO receipt_attachments (id, transaction_id, category_id, file_name, mime_type, relative_path, file_size_bytes, sha256, receipt_date, created_at, updated_at) VALUES (1, 2, 2, 'receipt.jpg', 'image/jpeg', 'receipt_1.jpg', 1234, '${'c' * 64}', $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transaction_allocations (id, transaction_id, category_id, amount_minor, currency, created_at, updated_at) VALUES (1, 2, 2, 6000, 'USD', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transaction_allocations (id, transaction_id, category_id, amount_minor, currency, created_at, updated_at) VALUES (2, 2, 3, 4000, 'USD', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO monthly_review_snapshots (id, year, month, payload_json, data_fingerprint, is_outdated, generated_at) VALUES (1, 2026, 4, '{}', '${'d' * 64}', 0, $epoch);",
              );

              rawDb.execute('PRAGMA user_version = 5;');
            },
          );
          await rawExecutor.ensureOpen(_RawSchemaUser(5));
          await rawExecutor.close();

          // Reopen with v6 AppDatabase -> triggers real v5 -> v6 migration.
          final migratedDb = AppDatabase.forTesting(NativeDatabase(dbFile));
          try {
            final uv = await migratedDb
                .customSelect('PRAGMA user_version')
                .get();
            expect(uv.single.read<int>('user_version'), 6);

            final migs = await migratedDb
                .select(migratedDb.databaseMigrations)
                .get();
            expect(migs.map((m) => m.version).toSet(), {1, 2, 3, 4, 5, 6});

            final integrity = await migratedDb
                .customSelect('PRAGMA integrity_check')
                .get();
            expect(integrity.single.read<String>('integrity_check'), 'ok');

            final fk = await migratedDb
                .customSelect('PRAGMA foreign_key_check')
                .get();
            expect(fk, isEmpty);

            final tables = await migratedDb
                .customSelect(
                  "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
                )
                .get();
            expect(tables, hasLength(36));

            // Verify 100% existing balances & records preserved.
            final bankRepo = BankAccountRepository(migratedDb);
            // Account 1: 1000000 + 500000 - 50000 - 100000 = 1350000.
            expect(await bankRepo.computeAccountBalanceMinor(1), 1350000);
            // Account 2: 50000 - 10000 = 40000.
            expect(await bankRepo.computeAccountBalanceMinor(2), 40000);
            // Account 3: 200000 + 100000 = 300000.
            expect(await bankRepo.computeAccountBalanceMinor(3), 300000);

            final acc1 = (await bankRepo.getAccountById(1))!;
            expect(acc1.maskedAccountNumber, '****1111');
            expect(acc1.openingBalanceSource, 'manual');
            expect(acc1.isArchived, isFalse);

            final txList = await migratedDb
                .select(migratedDb.transactions)
                .get();
            expect(txList, hasLength(3));
            expect(txList.every((t) => !t.isVoided), isTrue);

            expect(
              await migratedDb.select(migratedDb.transfers).get(),
              hasLength(1),
            );
            final debt = (await DebtRepository(migratedDb).getDebtSummary(1))!;
            expect(debt.debt.counterparty, 'Mehmet');
            expect(
              await migratedDb.select(migratedDb.budgets).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.budgetPeriods).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.calendarEvents).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.savingsGoals).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.savingsContributions).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.receiptAttachments).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.transactionAllocations).get(),
              hasLength(2),
            );
            expect(
              await migratedDb.select(migratedDb.monthlyReviewSnapshots).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.todoTasks).get(),
              hasLength(1),
            );

            final impFile =
                (await migratedDb.select(migratedDb.statementImportFiles).get())
                    .single;
            expect(impFile.chainMismatchCount, 0);
            expect(impFile.openingBalanceProvenance, isNull);
            expect(impFile.rolledBackAt, isNull);

            // New v6 tables work cleanly.
            final rateService = ExchangeRateService(migratedDb);
            final manual = await rateService.setManualRate(
              rateScaled10000: 354250,
              publishedDate: DateTime.utc(2026, 4, 20),
            );
            expect(manual.rateScaled10000, 354250);

            await migratedDb
                .into(migratedDb.diagnosticSessionLogs)
                .insert(
                  DiagnosticSessionLogsCompanion.insert(
                    sessionId: 'mig-test-session',
                    eventType: 'session_started',
                  ),
                );
            expect(
              await migratedDb.select(migratedDb.diagnosticSessionLogs).get(),
              hasLength(1),
            );
          } finally {
            await migratedDb.close();
          }
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );
  });

  group('Backup v6 round-trip & legacy v5 restore', () {
    test(
      'plain & AES-256-GCM encrypted backup v6 preserves all new v6 fields and tables',
      () async {
        final srcDb = AppDatabase.forTesting(
          DatabaseConnection(
            NativeDatabase.memory(),
            closeStreamsSynchronously: true,
          ),
        );
        final plainDstDb = AppDatabase.forTesting(
          DatabaseConnection(
            NativeDatabase.memory(),
            closeStreamsSynchronously: true,
          ),
        );
        final encDstDb = AppDatabase.forTesting(
          DatabaseConnection(
            NativeDatabase.memory(),
            closeStreamsSynchronously: true,
          ),
        );

        try {
          final anchorDate = DateTime.utc(2026, 4, 1, 9, 0);
          final reconDate = DateTime.utc(2026, 4, 15, 14, 30);
          final voidDate = DateTime.utc(2026, 4, 16, 11, 0);
          final rollbackDate = DateTime.utc(2026, 4, 17, 16, 0);

          final bankId = await srcDb
              .into(srcDb.banks)
              .insert(
                BanksCompanion.insert(
                  name: 'Backup v6 Bank',
                  createdAt: Value(anchorDate),
                  updatedAt: Value(anchorDate),
                ),
              );
          final accountId = await srcDb
              .into(srcDb.accounts)
              .insert(
                AccountsCompanion.insert(
                  bankId: bankId,
                  name: 'Anchored Account',
                  currency: 'TRY',
                  openingBalanceMinor: const Value(800000),
                  openingBalanceDate: Value(anchorDate),
                  openingBalanceSource: const Value('bank_confirmed'),
                  lastReconciledAt: Value(reconDate),
                  lastStatementBalanceMinor: const Value(950000),
                  lastStatementBalanceDate: Value(reconDate),
                  isArchived: const Value(true),
                  createdAt: Value(anchorDate),
                  updatedAt: Value(reconDate),
                ),
              );
          final origTxId = await srcDb
              .into(srcDb.transactions)
              .insert(
                TransactionsCompanion.insert(
                  type: 'expense',
                  accountId: accountId,
                  amountMinor: 50000,
                  currency: 'TRY',
                  description: const Value('Original charge'),
                  date: anchorDate,
                  isVoided: const Value(true),
                  voidedAt: Value(voidDate),
                  voidReason: const Value('Duplicate charge'),
                  createdAt: Value(anchorDate),
                  updatedAt: Value(voidDate),
                ),
              );
          await srcDb
              .into(srcDb.transactions)
              .insert(
                TransactionsCompanion.insert(
                  type: 'income',
                  accountId: accountId,
                  amountMinor: 50000,
                  currency: 'TRY',
                  description: const Value('Reversal entry'),
                  date: voidDate,
                  reversalOfTransactionId: Value(origTxId),
                  createdAt: Value(voidDate),
                  updatedAt: Value(voidDate),
                ),
              );
          final batchId = await srcDb
              .into(srcDb.statementImportBatches)
              .insert(
                StatementImportBatchesCompanion.insert(
                  status: const Value('rolled_back'),
                  totalFiles: const Value(1),
                  createdAt: Value(anchorDate),
                  updatedAt: Value(rollbackDate),
                ),
              );
          await srcDb
              .into(srcDb.statementImportFiles)
              .insert(
                StatementImportFilesCompanion.insert(
                  batchId: batchId,
                  fileName: 'rolled_back.xlsx',
                  fileFormat: 'xlsx',
                  fileSha256: 'e' * 64,
                  selectedBankId: Value(bankId),
                  selectedAccountId: Value(accountId),
                  selectedCurrency: const Value('TRY'),
                  parserName: 'ziraat_excel',
                  openingBalanceProvenance: const Value(
                    'inferred_from_oldest_row',
                  ),
                  inferredOpeningBalanceDate: Value(anchorDate),
                  chainMismatchCount: const Value(2),
                  rolledBackAt: Value(rollbackDate),
                  status: const Value('failed'),
                  createdAt: Value(anchorDate),
                  updatedAt: Value(rollbackDate),
                ),
              );
          await srcDb
              .into(srcDb.exchangeRates)
              .insert(
                ExchangeRatesCompanion.insert(
                  rateScaled10000: 354250,
                  buyingRateScaled10000: const Value(352100),
                  sellingRateScaled10000: const Value(354250),
                  source: const Value('tcmb'),
                  rateType: const Value('reference_forex_selling'),
                  publishedDate: anchorDate,
                  fetchedAt: reconDate,
                  isManualOverride: const Value(false),
                  isActive: const Value(true),
                  notes: const Value('Bulten: 2026/100'),
                  createdAt: Value(reconDate),
                ),
              );
          await srcDb
              .into(srcDb.diagnosticSessionLogs)
              .insert(
                DiagnosticSessionLogsCompanion.insert(
                  sessionId: 'sess-backup-v6',
                  eventType: 'tool_called',
                  clientInfo: const Value('127.0.0.1'),
                  toolName: const Value('get_app_health'),
                  scope: const Value('read_only'),
                  detailsJson: const Value('{"ok":true}'),
                  createdAt: Value(reconDate),
                ),
              );

          final backupService = BackupService(srcDb);
          final plainJson = await backupService.exportToJsonString(
            includeAttachments: false,
          );
          final decodedRoot = jsonDecode(plainJson) as Map<String, dynamic>;
          expect(decodedRoot['schemaVersion'], 6);

          final encryptedJson = await backupService.exportToJsonString(
            password: 'StrongPassword!123',
            includeAttachments: false,
          );
          final encRoot = jsonDecode(encryptedJson) as Map<String, dynamic>;
          expect(encRoot['format'], BackupService.encryptedFormat);

          // Wrong password rejected.
          await expectLater(
            () => BackupService(
              encDstDb,
            ).restoreFromRawString(encryptedJson, password: 'WrongPassword'),
            throwsA(isA<Exception>()),
          );

          // Plain restore.
          await BackupService(plainDstDb).restoreFromRawString(plainJson);
          // Encrypted restore.
          await BackupService(
            encDstDb,
          ).restoreFromRawString(encryptedJson, password: 'StrongPassword!123');

          for (final dstDb in [plainDstDb, encDstDb]) {
            final acc = (await dstDb.select(dstDb.accounts).get()).single;
            expect(acc.openingBalanceDate?.toUtc(), anchorDate);
            expect(acc.openingBalanceSource, 'bank_confirmed');
            expect(acc.lastReconciledAt?.toUtc(), reconDate);
            expect(acc.lastStatementBalanceMinor, 950000);
            expect(acc.lastStatementBalanceDate?.toUtc(), reconDate);
            expect(acc.isArchived, isTrue);

            final txs = await (dstDb.select(
              dstDb.transactions,
            )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
            expect(txs, hasLength(2));
            expect(txs[0].isVoided, isTrue);
            expect(txs[0].voidedAt?.toUtc(), voidDate);
            expect(txs[0].voidReason, 'Duplicate charge');
            expect(txs[1].reversalOfTransactionId, txs[0].id);

            final imp =
                (await dstDb.select(dstDb.statementImportFiles).get()).single;
            expect(imp.openingBalanceProvenance, 'inferred_from_oldest_row');
            expect(imp.inferredOpeningBalanceDate?.toUtc(), anchorDate);
            expect(imp.chainMismatchCount, 2);
            expect(imp.rolledBackAt?.toUtc(), rollbackDate);

            final rates = await dstDb.select(dstDb.exchangeRates).get();
            expect(rates, hasLength(1));
            expect(rates.single.rateScaled10000, 354250);
            expect(rates.single.buyingRateScaled10000, 352100);
            expect(rates.single.sellingRateScaled10000, 354250);
            expect(rates.single.notes, 'Bulten: 2026/100');

            final logs = await dstDb.select(dstDb.diagnosticSessionLogs).get();
            expect(logs, hasLength(1));
            expect(logs.single.sessionId, 'sess-backup-v6');
            expect(logs.single.toolName, 'get_app_health');
            expect(logs.single.detailsJson, '{"ok":true}');
          }
        } finally {
          await srcDb.close();
          await plainDstDb.close();
          await encDstDb.close();
        }
      },
    );

    test(
      'restores legacy schemaVersion=5 backup JSON missing v6 fields and tables',
      () async {
        final db = AppDatabase.forTesting(
          DatabaseConnection(
            NativeDatabase.memory(),
            closeStreamsSynchronously: true,
          ),
        );
        try {
          final nowIso = DateTime.utc(2026, 4, 10, 12, 0).toIso8601String();
          final v5Data = <String, List<Map<String, dynamic>>>{
            'banks': [
              {
                'id': 1,
                'name': 'Legacy v5 Bank',
                'type': 'bank',
                'colorHex': '#0F766E',
                'iconName': 'account_balance',
                'notes': null,
                'isActive': true,
                'createdAt': nowIso,
                'updatedAt': nowIso,
              },
            ],
            'accounts': [
              {
                'id': 1,
                'bankId': 1,
                'name': 'Legacy v5 Account',
                'accountType': 'current',
                'currency': 'TRY',
                'openingBalanceMinor': 450000,
                'maskedAccountNumber': '****5555',
                'accountIdentifier': null,
                'description': null,
                'isActive': true,
                'createdAt': nowIso,
                'updatedAt': nowIso,
              },
            ],
            'categories': [],
            'transactions': [
              {
                'id': 1,
                'type': 'income',
                'accountId': 1,
                'categoryId': null,
                'amountMinor': 150000,
                'currency': 'TRY',
                'description': 'Legacy salary',
                'date': nowIso,
                'notes': null,
                'reference': null,
                'source': 'manual',
                'dedupeKey': null,
                'createdAt': nowIso,
                'updatedAt': nowIso,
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
              {'key': 'locale', 'value': 'tr', 'updatedAt': nowIso},
            ],
            'recurring_income_rules': [],
            'recurring_expense_rules': [],
            'recurring_occurrences': [],
            'subscriptions': [],
            'subscription_billing_periods': [],
            'statement_import_batches': [
              {
                'id': 1,
                'status': 'committed',
                'totalFiles': 1,
                'totalRows': 0,
                'committedRows': 0,
                'skippedRows': 0,
                'notes': null,
                'createdAt': nowIso,
                'updatedAt': nowIso,
              },
            ],
            'statement_import_files': [
              {
                'id': 1,
                'batchId': 1,
                'fileName': 'legacy_v5.csv',
                'fileFormat': 'csv',
                'fileSha256': 'f' * 64,
                'selectedBankId': 1,
                'selectedAccountId': 1,
                'selectedCurrency': 'TRY',
                'parserName': 'ziraat_csv',
                'parserConfidence': 0.9,
                'unsupportedFieldsJson': '[]',
                'detectedAccountIdentifier': null,
                'accountIdentityStatus': 'verified',
                'detectedCurrency': 'TRY',
                'periodStart': null,
                'periodEnd': null,
                'reportedOpeningBalanceMinor': 450000,
                'reportedClosingBalanceMinor': 600000,
                'rawHeadersJson': '[]',
                'columnMappingJson': null,
                'sectionLabel': null,
                'status': 'committed',
                'createdAt': nowIso,
                'updatedAt': nowIso,
              },
            ],
            'statement_import_rows': [],
            'statement_reconciliation_results': [],
            'statement_import_audit_logs': [],
            'todo_categories': [],
            'todo_tasks': [],
            'todo_notification_settings': [],
            'budgets': [],
            'budget_periods': [],
            'calendar_events': [],
            'savings_goals': [],
            'savings_contributions': [],
            'receipt_attachments': [],
            'transaction_allocations': [],
            'monthly_review_snapshots': [],
          };

          final legacyBackup = jsonEncode({
            'format': BackupService.plainFormat,
            'schemaVersion': 5,
            'exportedAt': nowIso,
            'checksum': _computeBackupChecksum(v5Data),
            'data': v5Data,
          });

          await BackupService(db).restoreFromRawString(legacyBackup);

          final bankRepo = BankAccountRepository(db);
          expect(await bankRepo.computeAccountBalanceMinor(1), 600000);
          final acc = (await bankRepo.getAccountById(1))!;
          expect(acc.openingBalanceSource, 'manual');
          expect(acc.isArchived, isFalse);
          expect(acc.openingBalanceDate, isNull);

          final tx = (await db.select(db.transactions).get()).single;
          expect(tx.isVoided, isFalse);
          expect(tx.voidedAt, isNull);
          expect(tx.reversalOfTransactionId, isNull);

          final imp = (await db.select(db.statementImportFiles).get()).single;
          expect(imp.chainMismatchCount, 0);
          expect(imp.openingBalanceProvenance, isNull);
          expect(imp.rolledBackAt, isNull);

          expect(await db.select(db.exchangeRates).get(), isEmpty);
          expect(await db.select(db.diagnosticSessionLogs).get(), isEmpty);
        } finally {
          await db.close();
        }
      },
    );
  });
}
