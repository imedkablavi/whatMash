import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/errors/diagnostic_error.dart';
import 'package:whatmash/core/l10n/app_localizations.dart';
import 'package:whatmash/core/theme/app_theme.dart';
import 'package:whatmash/core/updates/manifest_verifier.dart';
import 'package:whatmash/core/updates/update_public_key.dart';
import 'package:whatmash/services/native_bridge_service.dart';
import 'package:whatmash/ui/widgets/diagnostic_error_card.dart';

Future<({SimpleKeyPair keyPair, String publicKeyBase64})> _genKeyPair() async {
  final pair = await Ed25519().newKeyPair();
  final pub = await pair.extractPublicKey();
  return (keyPair: pair, publicKeyBase64: base64Encode(pub.bytes));
}

Future<Map<String, dynamic>> _signManifest({
  required SimpleKeyPair keyPair,
  required int versionCode,
  String versionName = '1.2.8',
  int minCompatibleVersionCode = 1,
  String channel = 'lan_dev',
  String packageId = UpdatePublicKey.expectedPackageId,
}) async {
  final payload = <String, dynamic>{
    'packageId': packageId,
    'versionName': versionName,
    'versionCode': versionCode,
    'apkFilename': 'whatmash-$versionName.apk',
    'apkEndpoint': '/apk/whatmash-$versionName.apk',
    'apkFileSize': 12345678,
    'sha256': 'a' * 64,
    'minCompatibleVersionCode': minCompatibleVersionCode,
    'dbSchemaVersion': 6,
    'releaseDate': '2026-12-25T00:00:00Z',
    'changelog': 'QA test release $versionCode',
    'channel': channel,
  };
  final canonical = canonicalJson(payload);
  final sig = await Ed25519().sign(utf8.encode(canonical), keyPair: keyPair);
  return <String, dynamic>{
    ...payload,
    'signatureAlgorithm': 'Ed25519',
    'signature': base64Encode(sig.bytes),
  };
}

Widget _wrapCard({required Widget child, required Locale locale}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    theme: AppTheme.light(),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  );
}

void main() {
  // ---------------------------------------------------------------------------
  // 1. PackageInstallerStatusMapper — all 10 Android statuses + unknown/null
  // ---------------------------------------------------------------------------
  group('PackageInstallerStatusMapper', () {
    final expectedMappings =
        <
          int,
          ({
            String statusName,
            String stateCode,
            String errorCode,
            bool retryable,
          })
        >{
          -1: (
            statusName: 'STATUS_PENDING_USER_ACTION',
            stateCode: 'installPendingUserAction',
            errorCode: WhatMashErrorCodes.updateInstallFailed,
            retryable: true,
          ),
          0: (
            statusName: 'STATUS_SUCCESS',
            stateCode: 'installSucceeded',
            errorCode: WhatMashErrorCodes.none,
            retryable: false,
          ),
          1: (
            statusName: 'STATUS_FAILURE',
            stateCode: 'installFailed',
            errorCode: WhatMashErrorCodes.updateInstallFailed,
            retryable: true,
          ),
          2: (
            statusName: 'STATUS_FAILURE_BLOCKED',
            stateCode: 'installBlocked',
            errorCode: WhatMashErrorCodes.updateInstallBlocked,
            retryable: true,
          ),
          3: (
            statusName: 'STATUS_FAILURE_ABORTED',
            stateCode: 'installCancelled',
            errorCode: WhatMashErrorCodes.updateInstallUserCancelled,
            retryable: true,
          ),
          4: (
            statusName: 'STATUS_FAILURE_INVALID',
            stateCode: 'installInvalid',
            errorCode: WhatMashErrorCodes.updateApkInvalid,
            retryable: true,
          ),
          5: (
            statusName: 'STATUS_FAILURE_CONFLICT',
            stateCode: 'installConflict',
            errorCode: WhatMashErrorCodes.updateInstallConflict,
            retryable: false,
          ),
          6: (
            statusName: 'STATUS_FAILURE_STORAGE',
            stateCode: 'installStorageFailure',
            errorCode: WhatMashErrorCodes.updateInstallStorageFailure,
            retryable: true,
          ),
          7: (
            statusName: 'STATUS_FAILURE_INCOMPATIBLE',
            stateCode: 'installIncompatible',
            errorCode: WhatMashErrorCodes.updateInstallIncompatible,
            retryable: false,
          ),
          8: (
            statusName: 'STATUS_FAILURE_TIMEOUT',
            stateCode: 'installTimeout',
            errorCode: WhatMashErrorCodes.updateInstallTimeout,
            retryable: true,
          ),
        };

    for (final entry in expectedMappings.entries) {
      test('maps status ${entry.key} -> ${entry.value.statusName}', () {
        final err = PackageInstallerStatusMapper.fromNativeStatus(
          entry.key,
          sessionId: 42,
          attemptId: 'att-1',
        );
        expect(err.nativeStatusCode, entry.key);
        expect(err.nativeStatusName, entry.value.statusName);
        expect(err.stateCode, entry.value.stateCode);
        expect(err.errorCode, entry.value.errorCode);
        expect(err.retryable, entry.value.retryable);
        expect(err.domain, ErrorDomain.update);
        expect(err.contextDetails['sessionId'], '42');
        expect(err.contextDetails['attemptId'], 'att-1');
        expect(err.diagnosticId, startsWith('WM-'));
      });
    }

    test(
      'status 8 is explicitly install timeout, distinct from versionCode 8',
      () {
        final err = PackageInstallerStatusMapper.fromNativeStatus(
          8,
          extraContext: {'targetVersionCode': '8'},
        );
        expect(err.errorCode, 'update_install_timeout');
        expect(err.nativeStatusName, 'STATUS_FAILURE_TIMEOUT');
        expect(err.retryable, isTrue);
        expect(err.nativeStatusCode, 8);
        expect(err.contextDetails['targetVersionCode'], '8');
      },
    );

    test('maps unknown integer and null cleanly to STATUS_UNKNOWN', () {
      for (final raw in [99, -999, null]) {
        final err = PackageInstallerStatusMapper.fromNativeStatus(raw);
        expect(err.nativeStatusCode, raw);
        expect(err.nativeStatusName, 'STATUS_UNKNOWN');
        expect(err.stateCode, 'installFailed');
        expect(err.errorCode, WhatMashErrorCodes.updateInstallFailed);
        expect(err.retryable, isTrue);
      }
    });
  });

  // ---------------------------------------------------------------------------
  // 2. DiagnosticSanitizer
  // ---------------------------------------------------------------------------
  group('DiagnosticSanitizer', () {
    test(
      'redacts Turkish IBAN, card numbers, credentials, and Bearer tokens',
      () {
        const iban = 'TR33 0006 1005 1978 6457 8413 26';
        const card = '4543 6000 1234 5678';
        const raw =
            'Fail iban=$iban card=$card password=MySuperPassword '
            'token=abc123def456 secret=top_secret_val '
            'Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig';

        final clean = DiagnosticSanitizer.sanitize(raw);
        expect(clean, isNot(contains('0006 1005')));
        expect(clean, isNot(contains('4543 6000')));
        expect(clean, isNot(contains('MySuperPassword')));
        expect(clean, isNot(contains('abc123def456')));
        expect(clean, isNot(contains('top_secret_val')));
        expect(clean, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
        expect(clean, contains('[REDACTED_IBAN]'));
        expect(clean, contains('[REDACTED_CARD]'));
        expect(clean, contains('[REDACTED]'));
        expect(clean.length, lessThanOrEqualTo(DiagnosticSanitizer.maxLength));
      },
    );

    test('clamps output strictly to <= 400 characters', () {
      final veryLong = 'X' * 1200;
      final clean = DiagnosticSanitizer.sanitize(veryLong);
      expect(clean.length, DiagnosticSanitizer.maxLength);
      expect(clean.endsWith('...'), isTrue);
    });

    test('sanitizeContext redacts sensitive keys unconditionally', () {
      final ctx = DiagnosticSanitizer.sanitizeContext({
        'password': 'plain-password',
        'iban': 'TR330006100519786457841326',
        'attemptId': 'att-42',
      });
      expect(ctx['password'], '[REDACTED]');
      expect(ctx['iban'], '[REDACTED]');
      expect(ctx['attemptId'], 'att-42');
    });
  });

  // ---------------------------------------------------------------------------
  // 3. WhatMashErrorLocalizer — all WhatMashErrorCodes in AR & TR
  // ---------------------------------------------------------------------------
  group('WhatMashErrorLocalizer', () {
    const allCodes = <String>[
      WhatMashErrorCodes.none,
      WhatMashErrorCodes.transactionInvalidAmount,
      WhatMashErrorCodes.transactionAccountNotFound,
      WhatMashErrorCodes.transactionCurrencyMismatch,
      WhatMashErrorCodes.transactionDuplicate,
      WhatMashErrorCodes.balanceReconciliationFailed,
      WhatMashErrorCodes.statementInvalidFormat,
      WhatMashErrorCodes.statementFileTooLarge,
      WhatMashErrorCodes.statementDecompressionLimitExceeded,
      WhatMashErrorCodes.statementDuplicateUnresolved,
      WhatMashErrorCodes.transferPartnerNotApproved,
      WhatMashErrorCodes.databaseIntegrityFailed,
      WhatMashErrorCodes.backupEncryptionFailed,
      WhatMashErrorCodes.backupVerificationFailed,
      WhatMashErrorCodes.updateWifiRequired,
      WhatMashErrorCodes.updateServerNotFound,
      WhatMashErrorCodes.updateTlsPinFailed,
      WhatMashErrorCodes.updateManifestInvalid,
      WhatMashErrorCodes.updateManifestSignatureInvalid,
      WhatMashErrorCodes.updateVersionSame,
      WhatMashErrorCodes.updateDowngradeRejected,
      WhatMashErrorCodes.updateReplayRejected,
      WhatMashErrorCodes.updateDownloadHashMismatch,
      WhatMashErrorCodes.updateApkInvalid,
      WhatMashErrorCodes.updateSigningCertificateMismatch,
      WhatMashErrorCodes.updateInstallPermissionDenied,
      WhatMashErrorCodes.updateInstallUserCancelled,
      WhatMashErrorCodes.updateInstallTimeout,
      WhatMashErrorCodes.updateInstallBlocked,
      WhatMashErrorCodes.updateInstallConflict,
      WhatMashErrorCodes.updateInstallStorageFailure,
      WhatMashErrorCodes.updateInstallIncompatible,
      WhatMashErrorCodes.updateInstallFailed,
      WhatMashErrorCodes.updatePostInstallVersionMismatch,
      WhatMashErrorCodes.updatePostInstallDatabaseIntegrityFailed,
    ];

    test(
      'produces non-empty distinct AR and TR messages for all error codes',
      () {
        for (final code in allCodes) {
          final err = AppDiagnosticError.create(
            stateCode: 'testState',
            errorCode: code,
            domain: ErrorDomain.update,
            phase: 'test',
            retryable: true,
            severity: ErrorSeverity.recoverable,
            technicalCause: 'Test cause for $code',
          );
          final ar = WhatMashErrorLocalizer.localize(err, isTurkish: false);
          final tr = WhatMashErrorLocalizer.localize(err, isTurkish: true);

          expect(
            ar.title.trim(),
            isNotEmpty,
            reason: 'AR title empty for $code',
          );
          expect(
            ar.explanation.trim(),
            isNotEmpty,
            reason: 'AR exp empty for $code',
          );
          expect(
            ar.recoveryAction.trim(),
            isNotEmpty,
            reason: 'AR rec empty for $code',
          );

          expect(
            tr.title.trim(),
            isNotEmpty,
            reason: 'TR title empty for $code',
          );
          expect(
            tr.explanation.trim(),
            isNotEmpty,
            reason: 'TR exp empty for $code',
          );
          expect(
            tr.recoveryAction.trim(),
            isNotEmpty,
            reason: 'TR rec empty for $code',
          );

          expect(
            ar.title,
            isNot(equals(tr.title)),
            reason: 'AR==TR title for $code',
          );
          expect(
            ar.explanation,
            isNot(equals(tr.explanation)),
            reason: 'AR==TR explanation for $code',
          );
          // Never silently fall back to the generic "unexpected error" copy.
          expect(
            tr.title,
            isNot('Beklenmeyen Hata'),
            reason: 'missing TR for $code',
          );
          expect(
            ar.title,
            isNot('خطأ غير متوقع'),
            reason: 'missing AR for $code',
          );
        }
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 4. DiagnosticErrorCard widget tests (AR RTL & TR LTR)
  // ---------------------------------------------------------------------------
  group('DiagnosticErrorCard widget', () {
    testWidgets(
      'renders AR RTL with retry button, expands technical diagnostics without stack trace',
      (tester) async {
        var retried = false;
        final err = PackageInstallerStatusMapper.fromNativeStatus(
          8,
          nativeMessage: 'Session timed out after 60s',
          sessionId: 77,
        );

        await tester.pumpWidget(
          _wrapCard(
            locale: const Locale('ar'),
            child: DiagnosticErrorCard(
              error: err,
              onRetry: () => retried = true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          Directionality.of(tester.element(find.byType(DiagnosticErrorCard))),
          TextDirection.rtl,
        );

        final retryButton = find.widgetWithText(FilledButton, 'إعادة المحاولة');
        expect(retryButton, findsOneWidget);
        await tester.tap(retryButton);
        expect(retried, isTrue);

        // Expand technical diagnostics tile
        await tester.tap(find.text('التفاصيل التقنية للتشخيص'));
        await tester.pumpAndSettle();

        expect(find.text(err.errorCode), findsOneWidget);
        expect(find.text(err.stateCode), findsOneWidget);
        expect(
          find.text('${err.nativeStatusCode} (${err.nativeStatusName})'),
          findsOneWidget,
        );
        expect(find.text(err.diagnosticId), findsOneWidget);
        expect(find.textContaining('StackTrace'), findsNothing);
        expect(find.textContaining('#0      '), findsNothing);
      },
    );

    testWidgets(
      'renders TR LTR and hides retry button when non-retryable or onRetry is null',
      (tester) async {
        final nonRetryable = PackageInstallerStatusMapper.fromNativeStatus(5);
        await tester.pumpWidget(
          _wrapCard(
            locale: const Locale('tr'),
            child: DiagnosticErrorCard(error: nonRetryable, onRetry: () {}),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          Directionality.of(tester.element(find.byType(DiagnosticErrorCard))),
          TextDirection.ltr,
        );
        expect(find.widgetWithText(FilledButton, 'Yeniden Dene'), findsNothing);
        expect(find.text('Manuel işlem gerekir'), findsOneWidget);

        // Also hide retry button when retryable=true but onRetry==null
        final retryable = PackageInstallerStatusMapper.fromNativeStatus(8);
        await tester.pumpWidget(
          _wrapCard(
            locale: const Locale('tr'),
            child: DiagnosticErrorCard(error: retryable, onRetry: null),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.widgetWithText(FilledButton, 'Yeniden Dene'), findsNothing);

        // Expand TR technical diagnostics
        await tester.tap(find.text('Teknik Tanılama'));
        await tester.pumpAndSettle();
        expect(find.text(retryable.errorCode), findsOneWidget);
        expect(find.text(retryable.stateCode), findsOneWidget);
        expect(find.text('8 (STATUS_FAILURE_TIMEOUT)'), findsOneWidget);
        expect(find.text(retryable.diagnosticId), findsOneWidget);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 5. ManifestVerifier — all 9 §9 version scenarios
  // ---------------------------------------------------------------------------
  group('ManifestVerifier §9 version scenarios', () {
    late SimpleKeyPair keyPair;
    late ManifestVerifier verifier;

    setUp(() async {
      final keys = await _genKeyPair();
      keyPair = keys.keyPair;
      verifier = ManifestVerifier(publicKeyBase64: keys.publicKeyBase64);
    });

    test('1. 7 -> 8 with highestInstalled=7 is valid', () async {
      final m = await _signManifest(keyPair: keyPair, versionCode: 8);
      final r = await verifier.verify(
        rawManifest: m,
        installedVersionCode: 7,
        highestVerifiedVersionCode: 7,
        expectedChannel: 'lan_dev',
      );
      expect(r.isValid, isTrue);
      expect(r.manifest?.versionCode, 8);
    });

    test('2. 8 -> 8 returns same_version', () async {
      final m = await _signManifest(keyPair: keyPair, versionCode: 8);
      final r = await verifier.verify(
        rawManifest: m,
        installedVersionCode: 8,
        highestVerifiedVersionCode: 8,
      );
      expect(r.isValid, isFalse);
      expect(r.errorCode, 'same_version');
    });

    test('3. 9 -> 8 returns downgrade_rejected', () async {
      final m = await _signManifest(keyPair: keyPair, versionCode: 8);
      final r = await verifier.verify(
        rawManifest: m,
        installedVersionCode: 9,
        highestVerifiedVersionCode: 9,
      );
      expect(r.isValid, isFalse);
      expect(r.errorCode, 'downgrade_rejected');
    });

    test(
      '4. 7 -> 8 with highestInstalled=8 and no pending returns replay_rejected',
      () async {
        final m = await _signManifest(keyPair: keyPair, versionCode: 8);
        final r = await verifier.verify(
          rawManifest: m,
          installedVersionCode: 7,
          highestVerifiedVersionCode: 8,
        );
        expect(r.isValid, isFalse);
        expect(r.errorCode, 'replay_rejected');
      },
    );

    test(
      '5. 7 -> 8 with highestInstalled=7, legacyHighestVerified=8 and authorizedPendingVersionCode=8 is valid retry; highestInstalled=8 rejects',
      () async {
        final m = await _signManifest(keyPair: keyPair, versionCode: 8);
        final rLegacyRetry = await verifier.verify(
          rawManifest: m,
          installedVersionCode: 7,
          highestInstalledVersionCode: 7,
          legacyHighestVerifiedVersionCode: 8,
          authorizedPendingVersionCode: 8,
        );
        expect(rLegacyRetry.isValid, isTrue);
        expect(rLegacyRetry.usedPendingAuthorization, isTrue);
        expect(rLegacyRetry.manifest?.versionCode, 8);

        final rInstalledBlock = await verifier.verify(
          rawManifest: m,
          installedVersionCode: 7,
          highestInstalledVersionCode: 8,
          authorizedPendingVersionCode: 8,
        );
        expect(rInstalledBlock.isValid, isFalse);
        expect(rInstalledBlock.errorCode, 'replay_rejected');
      },
    );

    test(
      '6. 7 -> 8 with highestInstalled=9 and mismatched pending=9 returns replay_rejected',
      () async {
        final m = await _signManifest(keyPair: keyPair, versionCode: 8);
        final r = await verifier.verify(
          rawManifest: m,
          installedVersionCode: 7,
          highestVerifiedVersionCode: 9,
          authorizedPendingVersionCode: 9,
        );
        expect(r.isValid, isFalse);
        expect(r.errorCode, 'replay_rejected');
      },
    );

    test(
      '7. 8 -> 8 even with authorizedPendingVersionCode=8 still returns same_version',
      () async {
        final m = await _signManifest(keyPair: keyPair, versionCode: 8);
        final r = await verifier.verify(
          rawManifest: m,
          installedVersionCode: 8,
          highestVerifiedVersionCode: 8,
          authorizedPendingVersionCode: 8,
        );
        expect(r.isValid, isFalse);
        expect(r.errorCode, 'same_version');
      },
    );

    test(
      '8. 9 -> 8 even with authorizedPendingVersionCode=8 still returns downgrade_rejected',
      () async {
        final m = await _signManifest(keyPair: keyPair, versionCode: 8);
        final r = await verifier.verify(
          rawManifest: m,
          installedVersionCode: 9,
          highestVerifiedVersionCode: 9,
          authorizedPendingVersionCode: 8,
        );
        expect(r.isValid, isFalse);
        expect(r.errorCode, 'downgrade_rejected');
      },
    );

    test(
      '9. invalid_version_code (0) and incompatible_version rejected',
      () async {
        final zero = await _signManifest(keyPair: keyPair, versionCode: 0);
        final rZero = await verifier.verify(
          rawManifest: zero,
          installedVersionCode: 7,
          highestVerifiedVersionCode: 7,
        );
        expect(rZero.isValid, isFalse);
        expect(rZero.errorCode, 'invalid_version_code');

        final incompat = await _signManifest(
          keyPair: keyPair,
          versionCode: 10,
          minCompatibleVersionCode: 8,
        );
        final rIncompat = await verifier.verify(
          rawManifest: incompat,
          installedVersionCode: 7,
          highestVerifiedVersionCode: 7,
        );
        expect(rIncompat.isValid, isFalse);
        expect(rIncompat.errorCode, 'incompatible_version');
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 6. ApkInstallLaunchResult.fromRaw — typed Map & legacy bool
  // ---------------------------------------------------------------------------
  group('ApkInstallLaunchResult.fromRaw', () {
    test('handles typed Map payload accurately', () {
      final res = ApkInstallLaunchResult.fromRaw({
        'launched': true,
        'sessionId': 123,
        'attemptId': 'att-99',
        'errorCode': null,
        'nativeStatusCode': -1,
        'nativeStatusName': 'STATUS_PENDING_USER_ACTION',
        'nativeStatusMessage': 'Awaiting user',
        'phase': 'commit',
      });
      expect(res.launched, isTrue);
      expect(res.sessionId, 123);
      expect(res.attemptId, 'att-99');
      expect(res.errorCode, isNull);
      expect(res.nativeStatusCode, -1);
      expect(res.nativeStatusName, 'STATUS_PENDING_USER_ACTION');
      expect(res.nativeStatusMessage, 'Awaiting user');
      expect(res.phase, 'commit');
    });

    test('handles legacy bool values and null fallback', () {
      final t = ApkInstallLaunchResult.fromRaw(true);
      expect(t.launched, isTrue);
      expect(t.sessionId, isNull);
      expect(t.errorCode, isNull);

      final f = ApkInstallLaunchResult.fromRaw(false);
      expect(f.launched, isFalse);
      expect(f.errorCode, isNull);

      final n = ApkInstallLaunchResult.fromRaw(null);
      expect(n.launched, isFalse);
      expect(n.errorCode, 'install_launch_failed');
    });
  });
}
