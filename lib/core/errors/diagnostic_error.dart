import 'package:flutter/foundation.dart';

/// High-level functional domain where a diagnostic error originated.
enum ErrorDomain {
  finance,
  transaction,
  import,
  database,
  backup,
  network,
  security,
  update,
}

/// Severity classification used for presentation and escalation decisions.
enum ErrorSeverity { info, warning, recoverable, critical }

/// Canonical semantic error codes shared across WhatMash layers.
abstract final class WhatMashErrorCodes {
  static const String none = 'none';

  // Transactions & finance
  static const String transactionInvalidAmount = 'transaction_invalid_amount';
  static const String transactionAccountNotFound =
      'transaction_account_not_found';
  static const String transactionCurrencyMismatch =
      'transaction_currency_mismatch';
  static const String transactionDuplicate = 'transaction_duplicate';
  static const String balanceReconciliationFailed =
      'balance_reconciliation_failed';

  // Statement import & transfer matching
  static const String statementInvalidFormat = 'statement_invalid_format';
  static const String statementFileTooLarge = 'statement_file_too_large';
  static const String statementDecompressionLimitExceeded =
      'statement_decompression_limit_exceeded';
  static const String statementDuplicateUnresolved =
      'statement_duplicate_unresolved';
  static const String transferPartnerNotApproved =
      'transfer_partner_not_approved';

  // Database & backups
  static const String databaseIntegrityFailed = 'database_integrity_failed';
  static const String backupEncryptionFailed = 'backup_encryption_failed';
  static const String backupVerificationFailed = 'backup_verification_failed';

  // Update & Android PackageInstaller lifecycle
  static const String updateWifiRequired = 'update_wifi_required';
  static const String updateServerNotFound = 'update_server_not_found';
  static const String updateTlsPinFailed = 'update_tls_pin_failed';
  static const String updateManifestInvalid = 'update_manifest_invalid';
  static const String updateManifestSignatureInvalid =
      'update_manifest_signature_invalid';
  static const String updateVersionSame = 'update_version_same';
  static const String updateDowngradeRejected = 'update_downgrade_rejected';
  static const String updateReplayRejected = 'update_replay_rejected';
  static const String updateDownloadHashMismatch =
      'update_download_hash_mismatch';
  static const String updateApkInvalid = 'update_apk_invalid';
  static const String updateSigningCertificateMismatch =
      'update_signing_certificate_mismatch';
  static const String updateInstallPermissionDenied =
      'update_install_permission_denied';
  static const String updateInstallUserCancelled =
      'update_install_user_cancelled';
  static const String updateInstallTimeout = 'update_install_timeout';
  static const String updateInstallBlocked = 'update_install_blocked';
  static const String updateInstallConflict = 'update_install_conflict';
  static const String updateInstallStorageFailure =
      'update_install_storage_failure';
  static const String updateInstallIncompatible = 'update_install_incompatible';
  static const String updateInstallFailed = 'update_install_failed';
  static const String updatePostInstallVersionMismatch =
      'update_post_install_version_mismatch';
  static const String updatePostInstallDatabaseIntegrityFailed =
      'update_post_install_database_integrity_failed';
}

/// Sanitizes diagnostic text and context maps to prevent leaking secrets,
/// tokens, passwords, IBANs, or card numbers.
class DiagnosticSanitizer {
  DiagnosticSanitizer._();

  static const int maxLength = 400;
  static const String _redacted = '[REDACTED]';
  static const String _redactedIban = '[REDACTED_IBAN]';
  static const String _redactedCard = '[REDACTED_CARD]';

  // Turkish IBAN (TR + 2 check digits + 22 alphanumeric chars, optional spaces).
  static final RegExp _turkishIbanPattern = RegExp(
    r'\bTR\d{2}(?:[\s-]?[0-9A-Za-z]){16,26}\b',
    caseSensitive: false,
  );

  // Generic ISO 13616 IBAN candidate; filtered further in replaceAllMapped to
  // avoid false positives on benign identifiers.
  static final RegExp _genericIbanPattern = RegExp(
    r'\b[A-Z]{2}\d{2}(?:[\s-]?[A-Z0-9]{4}){2,7}(?:[\s-]?[A-Z0-9]{1,4})?\b',
    caseSensitive: false,
  );

  // 13–19 digit payment card candidates with optional spaces or hyphens.
  static final RegExp _cardNumberPattern = RegExp(r'\b(?:\d[\s-]?){12,18}\d\b');

  // Bearer / Basic / Token authorization headers/values.
  static final RegExp _authSchemePattern = RegExp(
    r'\b(Bearer|Basic|Token)\s+[^\s,;\]\)]+',
    caseSensitive: false,
  );

  // URL userinfo credentials (e.g. https://user:pass@host).
  static final RegExp _urlUserInfoPattern = RegExp(r'(://)[^/@\s]+@');

  // JWT tokens (header.payload.signature).
  static final RegExp _jwtPattern = RegExp(
    r'\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b',
  );

  // Email addresses.
  static final RegExp _emailPattern = RegExp(
    r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b',
  );

  // Key=value, key: value, or JSON-quoted "key": "value" credentials.
  static final RegExp _credentialPairPattern = RegExp(
    r'''(["']?(?:password|passwd|pwd|token|access[_-]?token|refresh[_-]?token|id[_-]?token|secret|client[_-]?secret|pairing[_-]?secret|api[_-]?key|x-api-key|authorization|cookie|set-cookie|passphrase|pin|private[_-]?key|signing[_-]?key|encryption[_-]?key)["']?\s*([=:])\s*)(?:"[^"]*"|'[^']*'|[^\s,&;\r\n\]\)]+)''',
    caseSensitive: false,
  );

  // Dart/JVM stack trace frames and app-private absolute paths.
  static final RegExp _stackFramePattern = RegExp(
    r'(?:#\d+\s+\S+\s*\([^\)]*\)|\bat\s+[\w.$]+\([^\)]*\))',
  );
  static final RegExp _appPathPattern = RegExp(
    r'(?:/data/(?:user|data)/\d*/?[A-Za-z0-9._/-]+|/var/home/[^\s,;]+|/home/[A-Za-z0-9._-]+/[^\s,;]+)',
  );

  static final RegExp _whitespacePattern = RegExp(r'[\r\n\t]+');
  static final RegExp _digitPattern = RegExp(r'\d');

  static final Set<String> _sensitiveContextKeys = {
    'password',
    'passwd',
    'pwd',
    'token',
    'accesstoken',
    'refreshtoken',
    'idtoken',
    'secret',
    'clientsecret',
    'apikey',
    'authorization',
    'bearer',
    'cookie',
    'credential',
    'credentials',
    'iban',
    'card',
    'cardnumber',
    'pan',
    'pin',
    'passphrase',
    'privatekey',
    'signingkey',
    'encryptionkey',
  };

  /// Redacts sensitive values from [input] and clamps length to `<= 400`.
  static String sanitize(String? input) {
    if (input == null) return '';
    var text = input.replaceAll(_whitespacePattern, ' ').trim();
    if (text.isEmpty) return '';

    text = text.replaceAllMapped(
      _urlUserInfoPattern,
      (match) => '${match.group(1)}$_redacted@',
    );

    text = text.replaceAllMapped(
      _authSchemePattern,
      (match) => '${match.group(1)} $_redacted',
    );

    text = text.replaceAllMapped(
      _credentialPairPattern,
      (match) => '${match.group(1)}$_redacted',
    );

    text = text.replaceAll(_jwtPattern, _redacted);
    text = text.replaceAll(_emailPattern, _redacted);
    text = text.replaceAll(_stackFramePattern, '');
    text = text.replaceAll(_appPathPattern, '[PATH]');

    text = text.replaceAll(_turkishIbanPattern, _redactedIban);

    text = text.replaceAllMapped(_genericIbanPattern, (match) {
      final raw = match.group(0)!;
      final compact = raw.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
      if (compact.length < 15 || compact.length > 34) return raw;
      if (compact.startsWith('WM') || compact.startsWith('ID')) return raw;
      final digitCount = _digitPattern.allMatches(compact).length;
      if (digitCount < 8) return raw;
      return _redactedIban;
    });

    text = text.replaceAllMapped(_cardNumberPattern, (match) {
      final raw = match.group(0)!;
      // Preserve WhatMash correlation IDs (WM-<13-digit epochMs>-<hex>).
      final prefixStart = match.start >= 3 ? match.start - 3 : 0;
      if (match.start >= 3 &&
          text.substring(prefixStart, match.start).toUpperCase() == 'WM-') {
        return raw;
      }
      final digits = raw.replaceAll(RegExp(r'[\s-]'), '');
      if (digits.length < 13 || digits.length > 19) return raw;
      final isGroupedCard =
          RegExp(r'^\d{4}[\s-]\d{4}[\s-]\d{4}[\s-]\d{4}$').hasMatch(raw) ||
          RegExp(r'^3[47]\d{2}[\s-]\d{6}[\s-]\d{5}$').hasMatch(raw);
      if (isGroupedCard || _passesLuhn(digits)) {
        return _redactedCard;
      }
      return raw;
    });

    if (text.length > maxLength) {
      text = '${text.substring(0, maxLength - 3)}...';
    }
    return text;
  }

  static bool _passesLuhn(String digits) {
    var sum = 0;
    var doubleNext = false;
    for (var i = digits.length - 1; i >= 0; i--) {
      var d = digits.codeUnitAt(i) - 48;
      if (doubleNext) {
        d *= 2;
        if (d > 9) d -= 9;
      }
      sum += d;
      doubleNext = !doubleNext;
    }
    return sum % 10 == 0;
  }

  /// Sanitizes a nullable message, returning `null` if input is null or blank.
  static String? sanitizeNullable(String? input) {
    if (input == null) return null;
    final cleaned = sanitize(input);
    return cleaned.isEmpty ? null : cleaned;
  }

  /// Returns an unmodifiable copy of [details] with sensitive keys redacted
  /// and all values sanitized and clamped.
  static Map<String, String> sanitizeContext(Map<String, String> details) {
    if (details.isEmpty) return const {};
    final cleaned = <String, String>{};
    for (final entry in details.entries) {
      final key = sanitize(entry.key);
      if (key.isEmpty) continue;
      if (_isSensitiveKey(key)) {
        cleaned[key] = _redacted;
      } else {
        cleaned[key] = sanitize(entry.value);
      }
    }
    return Map<String, String>.unmodifiable(cleaned);
  }

  static bool _isSensitiveKey(String key) {
    final normalized = key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (_sensitiveContextKeys.contains(normalized)) return true;
    return normalized.contains('password') ||
        normalized.contains('passwd') ||
        normalized.contains('secret') ||
        normalized.contains('token') ||
        normalized.contains('iban') ||
        normalized.contains('cardnumber') ||
        normalized.contains('passphrase') ||
        normalized.contains('privatekey') ||
        normalized.contains('apikey');
  }
}

/// Structured, sanitized diagnostic error record safe to persist, log, or
/// display in user-facing diagnostic views.
@immutable
class AppDiagnosticError {
  const AppDiagnosticError({
    required this.stateCode,
    required this.errorCode,
    this.nativeStatusCode,
    this.nativeStatusName,
    this.nativeStatusMessage,
    required this.domain,
    required this.phase,
    required this.retryable,
    required this.severity,
    required this.diagnosticId,
    required this.technicalCause,
    required this.occurredAt,
    this.contextDetails = const {},
  });

  static int _idCounter = 0;

  /// Generates a unique correlation ID in the form `WM-<epochMs>-<hex>`.
  static String generateDiagnosticId({DateTime? timestamp}) {
    final nowMs = (timestamp ?? DateTime.now().toUtc()).millisecondsSinceEpoch;
    _idCounter = (_idCounter + 1) & 0xFFFF;
    final seq = _idCounter.toRadixString(16).toUpperCase().padLeft(4, '0');
    return 'WM-$nowMs-$seq';
  }

  /// Creates a sanitized diagnostic error with auto-generated [diagnosticId]
  /// and UTC [occurredAt] when omitted.
  factory AppDiagnosticError.create({
    required String stateCode,
    required String errorCode,
    int? nativeStatusCode,
    String? nativeStatusName,
    String? nativeStatusMessage,
    required ErrorDomain domain,
    required String phase,
    required bool retryable,
    required ErrorSeverity severity,
    String? diagnosticId,
    required String technicalCause,
    DateTime? occurredAt,
    Map<String, String> contextDetails = const {},
  }) {
    final utcNow = (occurredAt ?? DateTime.now()).toUtc();
    final safeId = (diagnosticId != null && diagnosticId.trim().isNotEmpty)
        ? DiagnosticSanitizer.sanitize(diagnosticId)
        : generateDiagnosticId(timestamp: utcNow);

    return AppDiagnosticError(
      stateCode: DiagnosticSanitizer.sanitize(stateCode),
      errorCode: DiagnosticSanitizer.sanitize(errorCode),
      nativeStatusCode: nativeStatusCode,
      nativeStatusName: DiagnosticSanitizer.sanitizeNullable(nativeStatusName),
      nativeStatusMessage: DiagnosticSanitizer.sanitizeNullable(
        nativeStatusMessage,
      ),
      domain: domain,
      phase: DiagnosticSanitizer.sanitize(phase),
      retryable: retryable,
      severity: severity,
      diagnosticId: safeId,
      technicalCause: DiagnosticSanitizer.sanitize(technicalCause),
      occurredAt: utcNow,
      contextDetails: DiagnosticSanitizer.sanitizeContext(contextDetails),
    );
  }

  final String stateCode;
  final String errorCode;
  final int? nativeStatusCode;
  final String? nativeStatusName;
  final String? nativeStatusMessage;
  final ErrorDomain domain;
  final String phase;
  final bool retryable;
  final ErrorSeverity severity;
  final String diagnosticId;
  final String technicalCause;
  final DateTime occurredAt;
  final Map<String, String> contextDetails;

  /// Returns a sanitized copy with updated fields.
  AppDiagnosticError copyWith({
    String? stateCode,
    String? errorCode,
    int? nativeStatusCode,
    String? nativeStatusName,
    String? nativeStatusMessage,
    ErrorDomain? domain,
    String? phase,
    bool? retryable,
    ErrorSeverity? severity,
    String? diagnosticId,
    String? technicalCause,
    DateTime? occurredAt,
    Map<String, String>? contextDetails,
  }) {
    return AppDiagnosticError.create(
      stateCode: stateCode ?? this.stateCode,
      errorCode: errorCode ?? this.errorCode,
      nativeStatusCode: nativeStatusCode ?? this.nativeStatusCode,
      nativeStatusName: nativeStatusName ?? this.nativeStatusName,
      nativeStatusMessage: nativeStatusMessage ?? this.nativeStatusMessage,
      domain: domain ?? this.domain,
      phase: phase ?? this.phase,
      retryable: retryable ?? this.retryable,
      severity: severity ?? this.severity,
      diagnosticId: diagnosticId ?? this.diagnosticId,
      technicalCause: technicalCause ?? this.technicalCause,
      occurredAt: occurredAt ?? this.occurredAt,
      contextDetails: contextDetails ?? this.contextDetails,
    );
  }

  /// Safe JSON-compatible map for structured logging or diagnostic export.
  Map<String, dynamic> toDiagnosticMap() {
    final safeNativeMessage = DiagnosticSanitizer.sanitizeNullable(
      nativeStatusMessage,
    );
    final safeContext = DiagnosticSanitizer.sanitizeContext(contextDetails);
    return <String, dynamic>{
      'diagnosticId': DiagnosticSanitizer.sanitize(diagnosticId),
      'errorCode': DiagnosticSanitizer.sanitize(errorCode),
      'stateCode': DiagnosticSanitizer.sanitize(stateCode),
      'domain': domain.name,
      'phase': DiagnosticSanitizer.sanitize(phase),
      'severity': severity.name,
      'retryable': retryable,
      'nativeStatusCode': nativeStatusCode,
      'nativeStatusName': DiagnosticSanitizer.sanitizeNullable(
        nativeStatusName,
      ),
      'nativeStatusMessage': safeNativeMessage,
      'technicalCause': DiagnosticSanitizer.sanitize(technicalCause),
      'occurredAt': occurredAt.toUtc().toIso8601String(),
      'contextDetails': safeContext,
    };
  }

  @override
  String toString() =>
      'AppDiagnosticError(id=$diagnosticId, code=$errorCode, '
      'state=$stateCode, domain=${domain.name}, phase=$phase, '
      'severity=${severity.name}, retryable=$retryable)';
}

/// Maps Android `PackageInstaller.STATUS_*` integer constants into structured
/// [AppDiagnosticError] records.
class PackageInstallerStatusMapper {
  PackageInstallerStatusMapper._();

  static const int statusPendingUserAction = -1;
  static const int statusSuccess = 0;
  static const int statusFailure = 1;
  static const int statusFailureBlocked = 2;
  static const int statusFailureAborted = 3;
  static const int statusFailureInvalid = 4;
  static const int statusFailureConflict = 5;
  static const int statusFailureStorage = 6;
  static const int statusFailureIncompatible = 7;
  static const int statusFailureTimeout = 8;

  /// First Android API level defining `PackageInstaller.STATUS_FAILURE_TIMEOUT` (8).
  static const int apiLevelTimeoutIntroduced = 34;

  /// Canonical Android status constant name for [statusCode].
  ///
  /// On Android API levels below 34, numeric status `8` is NOT defined as
  /// `STATUS_FAILURE_TIMEOUT` and must be reported as `STATUS_UNKNOWN_8`.
  static String statusNameFor(int? statusCode, {int? androidSdkInt}) {
    if (statusCode == statusFailureTimeout &&
        androidSdkInt != null &&
        androidSdkInt < apiLevelTimeoutIntroduced) {
      return 'STATUS_UNKNOWN_$statusCode';
    }
    return switch (statusCode) {
      statusPendingUserAction => 'STATUS_PENDING_USER_ACTION',
      statusSuccess => 'STATUS_SUCCESS',
      statusFailure => 'STATUS_FAILURE',
      statusFailureBlocked => 'STATUS_FAILURE_BLOCKED',
      statusFailureAborted => 'STATUS_FAILURE_ABORTED',
      statusFailureInvalid => 'STATUS_FAILURE_INVALID',
      statusFailureConflict => 'STATUS_FAILURE_CONFLICT',
      statusFailureStorage => 'STATUS_FAILURE_STORAGE',
      statusFailureIncompatible => 'STATUS_FAILURE_INCOMPATIBLE',
      statusFailureTimeout => 'STATUS_FAILURE_TIMEOUT',
      _ => 'STATUS_UNKNOWN',
    };
  }

  /// Converts a native Android `PackageInstaller` status code into a
  /// sanitized [AppDiagnosticError].
  static AppDiagnosticError fromNativeStatus(
    int? statusCode, {
    int? androidSdkInt,
    String? nativeMessage,
    String phase = 'install',
    int? sessionId,
    String? attemptId,
    Map<String, String> extraContext = const {},
  }) {
    final isTimeoutSupported =
        androidSdkInt == null || androidSdkInt >= apiLevelTimeoutIntroduced;
    final statusName = statusNameFor(statusCode, androidSdkInt: androidSdkInt);
    final sanitizedMessage = DiagnosticSanitizer.sanitizeNullable(
      nativeMessage,
    );

    final context = <String, String>{...extraContext};
    if (sessionId != null) {
      context['sessionId'] = sessionId.toString();
    }
    if (attemptId != null && attemptId.trim().isNotEmpty) {
      context['attemptId'] = attemptId.trim();
    }
    if (androidSdkInt != null) {
      context['androidSdkInt'] = androidSdkInt.toString();
    }

    final ({
      String stateCode,
      String errorCode,
      ErrorSeverity severity,
      bool retryable,
      String defaultCause,
    })
    mapping = (statusCode == statusFailureTimeout && !isTimeoutSupported)
        ? (
            stateCode: 'installFailed',
            errorCode: WhatMashErrorCodes.updateInstallFailed,
            severity: ErrorSeverity.recoverable,
            retryable: true,
            defaultCause:
                'PackageInstaller returned an unrecognized status code '
                '($statusCode / $statusName on API $androidSdkInt).',
          )
        : switch (statusCode) {
            statusPendingUserAction => (
              stateCode: 'installPendingUserAction',
              errorCode: WhatMashErrorCodes.updateInstallFailed,
              severity: ErrorSeverity.warning,
              retryable: true,
              defaultCause:
                  'PackageInstaller requested user confirmation ($statusName).',
            ),
            statusSuccess => (
              stateCode: 'installSucceeded',
              errorCode: WhatMashErrorCodes.none,
              severity: ErrorSeverity.info,
              retryable: false,
              defaultCause:
                  'PackageInstaller completed successfully ($statusName).',
            ),
            statusFailure => (
              stateCode: 'installFailed',
              errorCode: WhatMashErrorCodes.updateInstallFailed,
              severity: ErrorSeverity.recoverable,
              retryable: true,
              defaultCause:
                  'PackageInstaller reported a generic failure ($statusName).',
            ),
            statusFailureBlocked => (
              stateCode: 'installBlocked',
              errorCode: WhatMashErrorCodes.updateInstallBlocked,
              severity: ErrorSeverity.recoverable,
              retryable: true,
              defaultCause:
                  'PackageInstaller blocked the update installation ($statusName).',
            ),
            statusFailureAborted => (
              stateCode: 'installCancelled',
              errorCode: WhatMashErrorCodes.updateInstallUserCancelled,
              severity: ErrorSeverity.warning,
              retryable: true,
              defaultCause:
                  'PackageInstaller session was aborted by the user or system ($statusName).',
            ),
            statusFailureInvalid => (
              stateCode: 'installInvalid',
              errorCode: WhatMashErrorCodes.updateApkInvalid,
              severity: ErrorSeverity.critical,
              retryable: true,
              defaultCause:
                  'PackageInstaller rejected an invalid APK ($statusName).',
            ),
            statusFailureConflict => (
              stateCode: 'installConflict',
              errorCode: WhatMashErrorCodes.updateInstallConflict,
              severity: ErrorSeverity.critical,
              retryable: false,
              defaultCause:
                  'PackageInstaller detected a package or signature conflict ($statusName).',
            ),
            statusFailureStorage => (
              stateCode: 'installStorageFailure',
              errorCode: WhatMashErrorCodes.updateInstallStorageFailure,
              severity: ErrorSeverity.recoverable,
              retryable: true,
              defaultCause:
                  'PackageInstaller failed due to insufficient storage ($statusName).',
            ),
            statusFailureIncompatible => (
              stateCode: 'installIncompatible',
              errorCode: WhatMashErrorCodes.updateInstallIncompatible,
              severity: ErrorSeverity.critical,
              retryable: false,
              defaultCause:
                  'PackageInstaller reported device or ABI incompatibility ($statusName).',
            ),
            statusFailureTimeout => (
              stateCode: 'installTimeout',
              errorCode: WhatMashErrorCodes.updateInstallTimeout,
              severity: ErrorSeverity.recoverable,
              retryable: true,
              defaultCause: 'PackageInstaller session timed out ($statusName).',
            ),
            _ => (
              stateCode: 'installFailed',
              errorCode: WhatMashErrorCodes.updateInstallFailed,
              severity: ErrorSeverity.recoverable,
              retryable: true,
              defaultCause:
                  'PackageInstaller returned an unrecognized status code '
                  '(${statusCode ?? 'null'} / $statusName).',
            ),
          };

    return AppDiagnosticError.create(
      stateCode: mapping.stateCode,
      errorCode: mapping.errorCode,
      nativeStatusCode: statusCode,
      nativeStatusName: statusName,
      nativeStatusMessage: sanitizedMessage,
      domain: ErrorDomain.update,
      phase: phase,
      retryable: mapping.retryable,
      severity: mapping.severity,
      technicalCause: sanitizedMessage ?? mapping.defaultCause,
      contextDetails: context,
    );
  }
}

/// Localized presentation strings for an [AppDiagnosticError].
@immutable
class LocalizedDiagnosticText {
  const LocalizedDiagnosticText({
    required this.title,
    required this.explanation,
    required this.recoveryAction,
    required this.operationLabel,
  });

  final String title;
  final String explanation;
  final String recoveryAction;
  final String operationLabel;
}

/// Provides Arabic and Turkish user-facing copy for every canonical
/// [WhatMashErrorCodes] entry without coupling callers to `app_localizations`.
class WhatMashErrorLocalizer {
  WhatMashErrorLocalizer._();

  static String domainLabel(ErrorDomain domain, {required bool isTurkish}) {
    return switch (domain) {
      ErrorDomain.finance => isTurkish ? 'Finans' : 'المالية',
      ErrorDomain.transaction => isTurkish ? 'İşlem' : 'معاملة مالية',
      ErrorDomain.import => isTurkish ? 'İçe Aktarma' : 'الاستيراد',
      ErrorDomain.database => isTurkish ? 'Veritabanı' : 'قاعدة البيانات',
      ErrorDomain.backup => isTurkish ? 'Yedekleme' : 'النسخ الاحتياطي',
      ErrorDomain.network => isTurkish ? 'Ağ' : 'الشبكة',
      ErrorDomain.security => isTurkish ? 'Güvenlik' : 'الأمان',
      ErrorDomain.update => isTurkish ? 'Güncelleme' : 'التحديث',
    };
  }

  static String severityLabel(
    ErrorSeverity severity, {
    required bool isTurkish,
  }) {
    return switch (severity) {
      ErrorSeverity.info => isTurkish ? 'Bilgi' : 'معلومة',
      ErrorSeverity.warning => isTurkish ? 'Uyarı' : 'تحذير',
      ErrorSeverity.recoverable =>
        isTurkish ? 'Düzeltilebilir' : 'قابل للاستعادة',
      ErrorSeverity.critical => isTurkish ? 'Kritik' : 'حرج',
    };
  }

  static LocalizedDiagnosticText localize(
    AppDiagnosticError error, {
    required bool isTurkish,
  }) {
    final op = _operationLabel(error.domain, isTurkish: isTurkish);
    final entry = _catalog[error.errorCode];
    if (entry != null) {
      return isTurkish
          ? LocalizedDiagnosticText(
              title: entry.trTitle,
              explanation: entry.trExplanation,
              recoveryAction: entry.trRecovery,
              operationLabel: op,
            )
          : LocalizedDiagnosticText(
              title: entry.arTitle,
              explanation: entry.arExplanation,
              recoveryAction: entry.arRecovery,
              operationLabel: op,
            );
    }

    return isTurkish
        ? LocalizedDiagnosticText(
            title: 'Beklenmeyen Hata',
            explanation:
                'İşlem tamamlanamadı. Aşağıdaki tanılama koduyla sorunu inceleyebilirsiniz.',
            recoveryAction:
                'İşlemi yeniden deneyin. Sorun sürerse tanılama ayrıntılarını paylaşın.',
            operationLabel: op,
          )
        : LocalizedDiagnosticText(
            title: 'خطأ غير متوقع',
            explanation:
                'تعذّر إتمام العملية. يمكنك مراجعة تفاصيل التشخيص أدناه.',
            recoveryAction:
                'أعد المحاولة. إذا استمرت المشكلة، شارك معرّف التشخيص للدعم.',
            operationLabel: op,
          );
  }

  static String _operationLabel(ErrorDomain domain, {required bool isTurkish}) {
    return domainLabel(domain, isTurkish: isTurkish);
  }

  static const Map<String, _LocalizedEntry> _catalog = {
    WhatMashErrorCodes.none: _LocalizedEntry(
      arTitle: 'تمت العملية بنجاح',
      arExplanation: 'اكتملت العملية دون تسجيل أي خطأ.',
      arRecovery: 'لا يلزم اتخاذ أي إجراء.',
      trTitle: 'İşlem Başarılı',
      trExplanation: 'İşlem herhangi bir hata olmadan tamamlandı.',
      trRecovery: 'Ek bir işlem gerekmiyor.',
    ),
    WhatMashErrorCodes.transactionInvalidAmount: _LocalizedEntry(
      arTitle: 'مبلغ المعاملة غير صالح',
      arExplanation: 'يجب أن يكون المبلغ رقماً صحيحاً وأكبر من صفر.',
      arRecovery: 'أدخل مبلغاً صحيحاً موجباً ثم أعد الحفظ.',
      trTitle: 'Geçersiz İşlem Tutarı',
      trExplanation: 'İşlem tutarı sıfırdan büyük geçerli bir sayı olmalıdır.',
      trRecovery: 'Pozitif ve geçerli bir tutar girip tekrar kaydedin.',
    ),
    WhatMashErrorCodes.transactionAccountNotFound: _LocalizedEntry(
      arTitle: 'الحساب غير موجود',
      arExplanation: 'تعذّر العثور على الحساب المحدد لهذه المعاملة.',
      arRecovery: 'اختر حساباً نشطاً موجوداً أو حدّث قائمة الحسابات.',
      trTitle: 'Hesap Bulunamadı',
      trExplanation: 'Bu işlem için seçilen hesap bulunamadı.',
      trRecovery: 'Mevcut ve etkin bir hesap seçin veya listeyi yenileyin.',
    ),
    WhatMashErrorCodes.transactionCurrencyMismatch: _LocalizedEntry(
      arTitle: 'عدم تطابق العملة',
      arExplanation: 'عملة المعاملة لا تطابق عملة الحساب المختار.',
      arRecovery: 'غيّر عملة المعاملة أو اختر حساباً بنفس العملة.',
      trTitle: 'Para Birimi Uyuşmazlığı',
      trExplanation:
          'İşlem para birimi seçilen hesabın para birimiyle uyuşmuyor.',
      trRecovery:
          'Para birimini değiştirin veya aynı para birimli hesap seçin.',
    ),
    WhatMashErrorCodes.transactionDuplicate: _LocalizedEntry(
      arTitle: 'معاملة مكررة',
      arExplanation: 'يبدو أن هذه المعاملة مسجّلة مسبقاً في السجل.',
      arRecovery: 'تحقق من سجل المعاملات قبل إضافة عملية جديدة.',
      trTitle: 'Yinelenen İşlem',
      trExplanation: 'Bu işlemin daha önce kaydedildiği görülüyor.',
      trRecovery: 'Yeniden eklemeden önce işlem geçmişini kontrol edin.',
    ),
    WhatMashErrorCodes.balanceReconciliationFailed: _LocalizedEntry(
      arTitle: 'فشل مطابقة الرصيد',
      arExplanation: 'الرصيد المحسوب لا يتطابق مع رصيد الحساب أو كشف البنك.',
      arRecovery: 'راجع المعاملات الأخيرة والرصيد الافتتاحي وأعد المطابقة.',
      trTitle: 'Bakiye Mutabakatı Başarısız',
      trExplanation:
          'Hesaplanan bakiye, hesap veya ekstre bakiyesiyle eşleşmiyor.',
      trRecovery:
          'Son işlemleri ve açılış bakiyesini kontrol edip yeniden deneyin.',
    ),
    WhatMashErrorCodes.statementInvalidFormat: _LocalizedEntry(
      arTitle: 'صيغة كشف الحساب غير مدعومة',
      arExplanation:
          'تعذّر قراءة ملف كشف الحساب لأن صيغته غير صالحة أو غير مدعومة.',
      arRecovery: 'صدّر الكشف بصيغة PDF أو Excel/CSV مدعومة ثم أعد الاستيراد.',
      trTitle: 'Geçersiz Ekstre Formatı',
      trExplanation:
          'Ekstre dosyası desteklenmediği veya bozuk olduğu için okunamadı.',
      trRecovery:
          'Ekstreyi desteklenen PDF veya Excel/CSV formatında dışa aktarıp tekrar deneyin.',
    ),
    WhatMashErrorCodes.statementFileTooLarge: _LocalizedEntry(
      arTitle: 'حجم ملف الكشف كبير جداً',
      arExplanation: 'يتجاوز الملف الحد الأقصى المسموح به للاستيراد الآمن.',
      arRecovery: 'قسّم كشف الحساب إلى فترات أصغر ثم استورد كل ملف على حدة.',
      trTitle: 'Ekstre Dosyası Çok Büyük',
      trExplanation:
          'Dosya güvenli içe aktarma için izin verilen boyut sınırını aşıyor.',
      trRecovery: 'Ekstreyi daha küçük tarih aralıklarına bölerek içe aktarın.',
    ),
    WhatMashErrorCodes.statementDecompressionLimitExceeded: _LocalizedEntry(
      arTitle: 'تجاوز حد فك الضغط',
      arExplanation:
          'تم إيقاف قراءة الملف المضغوط لحماية الجهاز من استهلاك مفرط للذاكرة.',
      arRecovery:
          'أعد تنزيل الكشف الأصلي من البنك دون ضغط مفرط ثم حاول مجدداً.',
      trTitle: 'Sıkıştırma Açma Sınırı Aşıldı',
      trExplanation:
          'Cihaz belleğini korumak için sıkıştırılmış dosyanın okunması durduruldu.',
      trRecovery: 'Orijinal ekstreyi bankadan yeniden indirip tekrar deneyin.',
    ),
    WhatMashErrorCodes.statementDuplicateUnresolved: _LocalizedEntry(
      arTitle: 'تطابقات مكررة بحاجة إلى مراجعة',
      arExplanation:
          'توجد معاملات مشتبه بتكرارها لم يُحسم قرار استيرادها أو تخطيها.',
      arRecovery: 'راجع المعاملات المتشابهة وحدد إجراء كل صف قبل الإتمام.',
      trTitle: 'Çözülmemiş Yinelenen Kayıtlar',
      trExplanation:
          'İçe aktarma veya atlama kararı verilmemiş olası yinelenen işlemler var.',
      trRecovery: 'Tamamlamadan önce her olası tekrar satırını gözden geçirin.',
    ),
    WhatMashErrorCodes.transferPartnerNotApproved: _LocalizedEntry(
      arTitle: 'الطرف المقابل للتحويل غير معتمد',
      arExplanation:
          'لم تتم الموافقة على الحساب أو الطرف المرتبط بهذا التحويل الداخلي.',
      arRecovery: 'اختر الحساب المقابل ووافق على الربط قبل الحفظ.',
      trTitle: 'Transfer Karşı Tarafı Onaylanmadı',
      trExplanation:
          'Bu iç transferle eşleşen hesap veya karşı taraf onaylanmadı.',
      trRecovery: 'Kaydetmeden önce karşı hesabı seçip eşleşmeyi onaylayın.',
    ),
    WhatMashErrorCodes.databaseIntegrityFailed: _LocalizedEntry(
      arTitle: 'خلل في سلامة قاعدة البيانات',
      arExplanation: 'أظهر فحص السلامة وجود مشكلة في بيانات التطبيق المحلية.',
      arRecovery: 'أنشئ نسخة احتياطية إن أمكن أو استعد آخر نسخة سليمة.',
      trTitle: 'Veritabanı Bütünlüğü Hatası',
      trExplanation:
          'Bütünlük kontrolü yerel uygulama verilerinde bir sorun tespit etti.',
      trRecovery: 'Mümkünse yedek alın veya son sağlam yedeği geri yükleyin.',
    ),
    WhatMashErrorCodes.backupEncryptionFailed: _LocalizedEntry(
      arTitle: 'فشل تشفير النسخة الاحتياطية',
      arExplanation: 'تعذّر تشفير بيانات النسخة الاحتياطية بشكل آمن.',
      arRecovery: 'تحقق من كلمة المرور والمساحة المتاحة ثم أعد إنشاء النسخة.',
      trTitle: 'Yedek Şifreleme Başarısız',
      trExplanation: 'Yedek verileri güvenli şekilde şifrelenemedi.',
      trRecovery: 'Parolayı ve boş alanı kontrol edip yedeği tekrar oluşturun.',
    ),
    WhatMashErrorCodes.backupVerificationFailed: _LocalizedEntry(
      arTitle: 'فشل التحقق من النسخة الاحتياطية',
      arExplanation:
          'ملف النسخة الاحتياطية تالف أو لا يطابق كلمة المرور أو التوقيع.',
      arRecovery: 'تأكد من كلمة المرور أو اختر ملف نسخة احتياطية آخر سليماً.',
      trTitle: 'Yedek Doğrulaması Başarısız',
      trExplanation: 'Yedek dosyası bozuk ya da parola/imza eşleşmiyor.',
      trRecovery:
          'Parolayı doğrulayın veya başka bir sağlam yedek dosyası seçin.',
    ),
    WhatMashErrorCodes.updateWifiRequired: _LocalizedEntry(
      arTitle: 'يلزم الاتصال بشبكة Wi-Fi',
      arExplanation: 'تم تقييد تنزيل التحديث ليتم عبر شبكة Wi-Fi فقط.',
      arRecovery: 'اتصل بشبكة Wi-Fi محلية أو اسمح بالتنزيل عبر الشبكة المتاحة.',
      trTitle: 'Wi-Fi Bağlantısı Gerekli',
      trExplanation:
          'Güncelleme indirmesi yalnızca Wi-Fi bağlantısıyla sınırlandı.',
      trRecovery:
          'Bir Wi-Fi ağına bağlanın veya indirme tercihini güncelleyin.',
    ),
    WhatMashErrorCodes.updateServerNotFound: _LocalizedEntry(
      arTitle: 'تعذّر العثور على خادم التحديث',
      arExplanation:
          'لم يتم العثور على خادم التحديث المحلي أو انتهت مهلة الاتصال.',
      arRecovery: 'تأكد من تشغيل خادم التحديث واتصال الجهاز بنفس الشبكة.',
      trTitle: 'Güncelleme Sunucusu Bulunamadı',
      trExplanation:
          'Yerel güncelleme sunucusuna ulaşılamadı veya zaman aşımı oluştu.',
      trRecovery:
          'Sunucunun çalıştığından ve aynı ağda olduğunuzdan emin olun.',
    ),
    WhatMashErrorCodes.updateTlsPinFailed: _LocalizedEntry(
      arTitle: 'فشل التحقق الأمني من الخادم (TLS)',
      arExplanation:
          'شهادة الخادم لا تطابق البصمة الأمنية المثبّتة في التطبيق.',
      arRecovery:
          'توقف عن التحديث وتحقق من مصدر الخادم وشهادته قبل المحاولة مجدداً.',
      trTitle: 'Sunucu TLS Doğrulaması Başarısız',
      trExplanation:
          'Sunucu sertifikası uygulamada sabitlenen güvenlik parmak iziyle eşleşmiyor.',
      trRecovery:
          'Güncellemeyi durdurun ve sunucu kaynağını/sertifikasını doğrulayın.',
    ),
    WhatMashErrorCodes.updateManifestInvalid: _LocalizedEntry(
      arTitle: 'بيان التحديث غير صالح',
      arExplanation: 'ملف بيانات التحديث (manifest) ناقص أو بصيغة غير صالحة.',
      arRecovery: 'أعد توليد بيان التحديث على الخادم ثم أعد المحاولة.',
      trTitle: 'Geçersiz Güncelleme Bildirimi',
      trExplanation:
          'Güncelleme bildirim dosyası (manifest) eksik veya geçersiz biçimde.',
      trRecovery:
          'Sunucudaki güncelleme bildirimini yeniden oluşturup tekrar deneyin.',
    ),
    WhatMashErrorCodes.updateManifestSignatureInvalid: _LocalizedEntry(
      arTitle: 'توقيع بيان التحديث غير موثوق',
      arExplanation:
          'فشل التحقق من التوقيع الرقمي لبيان التحديث، وتم رفضه لأسباب أمنية.',
      arRecovery:
          'لا تثبّت هذا التحديث. تأكد من توقيع البيان بالمفتاح الرسمي الصحيح.',
      trTitle: 'Geçersiz Bildirim İmzası',
      trExplanation:
          'Güncelleme bildiriminin dijital imzası doğrulanamadı ve güvenlik nedeniyle reddedildi.',
      trRecovery:
          'Bu güncellemeyi kurmayın. Resmi anahtarla yeniden imzalandığından emin olun.',
    ),
    WhatMashErrorCodes.updateVersionSame: _LocalizedEntry(
      arTitle: 'أنت تستخدم أحدث إصدار',
      arExplanation: 'الإصدار المتوفر على الخادم يطابق الإصدار المثبّت حالياً.',
      arRecovery: 'لا يلزم التحديث ما لم يتوفر إصدار أحدث.',
      trTitle: 'Uygulama Güncel',
      trExplanation: 'Sunucudaki sürüm, yüklü olan mevcut sürümle aynı.',
      trRecovery: 'Daha yeni bir sürüm yayınlanmadıkça işlem gerekmiyor.',
    ),
    WhatMashErrorCodes.updateDowngradeRejected: _LocalizedEntry(
      arTitle: 'تم رفض الرجوع لإصدار أقدم',
      arExplanation:
          'الإصدار المتاح أقدم من المثبّت حالياً، وتم رفضه لحماية البيانات.',
      arRecovery: 'استخدم حزمة تحديث ذات رقم إصدار أحدث فقط.',
      trTitle: 'Sürüm Düşürme Reddedildi',
      trExplanation:
          'Sunucudaki sürüm mevcut sürümden daha eski olduğu için verileri korumak adına reddedildi.',
      trRecovery:
          'Yalnızca daha yüksek sürüm numaralı bir güncelleme paketi kullanın.',
    ),
    WhatMashErrorCodes.updateReplayRejected: _LocalizedEntry(
      arTitle: 'تم رفض تحديث منتهي الصلاحية',
      arExplanation:
          'تم اكتشاف محاولة إعادة استخدام بيان تحديث قديم أو غير صالح زمنياً.',
      arRecovery: 'أنشئ بيان تحديث جديداً وتحقق من ضبط تاريخ ووقت الجهاز.',
      trTitle: 'Eski Güncelleme Reddedildi',
      trExplanation:
          'Eski veya geçerliliği dolmuş bir güncelleme bildirimi tespit edildi.',
      trRecovery:
          'Yeni bir bildirim oluşturun ve cihaz tarih/saat ayarını kontrol edin.',
    ),
    WhatMashErrorCodes.updateDownloadHashMismatch: _LocalizedEntry(
      arTitle: 'بصمة الملف المنزّل غير مطابقة',
      arExplanation:
          'تغيّر محتوى ملف APK أثناء التنزيل أو لا يطابق بصمة SHA-256 المتوقعة.',
      arRecovery: 'احذف الملف المؤقت وأعد تنزيل التحديث عبر اتصال مستقر.',
      trTitle: 'İndirilen Dosya Özeti Uyuşmuyor',
      trExplanation:
          'İndirilen APK dosyası bozulmuş veya beklenen SHA-256 özetiyle eşleşmiyor.',
      trRecovery:
          'Geçici dosyayı temizleyip kararlı bir bağlantıyla yeniden indirin.',
    ),
    WhatMashErrorCodes.updateApkInvalid: _LocalizedEntry(
      arTitle: 'ملف التحديث (APK) غير صالح',
      arExplanation: 'رفض نظام Android حزمة التحديث لأنها تالفة أو غير مكتملة.',
      arRecovery: 'أعد تنزيل حزمة التحديث من الخادم ثم حاول التثبيت مجدداً.',
      trTitle: 'Geçersiz APK Paketi',
      trExplanation:
          'Android sistemi güncelleme paketini bozuk veya eksik olduğu için reddetti.',
      trRecovery:
          'Güncelleme paketini yeniden indirip kurulumu tekrar deneyin.',
    ),
    WhatMashErrorCodes.updateSigningCertificateMismatch: _LocalizedEntry(
      arTitle: 'تعارض شهادة توقيع التطبيق',
      arExplanation:
          'شهادة توقيع الحزمة الجديدة لا تطابق شهادة التطبيق المثبّت حالياً.',
      arRecovery:
          'لا تحذف التطبيق لحماية بياناتك. ثبّت حزمة موقّعة بنفس الشهادة الرسمية.',
      trTitle: 'İmza Sertifikası Uyuşmazlığı',
      trExplanation:
          'Yeni paketin imza sertifikası yüklü uygulamanın sertifikasıyla eşleşmiyor.',
      trRecovery:
          'Verilerinizi korumak için uygulamayı silmeyin; aynı resmi sertifikayla imzalı paket kullanın.',
    ),
    WhatMashErrorCodes.updateInstallPermissionDenied: _LocalizedEntry(
      arTitle: 'إذن تثبيت التطبيقات غير مفعّل',
      arExplanation:
          'لم يُمنح التطبيق صلاحية تثبيت التحديثات من مصدر غير معروف.',
      arRecovery:
          'افتح إعدادات النظام وفعّل إذن «تثبيت التطبيقات غير المعروفة» ثم أعد المحاولة.',
      trTitle: 'Kurulum İzni Reddedildi',
      trExplanation:
          'Uygulamaya bilinmeyen kaynaklardan güncelleme kurma izni verilmedi.',
      trRecovery: 'Sistem ayarlarından kurulum iznini açıp tekrar deneyin.',
    ),
    WhatMashErrorCodes.updateInstallUserCancelled: _LocalizedEntry(
      arTitle: 'تم إلغاء التثبيت',
      arExplanation:
          'توقفت عملية التثبيت قبل اكتمالها بناءً على إلغاء المستخدم أو النظام.',
      arRecovery: 'يمكنك بدء التثبيت مرة أخرى عندما تكون مستعداً.',
      trTitle: 'Kurulum İptal Edildi',
      trExplanation:
          'Kurulum işlemi kullanıcı veya sistem tarafından tamamlanmadan durduruldu.',
      trRecovery: 'Hazır olduğunuzda kurulumu yeniden başlatabilirsiniz.',
    ),
    WhatMashErrorCodes.updateInstallTimeout: _LocalizedEntry(
      arTitle: 'انتهت مهلة التثبيت',
      arExplanation:
          'استغرق نظام Android وقتاً أطول من المتوقع لإتمام التثبيت.',
      arRecovery: 'أعد محاولة التثبيت مع إبقاء الشاشة مفتوحة أثناء التأكيد.',
      trTitle: 'Kurulum Zaman Aşımına Uğradı',
      trExplanation: 'Android sistemi kurulumu beklenen sürede tamamlayamadı.',
      trRecovery: 'Onay sırasında ekranı açık tutarak kurulumu tekrar deneyin.',
    ),
    WhatMashErrorCodes.updateInstallBlocked: _LocalizedEntry(
      arTitle: 'تم حظر تثبيت التحديث',
      arExplanation: 'منع نظام Android أو سياسة الحماية تثبيت حزمة التحديث.',
      arRecovery: 'تحقق من Play Protect أو قيود الجهاز ثم أعد المحاولة.',
      trTitle: 'Güncelleme Kurulumu Engellendi',
      trExplanation:
          'Android sistemi veya bir güvenlik politikası kurulumu engelledi.',
      trRecovery:
          'Play Protect veya cihaz kısıtlamalarını kontrol edip tekrar deneyin.',
    ),
    WhatMashErrorCodes.updateInstallConflict: _LocalizedEntry(
      arTitle: 'تعارض مع تطبيق مثبّت',
      arExplanation:
          'يوجد تعارض في الحزمة أو الصلاحيات أو التوقيع مع تطبيق مثبّت على الجهاز.',
      arRecovery:
          'تحقق من مطابقة معرّف الحزمة وشهادة التوقيع قبل إعادة المحاولة.',
      trTitle: 'Paket Çakışması',
      trExplanation:
          'Cihazda yüklü başka bir uygulama veya imzayla paket çakışması oluştu.',
      trRecovery:
          'Paket kimliği ve imza sertifikasının eşleştiğini doğrulayın.',
    ),
    WhatMashErrorCodes.updateInstallStorageFailure: _LocalizedEntry(
      arTitle: 'المساحة التخزينية غير كافية',
      arExplanation: 'فشل التثبيت بسبب عدم توفر مساحة فارغة كافية على الجهاز.',
      arRecovery: 'حرّر بعض المساحة التخزينية ثم أعد محاولة التثبيت.',
      trTitle: 'Yetersiz Depolama Alanı',
      trExplanation:
          'Cihazda yeterli boş alan olmadığı için kurulum başarısız oldu.',
      trRecovery: 'Biraz depolama alanı açıp kurulumu tekrar deneyin.',
    ),
    WhatMashErrorCodes.updateInstallIncompatible: _LocalizedEntry(
      arTitle: 'حزمة التحديث غير متوافقة مع الجهاز',
      arExplanation:
          'لا تتوافق حزمة APK مع إصدار Android أو معمارية المعالج على هذا الجهاز.',
      arRecovery: 'اطلب أو نزّل حزمة مبنية لمعمارية وإصدار هذا الجهاز.',
      trTitle: 'Uyumsuz Güncelleme Paketi',
      trExplanation:
          'APK paketi bu cihazın Android sürümü veya işlemci mimarisiyle uyumlu değil.',
      trRecovery: 'Bu cihazın sürüm ve mimarisine uygun paketi kullanın.',
    ),
    WhatMashErrorCodes.updateInstallFailed: _LocalizedEntry(
      arTitle: 'فشل تثبيت التحديث',
      arExplanation: 'أنهى مثبّت Android العملية دون إتمام التثبيت بنجاح.',
      arRecovery:
          'أعد محاولة التثبيت. إذا تكرر الخطأ، راجع تفاصيل التشخيص أدناه.',
      trTitle: 'Güncelleme Kurulumu Başarısız',
      trExplanation:
          'Android yükleyicisi kurulumu başarıyla tamamlayamadan sonlandırdı.',
      trRecovery:
          'Kurulumu tekrar deneyin. Sorun sürerse aşağıdaki tanılama ayrıntılarını inceleyin.',
    ),
    WhatMashErrorCodes.updatePostInstallVersionMismatch: _LocalizedEntry(
      arTitle: 'الإصدار بعد التحديث غير مطابق',
      arExplanation:
          'لا يزال رقم الإصدار المثبّت مختلفاً عن الإصدار المتوقع بعد التحديث.',
      arRecovery:
          'أعد تشغيل التطبيق وتحقق من اكتمال التثبيت أو أعد تنزيل الحزمة.',
      trTitle: 'Kurulum Sonrası Sürüm Uyuşmazlığı',
      trExplanation:
          'Güncelleme sonrasında yüklü sürüm numarası beklenen sürümle eşleşmiyor.',
      trRecovery:
          'Uygulamayı yeniden başlatın ve kurulumun tamamlandığını doğrulayın.',
    ),
    WhatMashErrorCodes
        .updatePostInstallDatabaseIntegrityFailed: _LocalizedEntry(
      arTitle: 'مشكلة في سلامة البيانات بعد التحديث',
      arExplanation:
          'فشل فحص قاعدة البيانات عقب التحديث؛ قد يلزم التحقق أو الاستعادة.',
      arRecovery:
          'لا تدخل بيانات جديدة قبل استعادة نسخة احتياطية سليمة ومراجعة التشخيص.',
      trTitle: 'Güncelleme Sonrası Veri Bütünlüğü Hatası',
      trExplanation:
          'Güncellemeden sonra veritabanı kontrolü başarısız oldu; doğrulama veya geri yükleme gerekebilir.',
      trRecovery:
          'Yeni veri girmeden önce sağlam bir yedeği geri yükleyin ve tanılama kodunu saklayın.',
    ),
  };
}

class _LocalizedEntry {
  const _LocalizedEntry({
    required this.arTitle,
    required this.arExplanation,
    required this.arRecovery,
    required this.trTitle,
    required this.trExplanation,
    required this.trRecovery,
  });

  final String arTitle;
  final String arExplanation;
  final String arRecovery;
  final String trTitle;
  final String trExplanation;
  final String trRecovery;
}
