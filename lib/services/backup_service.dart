import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/currency.dart';
import '../core/errors/app_exception.dart';
import '../data/database/app_database.dart';

class DecodedBackup {
  const DecodedBackup({
    required this.format,
    required this.schemaVersion,
    required this.exportedAt,
    required this.checksum,
    required this.data,
    required this.wasEncrypted,
    this.attachments = const {},
  });

  final String format;
  final int schemaVersion;
  final DateTime exportedAt;
  final String checksum;
  final Map<String, List<Map<String, dynamic>>> data;
  final bool wasEncrypted;
  final Map<String, Map<String, dynamic>> attachments;
}

class BackupService {
  BackupService(this._db, {this._prefs});

  final AppDatabase _db;
  final SharedPreferences? _prefs;

  static const String plainFormat = 'whatmash_backup_v1';
  static const String encryptedFormat = 'whatmash_backup_encrypted_v1';
  static const int currentSchemaVersion = 6;
  static const int maxTotalAttachmentsBytes = 50 * 1024 * 1024;
  static const int _pbkdf2Iterations = 100000;
  static const String safetyBackupFileName =
      'whatmash_pre_restore_safety.whatmash.enc';
  static const String legacySafetyBackupFileName =
      'whatmash_pre_restore_safety.json';
  static const String _safetyBackupKeyPref = 'whatmash_pre_restore_safety_key';

  static const List<String> _requiredTables = [
    'banks',
    'accounts',
    'categories',
    'transactions',
    'transfers',
    'debts',
    'debt_installments',
    'debt_payments',
    'notification_rules',
    'monitored_bank_senders',
    'pending_bank_suggestions',
    'app_settings',
  ];

  static const List<String> _v2Tables = [
    'recurring_income_rules',
    'recurring_expense_rules',
    'recurring_occurrences',
    'subscriptions',
    'subscription_billing_periods',
  ];

  static const List<String> _v3Tables = [
    'statement_import_batches',
    'statement_import_files',
    'statement_import_rows',
    'statement_reconciliation_results',
    'statement_import_audit_logs',
  ];

  static const List<String> _v4Tables = [
    'todo_categories',
    'todo_tasks',
    'todo_notification_settings',
  ];

  static const List<String> _v5Tables = [
    'budgets',
    'budget_periods',
    'calendar_events',
    'savings_goals',
    'savings_contributions',
    'receipt_attachments',
    'transaction_allocations',
    'monthly_review_snapshots',
  ];

  static const List<String> _v6Tables = [
    'exchange_rates',
    'diagnostic_session_logs',
  ];

  static const Set<String> _validTodoPriorities = {'low', 'medium', 'high'};
  static const Set<String> _validTodoStatuses = {
    'pending',
    'in_progress',
    'completed',
    'postponed',
    'cancelled',
  };
  static const Set<String> _validCalendarEventTypes = {
    'personal',
    'appointment',
    'bill',
    'custom',
  };
  static const Set<String> _validCalendarRecurrences = {
    'none',
    'daily',
    'weekly',
    'monthly',
    'yearly',
  };
  static const Set<String> _validCalendarStatuses = {
    'active',
    'completed',
    'cancelled',
  };
  static const Set<String> _validSavingsModes = {'virtual', 'linked_account'};
  static const Set<String> _validSavingsStatuses = {
    'active',
    'completed',
    'paused',
    'cancelled',
  };
  static const Set<String> _validContributionKinds = {'deposit', 'withdrawal'};
  static const Set<String> _validContributionModes = {
    'virtual_allocation',
    'linked_transfer',
  };

  // ---------------------------------------------------------------------------
  // Export
  // ---------------------------------------------------------------------------

  Future<String> exportToJsonString({
    String? password,
    Directory? attachmentsBaseDir,
    bool includeAttachments = true,
  }) async {
    if (password != null && password.isNotEmpty && password.length < 6) {
      throw const BackupException(
        'Backup password must be at least 6 characters long.',
        code: 'weak_password',
      );
    }

    final data = await _collectAllTables();
    final attachments = includeAttachments
        ? await _collectAttachments(
            data['receipt_attachments'] ?? const [],
            baseDir: attachmentsBaseDir,
          )
        : <String, Map<String, dynamic>>{};
    final checksum = _computeChecksum(data);
    final payload = <String, dynamic>{
      'format': plainFormat,
      'schemaVersion': currentSchemaVersion,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'checksum': checksum,
      'data': data,
      if (attachments.isNotEmpty) 'attachments': attachments,
    };

    final plainJson = jsonEncode(payload);
    if (password == null || password.isEmpty) {
      return plainJson;
    }

    final salt = _randomBytes(16);
    final nonce = _randomBytes(12);
    final key = await _deriveKey(password, salt, _pbkdf2Iterations);
    final aesGcm = AesGcm.with256bits();
    final secretBox = await aesGcm.encrypt(
      utf8.encode(plainJson),
      secretKey: key,
      nonce: nonce,
    );

    final envelope = <String, dynamic>{
      'format': encryptedFormat,
      'kdf': 'PBKDF2-HMAC-SHA256',
      'iterations': _pbkdf2Iterations,
      'saltB64': base64Encode(salt),
      'nonceB64': base64Encode(secretBox.nonce),
      'ciphertextB64': base64Encode(secretBox.cipherText),
      'macB64': base64Encode(secretBox.mac.bytes),
    };
    return jsonEncode(envelope);
  }

  Future<File> exportToTempFileAndShare({String? password}) async {
    final jsonString = await exportToJsonString(password: password);
    final dir = await getTemporaryDirectory();
    final ts = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final ext = (password != null && password.isNotEmpty)
        ? 'wmbak.json'
        : 'json';
    final file = File(p.join(dir.path, 'whatmash_backup_$ts.$ext'));
    await file.writeAsString(jsonString, flush: true);

    await Share.shareXFiles([
      XFile(file.path),
    ], subject: 'WhatMash Backup ($ts)');
    return file;
  }

  Future<String?> pickBackupFileContent() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json', 'txt'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return null;
    final picked = result.files.first;
    if (picked.bytes != null) {
      return utf8.decode(picked.bytes!);
    }
    if (picked.path != null) {
      return File(picked.path!).readAsString();
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Validate & Decode
  // ---------------------------------------------------------------------------

  Future<DecodedBackup> validateAndDecodeBackup(
    String rawContent, {
    String? password,
  }) async {
    final trimmed = rawContent.trim();
    if (trimmed.isEmpty) {
      throw const BackupException('Backup content is empty.');
    }

    Map<String, dynamic> decodedRoot;
    try {
      final dynamic parsed = jsonDecode(trimmed);
      if (parsed is! Map<String, dynamic>) {
        throw const BackupException('Invalid backup JSON root object.');
      }
      decodedRoot = parsed;
    } on FormatException catch (e) {
      throw BackupException('Malformed backup JSON: ${e.message}');
    }

    var wasEncrypted = false;
    Map<String, dynamic> plainRoot = decodedRoot;
    final format = decodedRoot['format']?.toString();

    if (format == encryptedFormat) {
      wasEncrypted = true;
      if (password == null || password.isEmpty) {
        throw const BackupException(
          'Password is required to decrypt this backup.',
          code: 'password_required',
        );
      }

      try {
        final iterations = (decodedRoot['iterations'] as num?)?.toInt();
        final saltB64 = decodedRoot['saltB64'] as String?;
        final nonceB64 = decodedRoot['nonceB64'] as String?;
        final ciphertextB64 = decodedRoot['ciphertextB64'] as String?;
        final macB64 = decodedRoot['macB64'] as String?;

        if (iterations == null ||
            iterations < 10000 ||
            iterations > 500000 ||
            saltB64 == null ||
            nonceB64 == null ||
            ciphertextB64 == null ||
            macB64 == null) {
          throw const BackupException(
            'Encrypted backup has missing or invalid cryptographic fields.',
          );
        }

        final salt = base64Decode(saltB64);
        final nonce = base64Decode(nonceB64);
        final cipherText = base64Decode(ciphertextB64);
        final mac = Mac(base64Decode(macB64));

        final key = await _deriveKey(password, salt, iterations);
        final aesGcm = AesGcm.with256bits();
        final clearBytes = await aesGcm.decrypt(
          SecretBox(cipherText, nonce: nonce, mac: mac),
          secretKey: key,
        );

        final dynamic inner = jsonDecode(utf8.decode(clearBytes));
        if (inner is! Map<String, dynamic>) {
          throw const BackupException('Decrypted backup payload is invalid.');
        }
        plainRoot = inner;
      } on SecretBoxAuthenticationError {
        throw const BackupException(
          'Incorrect password or tampered encrypted backup.',
          code: 'decryption_failed',
        );
      } on BackupException {
        rethrow;
      } catch (e) {
        throw BackupException(
          'Failed to decrypt backup: $e',
          code: 'decryption_failed',
        );
      }
    }

    final innerFormat = plainRoot['format']?.toString();
    if (innerFormat != plainFormat) {
      throw BackupException('Unsupported backup format: $innerFormat');
    }

    final schemaVersion = (plainRoot['schemaVersion'] as num?)?.toInt();
    if (schemaVersion == null ||
        schemaVersion < 1 ||
        schemaVersion > currentSchemaVersion) {
      throw BackupException(
        'Unsupported backup schema version: $schemaVersion',
      );
    }

    final exportedAtRaw = plainRoot['exportedAt']?.toString();
    final exportedAt = exportedAtRaw != null
        ? (DateTime.tryParse(exportedAtRaw) ?? DateTime.now().toUtc())
        : DateTime.now().toUtc();

    final expectedChecksum = plainRoot['checksum']?.toString();
    final rawData = plainRoot['data'];
    if (rawData is! Map<String, dynamic>) {
      throw const BackupException('Backup data section is missing or invalid.');
    }

    final normalizedData = <String, List<Map<String, dynamic>>>{};
    for (final table in _requiredTables) {
      final rows = rawData[table];
      if (rows == null) {
        normalizedData[table] = const [];
        continue;
      }
      if (rows is! List) {
        throw BackupException('Invalid table format for "$table".');
      }
      normalizedData[table] = rows.map((item) {
        if (item is! Map<String, dynamic>) {
          throw BackupException('Invalid row object in table "$table".');
        }
        return item;
      }).toList();
    }

    for (final table in _v2Tables) {
      if (!rawData.containsKey(table) || rawData[table] == null) {
        if (schemaVersion >= 2 && rawData.containsKey(table)) {
          normalizedData[table] = const [];
        }
        continue;
      }
      final rows = rawData[table];
      if (rows is! List) {
        throw BackupException('Invalid table format for "$table".');
      }
      normalizedData[table] = rows.map((item) {
        if (item is! Map<String, dynamic>) {
          throw BackupException('Invalid row object in table "$table".');
        }
        return item;
      }).toList();
    }

    for (final table in _v3Tables) {
      if (!rawData.containsKey(table) || rawData[table] == null) {
        if (schemaVersion >= 3 && rawData.containsKey(table)) {
          normalizedData[table] = const [];
        }
        continue;
      }
      final rows = rawData[table];
      if (rows is! List) {
        throw BackupException('Invalid table format for "$table".');
      }
      normalizedData[table] = rows.map((item) {
        if (item is! Map<String, dynamic>) {
          throw BackupException('Invalid row object in table "$table".');
        }
        return item;
      }).toList();
    }

    for (final table in _v4Tables) {
      if (!rawData.containsKey(table) || rawData[table] == null) {
        if (schemaVersion >= 4 && rawData.containsKey(table)) {
          normalizedData[table] = const [];
        }
        continue;
      }
      final rows = rawData[table];
      if (rows is! List) {
        throw BackupException('Invalid table format for "$table".');
      }
      normalizedData[table] = rows.map((item) {
        if (item is! Map<String, dynamic>) {
          throw BackupException('Invalid row object in table "$table".');
        }
        return item;
      }).toList();
    }

    for (final table in _v5Tables) {
      if (!rawData.containsKey(table) || rawData[table] == null) {
        if (schemaVersion >= 5 && rawData.containsKey(table)) {
          normalizedData[table] = const [];
        }
        continue;
      }
      final rows = rawData[table];
      if (rows is! List) {
        throw BackupException('Invalid table format for "$table".');
      }
      normalizedData[table] = rows.map((item) {
        if (item is! Map<String, dynamic>) {
          throw BackupException('Invalid row object in table "$table".');
        }
        return item;
      }).toList();
    }

    for (final table in _v6Tables) {
      if (!rawData.containsKey(table) || rawData[table] == null) {
        if (schemaVersion >= 6 && rawData.containsKey(table)) {
          normalizedData[table] = const [];
        }
        continue;
      }
      final rows = rawData[table];
      if (rows is! List) {
        throw BackupException('Invalid table format for "$table".');
      }
      normalizedData[table] = rows.map((item) {
        if (item is! Map<String, dynamic>) {
          throw BackupException('Invalid row object in table "$table".');
        }
        return item;
      }).toList();
    }

    final actualChecksum = _computeChecksum(normalizedData);
    if (expectedChecksum == null || expectedChecksum != actualChecksum) {
      throw const BackupException(
        'Backup checksum verification failed. File may be corrupted or modified.',
        code: 'checksum_mismatch',
      );
    }

    // Ensure v2/v3/v4/v5/v6 tables exist as empty lists when restoring older backups.
    for (final table in _v2Tables) {
      normalizedData.putIfAbsent(table, () => const []);
    }
    for (final table in _v3Tables) {
      normalizedData.putIfAbsent(table, () => const []);
    }
    for (final table in _v4Tables) {
      normalizedData.putIfAbsent(table, () => const []);
    }
    for (final table in _v5Tables) {
      normalizedData.putIfAbsent(table, () => const []);
    }
    for (final table in _v6Tables) {
      normalizedData.putIfAbsent(table, () => const []);
    }

    final normalizedAttachments = <String, Map<String, dynamic>>{};
    final rawAttachments = plainRoot['attachments'];
    if (rawAttachments != null) {
      if (rawAttachments is! Map<String, dynamic>) {
        throw const BackupException('Invalid backup attachments section.');
      }
      var totalAttachmentBytes = 0;
      for (final entry in rawAttachments.entries) {
        final safeKey = _validateSafeRelativePath(entry.key);
        final value = entry.value;
        if (value is! Map<String, dynamic>) {
          throw BackupException('Invalid attachment payload for "$safeKey".');
        }
        final sha256 = _reqString(value, 'sha256');
        final bytesB64 = _reqString(value, 'bytesB64');
        // Pre-check estimated decoded length before allocating via base64Decode.
        final estimatedDecodedBytes = (bytesB64.length * 3) ~/ 4;
        if (totalAttachmentBytes + estimatedDecodedBytes >
            maxTotalAttachmentsBytes + 4) {
          throw const BackupException(
            'Backup attachments exceed maximum allowed size (50 MB).',
            code: 'attachments_too_large',
          );
        }
        final decodedBytes = base64Decode(bytesB64);
        totalAttachmentBytes += decodedBytes.length;
        if (totalAttachmentBytes > maxTotalAttachmentsBytes) {
          throw const BackupException(
            'Backup attachments exceed maximum allowed size (50 MB).',
            code: 'attachments_too_large',
          );
        }
        final actualHash = crypto.sha256.convert(decodedBytes).toString();
        if (actualHash != sha256) {
          throw BackupException(
            'Attachment integrity check failed for "$safeKey".',
            code: 'attachment_checksum_mismatch',
          );
        }
        normalizedAttachments[safeKey] = {
          'sha256': sha256,
          'fileSizeBytes': decodedBytes.length,
          'bytesB64': bytesB64,
        };
      }
    }

    _validateBusinessAndReferentialIntegrity(normalizedData);

    return DecodedBackup(
      format: innerFormat!,
      schemaVersion: schemaVersion,
      exportedAt: exportedAt,
      checksum: actualChecksum,
      data: normalizedData,
      wasEncrypted: wasEncrypted,
      attachments: normalizedAttachments,
    );
  }

  // ---------------------------------------------------------------------------
  // Restore & Safety Snapshot
  // ---------------------------------------------------------------------------

  Future<void> restoreFromRawString(
    String rawContent, {
    String? password,
    File? safetyBackupFile,
    Directory? attachmentsBaseDir,
    String? safetyPassword,
  }) async {
    // 1. Validate completely BEFORE touching live DB.
    final decoded = await validateAndDecodeBackup(
      rawContent,
      password: password,
    );

    // 2. Write encrypted safety backup snapshot atomically before touching DB.
    if (safetyBackupFile != null) {
      final String recoveryKey;
      if (safetyPassword != null) {
        if (safetyPassword.length < 6) {
          throw const BackupException(
            'Safety backup password must be at least 6 characters long.',
            code: 'weak_password',
          );
        }
        recoveryKey = safetyPassword;
      } else {
        recoveryKey = await _getOrCreateSafetyBackupKey();
      }

      final snapshot = await exportToJsonString(
        password: recoveryKey,
        attachmentsBaseDir: attachmentsBaseDir,
      );
      await validateAndDecodeBackup(snapshot, password: recoveryKey);

      await safetyBackupFile.parent.create(recursive: true);
      final tmpFile = File('${safetyBackupFile.path}.tmp');
      try {
        await tmpFile.writeAsString(snapshot, flush: true);
        await tmpFile.rename(safetyBackupFile.path);
      } catch (_) {
        if (await tmpFile.exists()) {
          try {
            await tmpFile.delete();
          } catch (_) {}
        }
        rethrow;
      }

      // Clean up stale legacy plaintext snapshot after encrypted write commits.
      if (safetyBackupFile.path.endsWith('.enc')) {
        final legacyFile = File(
          p.join(safetyBackupFile.parent.path, legacySafetyBackupFileName),
        );
        if (await legacyFile.exists()) {
          try {
            await legacyFile.delete();
          } catch (_) {}
        }
      }
    }

    // 3. Atomic full replacement inside a single DB transaction.
    // Delete child-to-parent and insert parent-to-child so FK integrity holds.
    await _db.transaction(() async {
      await _db.delete(_db.diagnosticSessionLogs).go();
      await _db.delete(_db.exchangeRates).go();
      await _db.delete(_db.monthlyReviewSnapshots).go();
      await _db.delete(_db.transactionAllocations).go();
      await _db.delete(_db.receiptAttachments).go();
      await _db.delete(_db.savingsContributions).go();
      await _db.delete(_db.savingsGoals).go();
      await _db.delete(_db.calendarEvents).go();
      await _db.delete(_db.budgetPeriods).go();
      await _db.delete(_db.budgets).go();
      await _db.delete(_db.todoTasks).go();
      await _db.delete(_db.todoCategories).go();
      await _db.delete(_db.todoNotificationSettings).go();
      await _db.delete(_db.statementImportAuditLogs).go();
      await _db.delete(_db.statementReconciliationResults).go();
      await _db.delete(_db.statementImportRows).go();
      await _db.delete(_db.statementImportFiles).go();
      await _db.delete(_db.statementImportBatches).go();
      await _db.delete(_db.subscriptionBillingPeriods).go();
      await _db.delete(_db.subscriptions).go();
      await _db.delete(_db.recurringOccurrences).go();
      await _db.delete(_db.recurringExpenseRules).go();
      await _db.delete(_db.recurringIncomeRules).go();
      await _db.delete(_db.pendingBankSuggestions).go();
      await _db.delete(_db.monitoredBankSenders).go();
      await _db.delete(_db.notificationRules).go();
      await _db.delete(_db.debtPayments).go();
      await _db.delete(_db.debtInstallments).go();
      await _db.delete(_db.debts).go();
      await _db.delete(_db.transfers).go();
      await _db.delete(_db.transactions).go();
      await _db.delete(_db.categories).go();
      await _db.delete(_db.accounts).go();
      await _db.delete(_db.banks).go();
      await _db.delete(_db.appSettings).go();

      await _restoreBanks(decoded.data['banks']!);
      await _restoreAccounts(decoded.data['accounts']!);
      await _restoreCategories(decoded.data['categories']!);
      await _restoreTransactions(decoded.data['transactions']!);
      await _restoreTransfers(decoded.data['transfers']!);
      await _restoreDebts(decoded.data['debts']!);
      await _restoreDebtInstallments(decoded.data['debt_installments']!);
      await _restoreDebtPayments(decoded.data['debt_payments']!);
      await _restoreNotificationRules(decoded.data['notification_rules']!);
      await _restoreMonitoredBankSenders(
        decoded.data['monitored_bank_senders']!,
      );
      await _restorePendingBankSuggestions(
        decoded.data['pending_bank_suggestions']!,
      );
      await _restoreRecurringIncomeRules(
        decoded.data['recurring_income_rules'] ?? const [],
      );
      await _restoreRecurringExpenseRules(
        decoded.data['recurring_expense_rules'] ?? const [],
      );
      await _restoreRecurringOccurrences(
        decoded.data['recurring_occurrences'] ?? const [],
      );
      await _restoreSubscriptions(decoded.data['subscriptions'] ?? const []);
      await _restoreSubscriptionBillingPeriods(
        decoded.data['subscription_billing_periods'] ?? const [],
      );
      await _restoreStatementImportBatches(
        decoded.data['statement_import_batches'] ?? const [],
      );
      await _restoreStatementImportFiles(
        decoded.data['statement_import_files'] ?? const [],
      );
      await _restoreStatementImportRows(
        decoded.data['statement_import_rows'] ?? const [],
      );
      await _restoreStatementReconciliationResults(
        decoded.data['statement_reconciliation_results'] ?? const [],
      );
      await _restoreStatementImportAuditLogs(
        decoded.data['statement_import_audit_logs'] ?? const [],
      );
      await _restoreTodoCategories(decoded.data['todo_categories'] ?? const []);
      await _restoreTodoTasks(decoded.data['todo_tasks'] ?? const []);
      await _restoreTodoNotificationSettings(
        decoded.data['todo_notification_settings'] ?? const [],
      );
      await _restoreBudgets(decoded.data['budgets'] ?? const []);
      await _restoreBudgetPeriods(decoded.data['budget_periods'] ?? const []);
      await _restoreCalendarEvents(decoded.data['calendar_events'] ?? const []);
      await _restoreSavingsGoals(decoded.data['savings_goals'] ?? const []);
      await _restoreSavingsContributions(
        decoded.data['savings_contributions'] ?? const [],
      );
      await _restoreReceiptAttachments(
        decoded.data['receipt_attachments'] ?? const [],
      );
      await _restoreTransactionAllocations(
        decoded.data['transaction_allocations'] ?? const [],
      );
      await _restoreMonthlyReviewSnapshots(
        decoded.data['monthly_review_snapshots'] ?? const [],
      );
      await _restoreExchangeRates(decoded.data['exchange_rates'] ?? const []);
      await _restoreDiagnosticSessionLogs(
        decoded.data['diagnostic_session_logs'] ?? const [],
      );
      await _restoreAppSettings(decoded.data['app_settings']!);

      // Verify FK integrity before committing.
      final fkIssues = await _db.customSelect('PRAGMA foreign_key_check').get();
      if (fkIssues.isNotEmpty) {
        throw const BackupException(
          'Foreign key integrity check failed after restore; rolled back.',
          code: 'fk_violation',
        );
      }
    });

    // 4. Restore attachment binaries into app-private receipts directory.
    if (decoded.attachments.isNotEmpty) {
      await _restoreAttachments(
        decoded.attachments,
        baseDir: attachmentsBaseDir,
      );
    }
  }

  Future<File?> getSafetyBackupFile() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final encFile = File(p.join(dir.path, safetyBackupFileName));
      if (await encFile.exists()) return encFile;
      final legacyFile = File(p.join(dir.path, legacySafetyBackupFileName));
      return await legacyFile.exists() ? legacyFile : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> restoreSafetyBackup({
    Directory? attachmentsBaseDir,
    String? safetyPassword,
  }) async {
    final file = await getSafetyBackupFile();
    if (file == null) {
      throw const BackupException(
        'No pre-restore safety backup was found.',
        code: 'safety_backup_missing',
      );
    }
    final content = await file.readAsString();
    final isEncrypted = file.path.endsWith('.enc');

    String? key;
    if (isEncrypted) {
      try {
        final dynamic parsed = jsonDecode(content.trim());
        if (parsed is! Map || parsed['format']?.toString() != encryptedFormat) {
          throw const BackupException(
            'Encrypted safety backup format is invalid.',
            code: 'invalid_safety_backup',
          );
        }
      } on FormatException catch (e) {
        throw BackupException(
          'Malformed safety backup JSON: ${e.message}',
          code: 'invalid_safety_backup',
        );
      }

      key = safetyPassword ?? await _getExistingSafetyBackupKey();
      if (key == null || key.isEmpty) {
        throw const BackupException(
          'Safety backup recovery key is missing; cannot decrypt snapshot.',
          code: 'safety_backup_key_missing',
        );
      }
    }

    // Do not overwrite the safety snapshot while restoring from it.
    await restoreFromRawString(
      content,
      password: key,
      safetyBackupFile: null,
      attachmentsBaseDir: attachmentsBaseDir,
    );
  }

  Future<void> deleteSafetyBackup() async {
    final dir = await getApplicationDocumentsDirectory();
    final candidates = [
      File(p.join(dir.path, safetyBackupFileName)),
      File(p.join(dir.path, '$safetyBackupFileName.tmp')),
      File(p.join(dir.path, legacySafetyBackupFileName)),
    ];
    for (final file in candidates) {
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  Future<SharedPreferences> _getPrefs() async {
    return _prefs ?? await SharedPreferences.getInstance();
  }

  Future<String?> _getExistingSafetyBackupKey() async {
    final prefs = await _getPrefs();
    final existing = prefs.getString(_safetyBackupKeyPref);
    if (existing == null || existing.isEmpty) return null;
    return existing;
  }

  Future<String> _getOrCreateSafetyBackupKey() async {
    final prefs = await _getPrefs();
    final existing = prefs.getString(_safetyBackupKeyPref);
    if (existing != null && existing.isNotEmpty) return existing;
    final generated = base64UrlEncode(_randomBytes(32));
    final saved = await prefs.setString(_safetyBackupKeyPref, generated);
    if (!saved) {
      throw const BackupException(
        'Failed to persist safety backup encryption key.',
        code: 'safety_backup_key_persist_failed',
      );
    }
    return generated;
  }

  // ---------------------------------------------------------------------------
  // Serialization Helpers
  // ---------------------------------------------------------------------------

  Future<Map<String, List<Map<String, dynamic>>>> _collectAllTables() async {
    final banks = await _db.select(_db.banks).get();
    final accounts = await _db.select(_db.accounts).get();
    final categories = await _db.select(_db.categories).get();
    final transactions = await _db.select(_db.transactions).get();
    final transfers = await _db.select(_db.transfers).get();
    final debts = await _db.select(_db.debts).get();
    final debtInstallments = await _db.select(_db.debtInstallments).get();
    final debtPayments = await _db.select(_db.debtPayments).get();
    final notificationRules = await _db.select(_db.notificationRules).get();
    final monitoredSenders = await _db.select(_db.monitoredBankSenders).get();
    final pendingSuggestions = await _db
        .select(_db.pendingBankSuggestions)
        .get();
    final recurringIncomeRules = await _db
        .select(_db.recurringIncomeRules)
        .get();
    final recurringExpenseRules = await _db
        .select(_db.recurringExpenseRules)
        .get();
    final recurringOccurrences = await _db
        .select(_db.recurringOccurrences)
        .get();
    final subscriptions = await _db.select(_db.subscriptions).get();
    final subscriptionBillingPeriods = await _db
        .select(_db.subscriptionBillingPeriods)
        .get();
    final statementImportBatches = await _db
        .select(_db.statementImportBatches)
        .get();
    final statementImportFiles = await _db
        .select(_db.statementImportFiles)
        .get();
    final statementImportRows = await _db.select(_db.statementImportRows).get();
    final statementReconciliationResults = await _db
        .select(_db.statementReconciliationResults)
        .get();
    final statementImportAuditLogs = await _db
        .select(_db.statementImportAuditLogs)
        .get();
    final todoCategories = await _db.select(_db.todoCategories).get();
    final todoTasks = await _db.select(_db.todoTasks).get();
    final todoNotificationSettings = await _db
        .select(_db.todoNotificationSettings)
        .get();
    final budgets = await _db.select(_db.budgets).get();
    final budgetPeriods = await _db.select(_db.budgetPeriods).get();
    final calendarEvents = await _db.select(_db.calendarEvents).get();
    final savingsGoals = await _db.select(_db.savingsGoals).get();
    final savingsContributions = await _db
        .select(_db.savingsContributions)
        .get();
    final receiptAttachments = await _db.select(_db.receiptAttachments).get();
    final transactionAllocations = await _db
        .select(_db.transactionAllocations)
        .get();
    final monthlyReviewSnapshots = await _db
        .select(_db.monthlyReviewSnapshots)
        .get();
    final exchangeRates = await _db.select(_db.exchangeRates).get();
    final diagnosticSessionLogs = await _db
        .select(_db.diagnosticSessionLogs)
        .get();
    final appSettings = await _db.select(_db.appSettings).get();

    return {
      'banks': banks
          .map(
            (r) => {
              'id': r.id,
              'name': r.name,
              'type': r.type,
              'colorHex': r.colorHex,
              'iconName': r.iconName,
              'notes': r.notes,
              'isActive': r.isActive,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'accounts': accounts
          .map(
            (r) => {
              'id': r.id,
              'bankId': r.bankId,
              'name': r.name,
              'accountType': r.accountType,
              'currency': r.currency,
              'openingBalanceMinor': r.openingBalanceMinor,
              'openingBalanceDate': r.openingBalanceDate
                  ?.toUtc()
                  .toIso8601String(),
              'openingBalanceSource': r.openingBalanceSource,
              'lastReconciledAt': r.lastReconciledAt?.toUtc().toIso8601String(),
              'lastStatementBalanceMinor': r.lastStatementBalanceMinor,
              'lastStatementBalanceDate': r.lastStatementBalanceDate
                  ?.toUtc()
                  .toIso8601String(),
              'isArchived': r.isArchived,
              'maskedAccountNumber': r.maskedAccountNumber,
              'accountIdentifier': r.accountIdentifier,
              'description': r.description,
              'isActive': r.isActive,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'categories': categories
          .map(
            (r) => {
              'id': r.id,
              'nameAr': r.nameAr,
              'nameTr': r.nameTr,
              'customName': r.customName,
              'kind': r.kind,
              'iconName': r.iconName,
              'colorHex': r.colorHex,
              'description': r.description,
              'monthlyBudgetMinor': r.monthlyBudgetMinor,
              'budgetCurrency': r.budgetCurrency,
              'sortOrder': r.sortOrder,
              'isArchived': r.isArchived,
              'isSystem': r.isSystem,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'transactions': transactions
          .map(
            (r) => {
              'id': r.id,
              'type': r.type,
              'accountId': r.accountId,
              'categoryId': r.categoryId,
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'description': r.description,
              'date': r.date.toUtc().toIso8601String(),
              'notes': r.notes,
              'reference': r.reference,
              'source': r.source,
              'dedupeKey': r.dedupeKey,
              'isVoided': r.isVoided,
              'voidedAt': r.voidedAt?.toUtc().toIso8601String(),
              'voidReason': r.voidReason,
              'reversalOfTransactionId': r.reversalOfTransactionId,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'transfers': transfers
          .map(
            (r) => {
              'id': r.id,
              'sourceAccountId': r.sourceAccountId,
              'destinationAccountId': r.destinationAccountId,
              'sourceAmountMinor': r.sourceAmountMinor,
              'sourceCurrency': r.sourceCurrency,
              'destinationAmountMinor': r.destinationAmountMinor,
              'destinationCurrency': r.destinationCurrency,
              'exchangeRate': r.exchangeRate,
              'description': r.description,
              'date': r.date.toUtc().toIso8601String(),
              'notes': r.notes,
              'reference': r.reference,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'debts': debts
          .map(
            (r) => {
              'id': r.id,
              'counterparty': r.counterparty,
              'principalMinor': r.principalMinor,
              'currency': r.currency,
              'direction': r.direction,
              'createdDate': r.createdDate.toUtc().toIso8601String(),
              'dueDate': r.dueDate?.toUtc().toIso8601String(),
              'description': r.description,
              'linkedAccountId': r.linkedAccountId,
              'status': r.status,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'debt_installments': debtInstallments
          .map(
            (r) => {
              'id': r.id,
              'debtId': r.debtId,
              'installmentNumber': r.installmentNumber,
              'amountMinor': r.amountMinor,
              'paidMinor': r.paidMinor,
              'dueDate': r.dueDate.toUtc().toIso8601String(),
              'status': r.status,
              'paidAt': r.paidAt?.toUtc().toIso8601String(),
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'debt_payments': debtPayments
          .map(
            (r) => {
              'id': r.id,
              'debtId': r.debtId,
              'installmentId': r.installmentId,
              'accountId': r.accountId,
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'paymentDate': r.paymentDate.toUtc().toIso8601String(),
              'paymentKind': r.paymentKind,
              'cashTransactionId': r.cashTransactionId,
              'idempotencyKey': r.idempotencyKey,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'notification_rules': notificationRules
          .map(
            (r) => {
              'id': r.id,
              'ruleType': r.ruleType,
              'title': r.title,
              'hour': r.hour,
              'minute': r.minute,
              'dayOfMonth': r.dayOfMonth,
              'daysBeforeDue': r.daysBeforeDue,
              'isEnabled': r.isEnabled,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'monitored_bank_senders': monitoredSenders
          .map(
            (r) => {
              'id': r.id,
              'sourceType': r.sourceType,
              'senderName': r.senderName,
              'senderIdentifier': r.senderIdentifier,
              'bankId': r.bankId,
              'accountId': r.accountId,
              'isEnabled': r.isEnabled,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'pending_bank_suggestions': pendingSuggestions
          .map(
            (r) => {
              'id': r.id,
              'sourceType': r.sourceType,
              'senderIdentifier': r.senderIdentifier,
              'senderRuleId': r.senderRuleId,
              'bankId': r.bankId,
              'accountId': r.accountId,
              'suggestedDirection': r.suggestedDirection,
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'snippet': r.snippet,
              'contentHash': r.contentHash,
              'receivedAt': r.receivedAt.toUtc().toIso8601String(),
              'status': r.status,
              'resolvedTransactionId': r.resolvedTransactionId,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'recurring_income_rules': recurringIncomeRules
          .map(
            (r) => {
              'id': r.id,
              'name': r.name,
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'frequency': r.frequency,
              'customIntervalDays': r.customIntervalDays,
              'dayOfMonth': r.dayOfMonth,
              'accountId': r.accountId,
              'categoryId': r.categoryId,
              'recordingMode': r.recordingMode,
              'status': r.status,
              'startDate': r.startDate.toUtc().toIso8601String(),
              'nextScheduledDate': r.nextScheduledDate
                  .toUtc()
                  .toIso8601String(),
              'lastGeneratedDate': r.lastGeneratedDate
                  ?.toUtc()
                  .toIso8601String(),
              'reminderDaysBefore': r.reminderDaysBefore,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'recurring_expense_rules': recurringExpenseRules
          .map(
            (r) => {
              'id': r.id,
              'name': r.name,
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'frequency': r.frequency,
              'customIntervalDays': r.customIntervalDays,
              'dayOfMonth': r.dayOfMonth,
              'accountId': r.accountId,
              'categoryId': r.categoryId,
              'recordingMode': r.recordingMode,
              'status': r.status,
              'startDate': r.startDate.toUtc().toIso8601String(),
              'nextScheduledDate': r.nextScheduledDate
                  .toUtc()
                  .toIso8601String(),
              'lastGeneratedDate': r.lastGeneratedDate
                  ?.toUtc()
                  .toIso8601String(),
              'reminderDaysBefore': r.reminderDaysBefore,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'recurring_occurrences': recurringOccurrences
          .map(
            (r) => {
              'id': r.id,
              'ruleKind': r.ruleKind,
              'ruleId': r.ruleId,
              'scheduledDate': r.scheduledDate.toUtc().toIso8601String(),
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'accountId': r.accountId,
              'status': r.status,
              'transactionId': r.transactionId,
              'idempotencyKey': r.idempotencyKey,
              'isAutoEntry': r.isAutoEntry,
              'resolvedAt': r.resolvedAt?.toUtc().toIso8601String(),
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'subscriptions': subscriptions
          .map(
            (r) => {
              'id': r.id,
              'name': r.name,
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'billingFrequency': r.billingFrequency,
              'customIntervalDays': r.customIntervalDays,
              'startDate': r.startDate.toUtc().toIso8601String(),
              'nextBillingDate': r.nextBillingDate.toUtc().toIso8601String(),
              'cancellationDate': r.cancellationDate?.toUtc().toIso8601String(),
              'accountId': r.accountId,
              'categoryId': r.categoryId,
              'status': r.status,
              'recordingMode': r.recordingMode,
              'reminderEnabled': r.reminderEnabled,
              'reminderDaysBefore': r.reminderDaysBefore,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'subscription_billing_periods': subscriptionBillingPeriods
          .map(
            (r) => {
              'id': r.id,
              'subscriptionId': r.subscriptionId,
              'periodStart': r.periodStart.toUtc().toIso8601String(),
              'periodEnd': r.periodEnd.toUtc().toIso8601String(),
              'dueDate': r.dueDate.toUtc().toIso8601String(),
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'status': r.status,
              'transactionId': r.transactionId,
              'idempotencyKey': r.idempotencyKey,
              'isAutoEntry': r.isAutoEntry,
              'paidAt': r.paidAt?.toUtc().toIso8601String(),
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'statement_import_batches': statementImportBatches
          .map(
            (r) => {
              'id': r.id,
              'status': r.status,
              'totalFiles': r.totalFiles,
              'totalRows': r.totalRows,
              'committedRows': r.committedRows,
              'skippedRows': r.skippedRows,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'statement_import_files': statementImportFiles
          .map(
            (r) => {
              'id': r.id,
              'batchId': r.batchId,
              'fileName': r.fileName,
              'fileFormat': r.fileFormat,
              'fileSha256': r.fileSha256,
              'selectedBankId': r.selectedBankId,
              'selectedAccountId': r.selectedAccountId,
              'selectedCurrency': r.selectedCurrency,
              'parserName': r.parserName,
              'parserConfidence': r.parserConfidence,
              'unsupportedFieldsJson': r.unsupportedFieldsJson,
              'detectedAccountIdentifier': r.detectedAccountIdentifier,
              'accountIdentityStatus': r.accountIdentityStatus,
              'detectedCurrency': r.detectedCurrency,
              'periodStart': r.periodStart?.toUtc().toIso8601String(),
              'periodEnd': r.periodEnd?.toUtc().toIso8601String(),
              'reportedOpeningBalanceMinor': r.reportedOpeningBalanceMinor,
              'reportedClosingBalanceMinor': r.reportedClosingBalanceMinor,
              'openingBalanceProvenance': r.openingBalanceProvenance,
              'inferredOpeningBalanceDate': r.inferredOpeningBalanceDate
                  ?.toUtc()
                  .toIso8601String(),
              'chainMismatchCount': r.chainMismatchCount,
              'rolledBackAt': r.rolledBackAt?.toUtc().toIso8601String(),
              'rawHeadersJson': r.rawHeadersJson,
              'columnMappingJson': r.columnMappingJson,
              'sectionLabel': r.sectionLabel,
              'status': r.status,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'statement_import_rows': statementImportRows
          .map(
            (r) => {
              'id': r.id,
              'fileId': r.fileId,
              'rowIndex': r.rowIndex,
              'transactionDate': r.transactionDate?.toUtc().toIso8601String(),
              'postingDate': r.postingDate?.toUtc().toIso8601String(),
              'rawDescription': r.rawDescription,
              'normalizedDescription': r.normalizedDescription,
              'referenceId': r.referenceId,
              'counterparty': r.counterparty,
              'creditMinor': r.creditMinor,
              'debitMinor': r.debitMinor,
              'currency': r.currency,
              'runningBalanceMinor': r.runningBalanceMinor,
              'rawRowJson': r.rawRowJson,
              'suggestedClassification': r.suggestedClassification,
              'userClassification': r.userClassification,
              'categoryId': r.categoryId,
              'duplicateStatus': r.duplicateStatus,
              'duplicateExistingTxId': r.duplicateExistingTxId,
              'duplicateDecision': r.duplicateDecision,
              'transferMatchStatus': r.transferMatchStatus,
              'matchedCounterpartRowId': r.matchedCounterpartRowId,
              'transferDestinationAccountId': r.transferDestinationAccountId,
              'isReversalOrCancelled': r.isReversalOrCancelled,
              'isUncertain': r.isUncertain,
              'uncertaintyReason': r.uncertaintyReason,
              'approvalStatus': r.approvalStatus,
              'committedTransactionId': r.committedTransactionId,
              'committedTransferId': r.committedTransferId,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'statement_reconciliation_results': statementReconciliationResults
          .map(
            (r) => {
              'id': r.id,
              'fileId': r.fileId,
              'reportedOpeningMinor': r.reportedOpeningMinor,
              'reportedClosingMinor': r.reportedClosingMinor,
              'totalCreditsMinor': r.totalCreditsMinor,
              'totalDebitsMinor': r.totalDebitsMinor,
              'expectedClosingMinor': r.expectedClosingMinor,
              'differenceMinor': r.differenceMinor,
              'accountPeriodExpectedMinor': r.accountPeriodExpectedMinor,
              'status': r.status,
              'suspiciousRowIndicesJson': r.suspiciousRowIndicesJson,
              'diagnosticNotes': r.diagnosticNotes,
              'exceptionalOverrideConfirmed': r.exceptionalOverrideConfirmed,
              'exceptionalOverrideReason': r.exceptionalOverrideReason,
              'computedAt': r.computedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'statement_import_audit_logs': statementImportAuditLogs
          .map(
            (r) => {
              'id': r.id,
              'batchId': r.batchId,
              'fileId': r.fileId,
              'rowId': r.rowId,
              'eventType': r.eventType,
              'detailsJson': r.detailsJson,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'todo_categories': todoCategories
          .map(
            (r) => {
              'id': r.id,
              'nameAr': r.nameAr,
              'nameTr': r.nameTr,
              'customName': r.customName,
              'iconName': r.iconName,
              'colorHex': r.colorHex,
              'sortOrder': r.sortOrder,
              'isArchived': r.isArchived,
              'isSystem': r.isSystem,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'todo_tasks': todoTasks
          .map(
            (r) => {
              'id': r.id,
              'title': r.title,
              'description': r.description,
              'categoryId': r.categoryId,
              'customCategory': r.customCategory,
              'priority': r.priority,
              'status': r.status,
              'dueDate': r.dueDate?.toUtc().toIso8601String(),
              'reminderAt': r.reminderAt?.toUtc().toIso8601String(),
              'completedAt': r.completedAt?.toUtc().toIso8601String(),
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'todo_notification_settings': todoNotificationSettings
          .map(
            (r) => {
              'id': r.id,
              'remindersEnabled': r.remindersEnabled,
              'upcomingEnabled': r.upcomingEnabled,
              'upcomingMinutesBefore': r.upcomingMinutesBefore,
              'overdueEnabled': r.overdueEnabled,
              'overdueNotifyHour': r.overdueNotifyHour,
              'overdueNotifyMinute': r.overdueNotifyMinute,
              'customTemplatesJson': r.customTemplatesJson,
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'budgets': budgets
          .map(
            (r) => {
              'id': r.id,
              'name': r.name,
              'categoryId': r.categoryId,
              'accountId': r.accountId,
              'currency': r.currency,
              'limitMinor': r.limitMinor,
              'warningThresholdPercent': r.warningThresholdPercent,
              'rolloverEnabled': r.rolloverEnabled,
              'isActive': r.isActive,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'budget_periods': budgetPeriods
          .map(
            (r) => {
              'id': r.id,
              'budgetId': r.budgetId,
              'year': r.year,
              'month': r.month,
              'baseLimitMinor': r.baseLimitMinor,
              'rolloverMinor': r.rolloverMinor,
              'effectiveLimitMinor': r.effectiveLimitMinor,
              'alert80SentAt': r.alert80SentAt?.toUtc().toIso8601String(),
              'alert100SentAt': r.alert100SentAt?.toUtc().toIso8601String(),
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'calendar_events': calendarEvents
          .map(
            (r) => {
              'id': r.id,
              'title': r.title,
              'description': r.description,
              'eventType': r.eventType,
              'startAt': r.startAt.toUtc().toIso8601String(),
              'endAt': r.endAt?.toUtc().toIso8601String(),
              'isAllDay': r.isAllDay,
              'recurrence': r.recurrence,
              'anchorDay': r.anchorDay,
              'reminderMinutesBefore': r.reminderMinutesBefore,
              'colorHex': r.colorHex,
              'status': r.status,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'savings_goals': savingsGoals
          .map(
            (r) => {
              'id': r.id,
              'name': r.name,
              'targetAmountMinor': r.targetAmountMinor,
              'currency': r.currency,
              'targetDate': r.targetDate?.toUtc().toIso8601String(),
              'allocationMode': r.allocationMode,
              'linkedAccountId': r.linkedAccountId,
              'status': r.status,
              'iconName': r.iconName,
              'colorHex': r.colorHex,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'savings_contributions': savingsContributions
          .map(
            (r) => {
              'id': r.id,
              'goalId': r.goalId,
              'kind': r.kind,
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'contributionDate': r.contributionDate.toUtc().toIso8601String(),
              'contributionMode': r.contributionMode,
              'transferId': r.transferId,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'receipt_attachments': receiptAttachments
          .map(
            (r) => {
              'id': r.id,
              'transactionId': r.transactionId,
              'categoryId': r.categoryId,
              'fileName': r.fileName,
              'mimeType': r.mimeType,
              'relativePath': r.relativePath,
              'thumbnailRelativePath': r.thumbnailRelativePath,
              'fileSizeBytes': r.fileSizeBytes,
              'sha256': r.sha256,
              'receiptDate': r.receiptDate?.toUtc().toIso8601String(),
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'transaction_allocations': transactionAllocations
          .map(
            (r) => {
              'id': r.id,
              'transactionId': r.transactionId,
              'categoryId': r.categoryId,
              'amountMinor': r.amountMinor,
              'currency': r.currency,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'monthly_review_snapshots': monthlyReviewSnapshots
          .map(
            (r) => {
              'id': r.id,
              'year': r.year,
              'month': r.month,
              'payloadJson': r.payloadJson,
              'dataFingerprint': r.dataFingerprint,
              'isOutdated': r.isOutdated,
              'generatedAt': r.generatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'exchange_rates': exchangeRates
          .map(
            (r) => {
              'id': r.id,
              'baseCurrency': r.baseCurrency,
              'quoteCurrency': r.quoteCurrency,
              'rateScaled10000': r.rateScaled10000,
              'buyingRateScaled10000': r.buyingRateScaled10000,
              'sellingRateScaled10000': r.sellingRateScaled10000,
              'source': r.source,
              'rateType': r.rateType,
              'publishedDate': r.publishedDate.toUtc().toIso8601String(),
              'fetchedAt': r.fetchedAt.toUtc().toIso8601String(),
              'isManualOverride': r.isManualOverride,
              'isActive': r.isActive,
              'notes': r.notes,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'diagnostic_session_logs': diagnosticSessionLogs
          .map(
            (r) => {
              'id': r.id,
              'sessionId': r.sessionId,
              'eventType': r.eventType,
              'clientInfo': r.clientInfo,
              'toolName': r.toolName,
              'scope': r.scope,
              'detailsJson': r.detailsJson,
              'createdAt': r.createdAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
      'app_settings': appSettings
          .map(
            (r) => {
              'key': r.key,
              'value': r.value,
              'updatedAt': r.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList(),
    };
  }

  // ---------------------------------------------------------------------------
  // Restore Table Helpers
  // ---------------------------------------------------------------------------

  Future<void> _restoreBanks(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.banks)
          .insert(
            BanksCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              name: _reqString(r, 'name'),
              type: Value(_optString(r, 'type') ?? 'bank'),
              colorHex: Value(_optString(r, 'colorHex') ?? '#0F766E'),
              iconName: Value(_optString(r, 'iconName') ?? 'account_balance'),
              notes: Value(_optString(r, 'notes')),
              isActive: Value(_optBool(r, 'isActive') ?? true),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreAccounts(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.accounts)
          .insert(
            AccountsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              bankId: _reqInt(r, 'bankId'),
              name: _reqString(r, 'name'),
              accountType: Value(_optString(r, 'accountType') ?? 'current'),
              currency: _reqCurrency(r, 'currency'),
              openingBalanceMinor: Value(
                _optInt(r, 'openingBalanceMinor') ?? 0,
              ),
              openingBalanceDate: Value(
                r['openingBalanceDate'] != null
                    ? _parseDate(r['openingBalanceDate'])
                    : null,
              ),
              openingBalanceSource: Value(
                _optString(r, 'openingBalanceSource') ?? 'manual',
              ),
              lastReconciledAt: Value(
                r['lastReconciledAt'] != null
                    ? _parseDate(r['lastReconciledAt'])
                    : null,
              ),
              lastStatementBalanceMinor: Value(
                _optInt(r, 'lastStatementBalanceMinor'),
              ),
              lastStatementBalanceDate: Value(
                r['lastStatementBalanceDate'] != null
                    ? _parseDate(r['lastStatementBalanceDate'])
                    : null,
              ),
              isArchived: Value(_optBool(r, 'isArchived') ?? false),
              maskedAccountNumber: Value(_optString(r, 'maskedAccountNumber')),
              accountIdentifier: Value(_optString(r, 'accountIdentifier')),
              description: Value(_optString(r, 'description')),
              isActive: Value(_optBool(r, 'isActive') ?? true),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreCategories(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.categories)
          .insert(
            CategoriesCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              nameAr: _reqString(r, 'nameAr'),
              nameTr: _reqString(r, 'nameTr'),
              customName: Value(_optString(r, 'customName')),
              kind: Value(_optString(r, 'kind') ?? 'expense'),
              iconName: Value(_optString(r, 'iconName') ?? 'category'),
              colorHex: Value(_optString(r, 'colorHex') ?? '#0F766E'),
              description: Value(_optString(r, 'description')),
              monthlyBudgetMinor: Value(_optInt(r, 'monthlyBudgetMinor')),
              budgetCurrency: Value(_optCurrency(r, 'budgetCurrency') ?? 'TRY'),
              sortOrder: Value(_optInt(r, 'sortOrder') ?? 0),
              isArchived: Value(_optBool(r, 'isArchived') ?? false),
              isSystem: Value(_optBool(r, 'isSystem') ?? false),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreTransactions(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.transactions)
          .insert(
            TransactionsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              type: _reqString(r, 'type'),
              accountId: _reqInt(r, 'accountId'),
              categoryId: Value(_optInt(r, 'categoryId')),
              amountMinor: _reqInt(r, 'amountMinor'),
              currency: _reqCurrency(r, 'currency'),
              description: Value(_optString(r, 'description') ?? ''),
              date: _parseDate(r['date']),
              notes: Value(_optString(r, 'notes')),
              reference: Value(_optString(r, 'reference')),
              source: Value(_optString(r, 'source') ?? 'manual'),
              dedupeKey: Value(_optString(r, 'dedupeKey')),
              isVoided: Value(_optBool(r, 'isVoided') ?? false),
              voidedAt: Value(
                r['voidedAt'] != null ? _parseDate(r['voidedAt']) : null,
              ),
              voidReason: Value(_optString(r, 'voidReason')),
              reversalOfTransactionId: Value(
                _optInt(r, 'reversalOfTransactionId'),
              ),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreTransfers(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.transfers)
          .insert(
            TransfersCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              sourceAccountId: _reqInt(r, 'sourceAccountId'),
              destinationAccountId: _reqInt(r, 'destinationAccountId'),
              sourceAmountMinor: _reqInt(r, 'sourceAmountMinor'),
              sourceCurrency: _reqCurrency(r, 'sourceCurrency'),
              destinationAmountMinor: _reqInt(r, 'destinationAmountMinor'),
              destinationCurrency: _reqCurrency(r, 'destinationCurrency'),
              exchangeRate: Value(_optDouble(r, 'exchangeRate')),
              description: Value(_optString(r, 'description') ?? ''),
              date: _parseDate(r['date']),
              notes: Value(_optString(r, 'notes')),
              reference: Value(_optString(r, 'reference')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreDebts(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.debts)
          .insert(
            DebtsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              counterparty: _reqString(r, 'counterparty'),
              principalMinor: _reqInt(r, 'principalMinor'),
              currency: _reqCurrency(r, 'currency'),
              direction: _reqString(r, 'direction'),
              createdDate: _parseDate(r['createdDate']),
              dueDate: Value(
                r['dueDate'] != null ? _parseDate(r['dueDate']) : null,
              ),
              description: Value(_optString(r, 'description') ?? ''),
              linkedAccountId: Value(_optInt(r, 'linkedAccountId')),
              status: Value(_optString(r, 'status') ?? 'active'),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreDebtInstallments(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.debtInstallments)
          .insert(
            DebtInstallmentsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              debtId: _reqInt(r, 'debtId'),
              installmentNumber: _reqInt(r, 'installmentNumber'),
              amountMinor: _reqInt(r, 'amountMinor'),
              paidMinor: Value(_optInt(r, 'paidMinor') ?? 0),
              dueDate: _parseDate(r['dueDate']),
              status: Value(_optString(r, 'status') ?? 'pending'),
              paidAt: Value(
                r['paidAt'] != null ? _parseDate(r['paidAt']) : null,
              ),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreDebtPayments(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.debtPayments)
          .insert(
            DebtPaymentsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              debtId: _reqInt(r, 'debtId'),
              installmentId: Value(_optInt(r, 'installmentId')),
              accountId: Value(_optInt(r, 'accountId')),
              amountMinor: _reqInt(r, 'amountMinor'),
              currency: _reqCurrency(r, 'currency'),
              paymentDate: _parseDate(r['paymentDate']),
              paymentKind: Value(
                _optString(r, 'paymentKind') ?? 'cash_payment',
              ),
              cashTransactionId: Value(_optInt(r, 'cashTransactionId')),
              idempotencyKey: Value(_optString(r, 'idempotencyKey')),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreNotificationRules(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.notificationRules)
          .insert(
            NotificationRulesCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              ruleType: _reqString(r, 'ruleType'),
              title: _reqString(r, 'title'),
              hour: Value(_optInt(r, 'hour') ?? 21),
              minute: Value(_optInt(r, 'minute') ?? 0),
              dayOfMonth: Value(_optInt(r, 'dayOfMonth')),
              daysBeforeDue: Value(_optInt(r, 'daysBeforeDue')),
              isEnabled: Value(_optBool(r, 'isEnabled') ?? true),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreMonitoredBankSenders(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.monitoredBankSenders)
          .insert(
            MonitoredBankSendersCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              sourceType: _reqString(r, 'sourceType'),
              senderName: _reqString(r, 'senderName'),
              senderIdentifier: _reqString(r, 'senderIdentifier'),
              bankId: Value(_optInt(r, 'bankId')),
              accountId: Value(_optInt(r, 'accountId')),
              isEnabled: Value(_optBool(r, 'isEnabled') ?? false),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restorePendingBankSuggestions(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.pendingBankSuggestions)
          .insert(
            PendingBankSuggestionsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              sourceType: _reqString(r, 'sourceType'),
              senderIdentifier: _reqString(r, 'senderIdentifier'),
              senderRuleId: Value(_optInt(r, 'senderRuleId')),
              bankId: Value(_optInt(r, 'bankId')),
              accountId: Value(_optInt(r, 'accountId')),
              suggestedDirection: Value(
                _optString(r, 'suggestedDirection') ?? 'unknown',
              ),
              amountMinor: Value(_optInt(r, 'amountMinor')),
              currency: Value(_optCurrency(r, 'currency')),
              snippet: _reqString(r, 'snippet'),
              contentHash: _reqString(r, 'contentHash'),
              receivedAt: _parseDate(r['receivedAt']),
              status: Value(_optString(r, 'status') ?? 'pending'),
              resolvedTransactionId: Value(_optInt(r, 'resolvedTransactionId')),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreRecurringIncomeRules(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.recurringIncomeRules)
          .insert(
            RecurringIncomeRulesCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              name: _reqString(r, 'name'),
              amountMinor: _reqInt(r, 'amountMinor'),
              currency: _reqCurrency(r, 'currency'),
              frequency: _reqString(r, 'frequency'),
              customIntervalDays: Value(_optInt(r, 'customIntervalDays')),
              dayOfMonth: Value(_optInt(r, 'dayOfMonth')),
              accountId: _reqInt(r, 'accountId'),
              categoryId: Value(_optInt(r, 'categoryId')),
              recordingMode: Value(
                _optString(r, 'recordingMode') ?? 'confirmation',
              ),
              status: Value(_optString(r, 'status') ?? 'active'),
              startDate: _parseDate(r['startDate']),
              nextScheduledDate: _parseDate(r['nextScheduledDate']),
              lastGeneratedDate: Value(
                r['lastGeneratedDate'] != null
                    ? _parseDate(r['lastGeneratedDate'])
                    : null,
              ),
              reminderDaysBefore: Value(_optInt(r, 'reminderDaysBefore') ?? 1),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreRecurringExpenseRules(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.recurringExpenseRules)
          .insert(
            RecurringExpenseRulesCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              name: _reqString(r, 'name'),
              amountMinor: _reqInt(r, 'amountMinor'),
              currency: _reqCurrency(r, 'currency'),
              frequency: _reqString(r, 'frequency'),
              customIntervalDays: Value(_optInt(r, 'customIntervalDays')),
              dayOfMonth: Value(_optInt(r, 'dayOfMonth')),
              accountId: _reqInt(r, 'accountId'),
              categoryId: Value(_optInt(r, 'categoryId')),
              recordingMode: Value(
                _optString(r, 'recordingMode') ?? 'confirmation',
              ),
              status: Value(_optString(r, 'status') ?? 'active'),
              startDate: _parseDate(r['startDate']),
              nextScheduledDate: _parseDate(r['nextScheduledDate']),
              lastGeneratedDate: Value(
                r['lastGeneratedDate'] != null
                    ? _parseDate(r['lastGeneratedDate'])
                    : null,
              ),
              reminderDaysBefore: Value(_optInt(r, 'reminderDaysBefore') ?? 1),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreRecurringOccurrences(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.recurringOccurrences)
          .insert(
            RecurringOccurrencesCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              ruleKind: _reqString(r, 'ruleKind'),
              ruleId: _reqInt(r, 'ruleId'),
              scheduledDate: _parseDate(r['scheduledDate']),
              amountMinor: _reqInt(r, 'amountMinor'),
              currency: _reqCurrency(r, 'currency'),
              accountId: _reqInt(r, 'accountId'),
              status: Value(_optString(r, 'status') ?? 'pending'),
              transactionId: Value(_optInt(r, 'transactionId')),
              idempotencyKey: _reqString(r, 'idempotencyKey'),
              isAutoEntry: Value(_optBool(r, 'isAutoEntry') ?? false),
              resolvedAt: Value(
                r['resolvedAt'] != null ? _parseDate(r['resolvedAt']) : null,
              ),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreSubscriptions(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.subscriptions)
          .insert(
            SubscriptionsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              name: _reqString(r, 'name'),
              amountMinor: _reqInt(r, 'amountMinor'),
              currency: _reqCurrency(r, 'currency'),
              billingFrequency: _reqString(r, 'billingFrequency'),
              customIntervalDays: Value(_optInt(r, 'customIntervalDays')),
              startDate: _parseDate(r['startDate']),
              nextBillingDate: _parseDate(r['nextBillingDate']),
              cancellationDate: Value(
                r['cancellationDate'] != null
                    ? _parseDate(r['cancellationDate'])
                    : null,
              ),
              accountId: Value(_optInt(r, 'accountId')),
              categoryId: Value(_optInt(r, 'categoryId')),
              status: Value(_optString(r, 'status') ?? 'active'),
              recordingMode: Value(
                _optString(r, 'recordingMode') ?? 'confirmation',
              ),
              reminderEnabled: Value(_optBool(r, 'reminderEnabled') ?? true),
              reminderDaysBefore: Value(_optInt(r, 'reminderDaysBefore') ?? 2),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreSubscriptionBillingPeriods(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.subscriptionBillingPeriods)
          .insert(
            SubscriptionBillingPeriodsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              subscriptionId: _reqInt(r, 'subscriptionId'),
              periodStart: _parseDate(r['periodStart']),
              periodEnd: _parseDate(r['periodEnd']),
              dueDate: _parseDate(r['dueDate']),
              amountMinor: _reqInt(r, 'amountMinor'),
              currency: _reqCurrency(r, 'currency'),
              status: Value(_optString(r, 'status') ?? 'upcoming'),
              transactionId: Value(_optInt(r, 'transactionId')),
              idempotencyKey: _reqString(r, 'idempotencyKey'),
              isAutoEntry: Value(_optBool(r, 'isAutoEntry') ?? false),
              paidAt: Value(
                r['paidAt'] != null ? _parseDate(r['paidAt']) : null,
              ),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreStatementImportBatches(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.statementImportBatches)
          .insert(
            StatementImportBatchesCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              status: Value(_optString(r, 'status') ?? 'staging'),
              totalFiles: Value(_optInt(r, 'totalFiles') ?? 0),
              totalRows: Value(_optInt(r, 'totalRows') ?? 0),
              committedRows: Value(_optInt(r, 'committedRows') ?? 0),
              skippedRows: Value(_optInt(r, 'skippedRows') ?? 0),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreStatementImportFiles(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.statementImportFiles)
          .insert(
            StatementImportFilesCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              batchId: _reqInt(r, 'batchId'),
              fileName: _reqString(r, 'fileName'),
              fileFormat: _reqString(r, 'fileFormat'),
              fileSha256: _reqString(r, 'fileSha256'),
              selectedBankId: Value(_optInt(r, 'selectedBankId')),
              selectedAccountId: Value(_optInt(r, 'selectedAccountId')),
              selectedCurrency: Value(_optCurrency(r, 'selectedCurrency')),
              parserName: _reqString(r, 'parserName'),
              parserConfidence: Value(_optDouble(r, 'parserConfidence') ?? 0.0),
              unsupportedFieldsJson: Value(
                _optString(r, 'unsupportedFieldsJson') ?? '[]',
              ),
              detectedAccountIdentifier: Value(
                _optString(r, 'detectedAccountIdentifier'),
              ),
              accountIdentityStatus: Value(
                _optString(r, 'accountIdentityStatus') ?? 'unmapped',
              ),
              detectedCurrency: Value(_optCurrency(r, 'detectedCurrency')),
              periodStart: Value(
                r['periodStart'] != null ? _parseDate(r['periodStart']) : null,
              ),
              periodEnd: Value(
                r['periodEnd'] != null ? _parseDate(r['periodEnd']) : null,
              ),
              reportedOpeningBalanceMinor: Value(
                _optInt(r, 'reportedOpeningBalanceMinor'),
              ),
              reportedClosingBalanceMinor: Value(
                _optInt(r, 'reportedClosingBalanceMinor'),
              ),
              openingBalanceProvenance: Value(
                _optString(r, 'openingBalanceProvenance'),
              ),
              inferredOpeningBalanceDate: Value(
                r['inferredOpeningBalanceDate'] != null
                    ? _parseDate(r['inferredOpeningBalanceDate'])
                    : null,
              ),
              chainMismatchCount: Value(_optInt(r, 'chainMismatchCount') ?? 0),
              rolledBackAt: Value(
                r['rolledBackAt'] != null
                    ? _parseDate(r['rolledBackAt'])
                    : null,
              ),
              rawHeadersJson: Value(_optString(r, 'rawHeadersJson') ?? '[]'),
              columnMappingJson: Value(_optString(r, 'columnMappingJson')),
              sectionLabel: Value(_optString(r, 'sectionLabel')),
              status: Value(_optString(r, 'status') ?? 'pending_mapping'),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreStatementImportRows(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.statementImportRows)
          .insert(
            StatementImportRowsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              fileId: _reqInt(r, 'fileId'),
              rowIndex: _reqInt(r, 'rowIndex'),
              transactionDate: Value(
                r['transactionDate'] != null
                    ? _parseDate(r['transactionDate'])
                    : null,
              ),
              postingDate: Value(
                r['postingDate'] != null ? _parseDate(r['postingDate']) : null,
              ),
              rawDescription: Value(_optString(r, 'rawDescription') ?? ''),
              normalizedDescription: Value(
                _optString(r, 'normalizedDescription') ?? '',
              ),
              referenceId: Value(_optString(r, 'referenceId')),
              counterparty: Value(_optString(r, 'counterparty')),
              creditMinor: Value(_optInt(r, 'creditMinor')),
              debitMinor: Value(_optInt(r, 'debitMinor')),
              currency: Value(_optCurrency(r, 'currency')),
              runningBalanceMinor: Value(_optInt(r, 'runningBalanceMinor')),
              rawRowJson: Value(_optString(r, 'rawRowJson') ?? '{}'),
              suggestedClassification: Value(
                _optString(r, 'suggestedClassification') ?? 'unclassified',
              ),
              userClassification: Value(_optString(r, 'userClassification')),
              categoryId: Value(_optInt(r, 'categoryId')),
              duplicateStatus: Value(
                _optString(r, 'duplicateStatus') ?? 'none',
              ),
              duplicateExistingTxId: Value(_optInt(r, 'duplicateExistingTxId')),
              duplicateDecision: Value(
                _optString(r, 'duplicateDecision') ?? 'pending',
              ),
              transferMatchStatus: Value(
                _optString(r, 'transferMatchStatus') ?? 'none',
              ),
              matchedCounterpartRowId: Value(
                _optInt(r, 'matchedCounterpartRowId'),
              ),
              transferDestinationAccountId: Value(
                _optInt(r, 'transferDestinationAccountId'),
              ),
              isReversalOrCancelled: Value(
                _optBool(r, 'isReversalOrCancelled') ?? false,
              ),
              isUncertain: Value(_optBool(r, 'isUncertain') ?? false),
              uncertaintyReason: Value(_optString(r, 'uncertaintyReason')),
              approvalStatus: Value(
                _optString(r, 'approvalStatus') ?? 'pending',
              ),
              committedTransactionId: Value(
                _optInt(r, 'committedTransactionId'),
              ),
              committedTransferId: Value(_optInt(r, 'committedTransferId')),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreStatementReconciliationResults(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.statementReconciliationResults)
          .insert(
            StatementReconciliationResultsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              fileId: _reqInt(r, 'fileId'),
              reportedOpeningMinor: Value(_optInt(r, 'reportedOpeningMinor')),
              reportedClosingMinor: Value(_optInt(r, 'reportedClosingMinor')),
              totalCreditsMinor: Value(_optInt(r, 'totalCreditsMinor') ?? 0),
              totalDebitsMinor: Value(_optInt(r, 'totalDebitsMinor') ?? 0),
              expectedClosingMinor: Value(_optInt(r, 'expectedClosingMinor')),
              differenceMinor: Value(_optInt(r, 'differenceMinor')),
              accountPeriodExpectedMinor: Value(
                _optInt(r, 'accountPeriodExpectedMinor'),
              ),
              status: Value(_optString(r, 'status') ?? 'unavailable'),
              suspiciousRowIndicesJson: Value(
                _optString(r, 'suspiciousRowIndicesJson') ?? '[]',
              ),
              diagnosticNotes: Value(_optString(r, 'diagnosticNotes') ?? ''),
              exceptionalOverrideConfirmed: Value(
                _optBool(r, 'exceptionalOverrideConfirmed') ?? false,
              ),
              exceptionalOverrideReason: Value(
                _optString(r, 'exceptionalOverrideReason'),
              ),
              computedAt: Value(_parseDate(r['computedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreStatementImportAuditLogs(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.statementImportAuditLogs)
          .insert(
            StatementImportAuditLogsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              batchId: _reqInt(r, 'batchId'),
              fileId: Value(_optInt(r, 'fileId')),
              rowId: Value(_optInt(r, 'rowId')),
              eventType: _reqString(r, 'eventType'),
              detailsJson: Value(_optString(r, 'detailsJson') ?? '{}'),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreTodoCategories(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.todoCategories)
          .insert(
            TodoCategoriesCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              nameAr: _reqString(r, 'nameAr'),
              nameTr: _reqString(r, 'nameTr'),
              customName: Value(_optString(r, 'customName')),
              iconName: Value(_optString(r, 'iconName') ?? 'checklist'),
              colorHex: Value(_optString(r, 'colorHex') ?? '#0F766E'),
              sortOrder: Value(_optInt(r, 'sortOrder') ?? 0),
              isArchived: Value(_optBool(r, 'isArchived') ?? false),
              isSystem: Value(_optBool(r, 'isSystem') ?? false),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreTodoTasks(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.todoTasks)
          .insert(
            TodoTasksCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              title: _reqString(r, 'title'),
              description: Value(_optString(r, 'description')),
              categoryId: Value(_optInt(r, 'categoryId')),
              customCategory: Value(_optString(r, 'customCategory')),
              priority: Value(_optString(r, 'priority') ?? 'medium'),
              status: Value(_optString(r, 'status') ?? 'pending'),
              dueDate: Value(
                r['dueDate'] != null ? _parseDate(r['dueDate']) : null,
              ),
              reminderAt: Value(
                r['reminderAt'] != null ? _parseDate(r['reminderAt']) : null,
              ),
              completedAt: Value(
                r['completedAt'] != null ? _parseDate(r['completedAt']) : null,
              ),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreTodoNotificationSettings(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.todoNotificationSettings)
          .insert(
            TodoNotificationSettingsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              remindersEnabled: Value(_optBool(r, 'remindersEnabled') ?? true),
              upcomingEnabled: Value(_optBool(r, 'upcomingEnabled') ?? true),
              upcomingMinutesBefore: Value(
                _optInt(r, 'upcomingMinutesBefore') ?? 60,
              ),
              overdueEnabled: Value(_optBool(r, 'overdueEnabled') ?? true),
              overdueNotifyHour: Value(_optInt(r, 'overdueNotifyHour') ?? 9),
              overdueNotifyMinute: Value(
                _optInt(r, 'overdueNotifyMinute') ?? 0,
              ),
              customTemplatesJson: Value(
                _optString(r, 'customTemplatesJson') ?? '[]',
              ),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreBudgets(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.budgets)
          .insert(
            BudgetsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              name: _reqString(r, 'name'),
              categoryId: Value(_optInt(r, 'categoryId')),
              accountId: Value(_optInt(r, 'accountId')),
              currency: _reqCurrency(r, 'currency'),
              limitMinor: _reqInt(r, 'limitMinor'),
              warningThresholdPercent: Value(
                _optInt(r, 'warningThresholdPercent') ?? 80,
              ),
              rolloverEnabled: Value(_optBool(r, 'rolloverEnabled') ?? false),
              isActive: Value(_optBool(r, 'isActive') ?? true),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreBudgetPeriods(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.budgetPeriods)
          .insert(
            BudgetPeriodsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              budgetId: _reqInt(r, 'budgetId'),
              year: _reqInt(r, 'year'),
              month: _reqInt(r, 'month'),
              baseLimitMinor: _reqInt(r, 'baseLimitMinor'),
              rolloverMinor: Value(_optInt(r, 'rolloverMinor') ?? 0),
              effectiveLimitMinor: _reqInt(r, 'effectiveLimitMinor'),
              alert80SentAt: Value(
                r['alert80SentAt'] != null
                    ? _parseDate(r['alert80SentAt'])
                    : null,
              ),
              alert100SentAt: Value(
                r['alert100SentAt'] != null
                    ? _parseDate(r['alert100SentAt'])
                    : null,
              ),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreCalendarEvents(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.calendarEvents)
          .insert(
            CalendarEventsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              title: _reqString(r, 'title'),
              description: Value(_optString(r, 'description')),
              eventType: Value(_optString(r, 'eventType') ?? 'personal'),
              startAt: _parseDate(r['startAt']),
              endAt: Value(r['endAt'] != null ? _parseDate(r['endAt']) : null),
              isAllDay: Value(_optBool(r, 'isAllDay') ?? false),
              recurrence: Value(_optString(r, 'recurrence') ?? 'none'),
              anchorDay: Value(_optInt(r, 'anchorDay')),
              reminderMinutesBefore: Value(_optInt(r, 'reminderMinutesBefore')),
              colorHex: Value(_optString(r, 'colorHex') ?? '#0F766E'),
              status: Value(_optString(r, 'status') ?? 'active'),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreSavingsGoals(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.savingsGoals)
          .insert(
            SavingsGoalsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              name: _reqString(r, 'name'),
              targetAmountMinor: _reqInt(r, 'targetAmountMinor'),
              currency: _reqCurrency(r, 'currency'),
              targetDate: Value(
                r['targetDate'] != null ? _parseDate(r['targetDate']) : null,
              ),
              allocationMode: Value(
                _optString(r, 'allocationMode') ?? 'virtual',
              ),
              linkedAccountId: Value(_optInt(r, 'linkedAccountId')),
              status: Value(_optString(r, 'status') ?? 'active'),
              iconName: Value(_optString(r, 'iconName') ?? 'savings'),
              colorHex: Value(_optString(r, 'colorHex') ?? '#059669'),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreSavingsContributions(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.savingsContributions)
          .insert(
            SavingsContributionsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              goalId: _reqInt(r, 'goalId'),
              kind: Value(_optString(r, 'kind') ?? 'deposit'),
              amountMinor: _reqInt(r, 'amountMinor'),
              currency: _reqCurrency(r, 'currency'),
              contributionDate: _parseDate(r['contributionDate']),
              contributionMode: Value(
                _optString(r, 'contributionMode') ?? 'virtual_allocation',
              ),
              transferId: Value(_optInt(r, 'transferId')),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreReceiptAttachments(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.receiptAttachments)
          .insert(
            ReceiptAttachmentsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              transactionId: Value(_optInt(r, 'transactionId')),
              categoryId: Value(_optInt(r, 'categoryId')),
              fileName: _reqString(r, 'fileName'),
              mimeType: _reqString(r, 'mimeType'),
              relativePath: _validateSafeRelativePath(
                _reqString(r, 'relativePath'),
              ),
              thumbnailRelativePath: Value(
                r['thumbnailRelativePath'] != null
                    ? _validateSafeRelativePath(
                        _reqString(r, 'thumbnailRelativePath'),
                      )
                    : null,
              ),
              fileSizeBytes: _reqInt(r, 'fileSizeBytes'),
              sha256: _reqString(r, 'sha256'),
              receiptDate: Value(
                r['receiptDate'] != null ? _parseDate(r['receiptDate']) : null,
              ),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreTransactionAllocations(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.transactionAllocations)
          .insert(
            TransactionAllocationsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              transactionId: _reqInt(r, 'transactionId'),
              categoryId: _reqInt(r, 'categoryId'),
              amountMinor: _reqInt(r, 'amountMinor'),
              currency: _reqCurrency(r, 'currency'),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  Future<void> _restoreMonthlyReviewSnapshots(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.monthlyReviewSnapshots)
          .insert(
            MonthlyReviewSnapshotsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              year: _reqInt(r, 'year'),
              month: _reqInt(r, 'month'),
              payloadJson: _reqString(r, 'payloadJson'),
              dataFingerprint: _reqString(r, 'dataFingerprint'),
              isOutdated: Value(_optBool(r, 'isOutdated') ?? false),
              generatedAt: Value(_parseDate(r['generatedAt'])),
            ),
          );
    }
  }

  Future<Directory> _resolveAttachmentsRoot({Directory? baseDir}) async {
    final base = baseDir ?? await getApplicationDocumentsDirectory();
    return Directory(p.join(base.path, 'receipts'));
  }

  String _validateSafeRelativePath(String rawPath) {
    final normalized = rawPath.replaceAll('\\', '/').trim();
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        normalized.contains('..') ||
        normalized.contains(':') ||
        normalized.codeUnits.any((c) => c < 0x20 || c == 0x7F)) {
      throw BackupException(
        'Unsafe attachment path rejected: "$rawPath".',
        code: 'unsafe_path',
      );
    }
    final segments = normalized.split('/');
    if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw BackupException(
        'Unsafe attachment path rejected: "$rawPath".',
        code: 'unsafe_path',
      );
    }
    return normalized;
  }

  Future<Map<String, Map<String, dynamic>>> _collectAttachments(
    List<Map<String, dynamic>> receiptRows, {
    Directory? baseDir,
  }) async {
    if (receiptRows.isEmpty) return const {};
    Directory root;
    try {
      root = await _resolveAttachmentsRoot(baseDir: baseDir);
    } catch (_) {
      return const {};
    }
    if (!await root.exists()) return const {};

    final result = <String, Map<String, dynamic>>{};
    var totalBytes = 0;
    final canonicalRoot = root.resolveSymbolicLinksSync();

    for (final row in receiptRows) {
      final relPaths = <String>[
        if (row['relativePath'] is String) row['relativePath'] as String,
        if (row['thumbnailRelativePath'] is String)
          row['thumbnailRelativePath'] as String,
      ];
      for (final rawRel in relPaths) {
        final safeRel = _validateSafeRelativePath(rawRel);
        if (result.containsKey(safeRel)) continue;
        final file = File(p.join(root.path, safeRel));
        if (!await file.exists()) continue;
        final canonicalFile = file.resolveSymbolicLinksSync();
        if (!p.isWithin(canonicalRoot, canonicalFile)) continue;
        final bytes = await file.readAsBytes();
        totalBytes += bytes.length;
        if (totalBytes > maxTotalAttachmentsBytes) {
          throw const BackupException(
            'Receipt attachments exceed maximum backup limit (50 MB).',
            code: 'attachments_too_large',
          );
        }
        result[safeRel] = {
          'sha256': crypto.sha256.convert(bytes).toString(),
          'fileSizeBytes': bytes.length,
          'bytesB64': base64Encode(bytes),
        };
      }
    }
    return result;
  }

  Future<void> _restoreAttachments(
    Map<String, Map<String, dynamic>> attachments, {
    Directory? baseDir,
  }) async {
    final root = await _resolveAttachmentsRoot(baseDir: baseDir);
    await root.create(recursive: true);
    final canonicalRoot = root.resolveSymbolicLinksSync();

    for (final entry in attachments.entries) {
      final safeRel = _validateSafeRelativePath(entry.key);
      final target = File(p.join(root.path, safeRel));
      final normalizedTarget = p.normalize(target.absolute.path);
      if (!p.isWithin(canonicalRoot, normalizedTarget)) {
        throw BackupException(
          'Unsafe attachment target rejected: "$safeRel".',
          code: 'unsafe_path',
        );
      }
      await target.parent.create(recursive: true);
      final bytes = base64Decode(_reqString(entry.value, 'bytesB64'));
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(target.path);
    }
  }

  Future<void> _restoreExchangeRates(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.exchangeRates)
          .insert(
            ExchangeRatesCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              baseCurrency: Value(_optString(r, 'baseCurrency') ?? 'USD'),
              quoteCurrency: Value(_optString(r, 'quoteCurrency') ?? 'TRY'),
              rateScaled10000: _reqInt(r, 'rateScaled10000'),
              buyingRateScaled10000: Value(_optInt(r, 'buyingRateScaled10000')),
              sellingRateScaled10000: Value(
                _optInt(r, 'sellingRateScaled10000'),
              ),
              source: Value(_optString(r, 'source') ?? 'tcmb'),
              rateType: Value(
                _optString(r, 'rateType') ?? 'reference_forex_selling',
              ),
              publishedDate: _parseDate(r['publishedDate']),
              fetchedAt: _parseDate(r['fetchedAt']),
              isManualOverride: Value(_optBool(r, 'isManualOverride') ?? false),
              isActive: Value(_optBool(r, 'isActive') ?? true),
              notes: Value(_optString(r, 'notes')),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreDiagnosticSessionLogs(
    List<Map<String, dynamic>> rows,
  ) async {
    for (final r in rows) {
      await _db
          .into(_db.diagnosticSessionLogs)
          .insert(
            DiagnosticSessionLogsCompanion.insert(
              id: Value(_reqInt(r, 'id')),
              sessionId: _reqString(r, 'sessionId'),
              eventType: _reqString(r, 'eventType'),
              clientInfo: Value(_optString(r, 'clientInfo')),
              toolName: Value(_optString(r, 'toolName')),
              scope: Value(_optString(r, 'scope') ?? 'read_only'),
              detailsJson: Value(_optString(r, 'detailsJson') ?? '{}'),
              createdAt: Value(_parseDate(r['createdAt'])),
            ),
          );
    }
  }

  Future<void> _restoreAppSettings(List<Map<String, dynamic>> rows) async {
    for (final r in rows) {
      await _db
          .into(_db.appSettings)
          .insert(
            AppSettingsCompanion.insert(
              key: _reqString(r, 'key'),
              value: _reqString(r, 'value'),
              updatedAt: Value(_parseDate(r['updatedAt'])),
            ),
          );
    }
  }

  // ---------------------------------------------------------------------------
  // Validation & Crypto Helpers
  // ---------------------------------------------------------------------------

  void _validateBusinessAndReferentialIntegrity(
    Map<String, List<Map<String, dynamic>>> data,
  ) {
    final bankIds = <int>{};
    for (final b in data['banks']!) {
      bankIds.add(_reqInt(b, 'id'));
    }

    final accountIds = <int>{};
    for (final a in data['accounts']!) {
      final id = _reqInt(a, 'id');
      final bankId = _reqInt(a, 'bankId');
      if (!bankIds.contains(bankId)) {
        throw BackupException(
          'Account id=$id references missing bankId=$bankId.',
        );
      }
      _reqCurrency(a, 'currency');
      accountIds.add(id);
    }

    final categoryIds = <int>{};
    for (final c in data['categories']!) {
      categoryIds.add(_reqInt(c, 'id'));
      _optCurrency(c, 'budgetCurrency');
    }

    final txIds = <int>{};
    for (final tx in data['transactions']!) {
      final id = _reqInt(tx, 'id');
      final accId = _reqInt(tx, 'accountId');
      if (!accountIds.contains(accId)) {
        throw BackupException(
          'Transaction id=$id references missing accountId=$accId.',
        );
      }
      final catId = _optInt(tx, 'categoryId');
      if (catId != null && !categoryIds.contains(catId)) {
        throw BackupException(
          'Transaction id=$id references missing categoryId=$catId.',
        );
      }
      _reqCurrency(tx, 'currency');
      txIds.add(id);
    }

    final transferIds = <int>{};
    for (final tr in data['transfers']!) {
      final id = _reqInt(tr, 'id');
      final src = _reqInt(tr, 'sourceAccountId');
      final dst = _reqInt(tr, 'destinationAccountId');
      if (!accountIds.contains(src) || !accountIds.contains(dst)) {
        throw BackupException(
          'Transfer id=$id references missing source or destination account.',
        );
      }
      _reqCurrency(tr, 'sourceCurrency');
      _reqCurrency(tr, 'destinationCurrency');
      transferIds.add(id);
    }

    final debtIds = <int>{};
    for (final d in data['debts']!) {
      final id = _reqInt(d, 'id');
      _reqCurrency(d, 'currency');
      final linkedAcc = _optInt(d, 'linkedAccountId');
      if (linkedAcc != null && !accountIds.contains(linkedAcc)) {
        throw BackupException(
          'Debt id=$id references missing linkedAccountId=$linkedAcc.',
        );
      }
      debtIds.add(id);
    }

    final instIds = <int>{};
    for (final i in data['debt_installments']!) {
      final id = _reqInt(i, 'id');
      final debtId = _reqInt(i, 'debtId');
      if (!debtIds.contains(debtId)) {
        throw BackupException(
          'DebtInstallment id=$id references missing debtId=$debtId.',
        );
      }
      instIds.add(id);
    }

    for (final p in data['debt_payments']!) {
      final id = _reqInt(p, 'id');
      final debtId = _reqInt(p, 'debtId');
      if (!debtIds.contains(debtId)) {
        throw BackupException(
          'DebtPayment id=$id references missing debtId=$debtId.',
        );
      }
      _reqCurrency(p, 'currency');
      final instId = _optInt(p, 'installmentId');
      if (instId != null && !instIds.contains(instId)) {
        throw BackupException(
          'DebtPayment id=$id references missing installmentId=$instId.',
        );
      }
      final accId = _optInt(p, 'accountId');
      if (accId != null && !accountIds.contains(accId)) {
        throw BackupException(
          'DebtPayment id=$id references missing accountId=$accId.',
        );
      }
      final txId = _optInt(p, 'cashTransactionId');
      if (txId != null && !txIds.contains(txId)) {
        throw BackupException(
          'DebtPayment id=$id references missing cashTransactionId=$txId.',
        );
      }
    }

    final senderRuleIds = <int>{};
    for (final s in data['monitored_bank_senders']!) {
      final id = _reqInt(s, 'id');
      final bId = _optInt(s, 'bankId');
      if (bId != null && !bankIds.contains(bId)) {
        throw BackupException(
          'MonitoredBankSender id=$id references missing bankId=$bId.',
        );
      }
      final aId = _optInt(s, 'accountId');
      if (aId != null && !accountIds.contains(aId)) {
        throw BackupException(
          'MonitoredBankSender id=$id references missing accountId=$aId.',
        );
      }
      senderRuleIds.add(id);
    }

    for (final s in data['pending_bank_suggestions']!) {
      final id = _reqInt(s, 'id');
      final ruleId = _optInt(s, 'senderRuleId');
      if (ruleId != null && !senderRuleIds.contains(ruleId)) {
        throw BackupException(
          'PendingBankSuggestion id=$id references missing senderRuleId=$ruleId.',
        );
      }
      final bId = _optInt(s, 'bankId');
      if (bId != null && !bankIds.contains(bId)) {
        throw BackupException(
          'PendingBankSuggestion id=$id references missing bankId=$bId.',
        );
      }
      final aId = _optInt(s, 'accountId');
      if (aId != null && !accountIds.contains(aId)) {
        throw BackupException(
          'PendingBankSuggestion id=$id references missing accountId=$aId.',
        );
      }
      final txId = _optInt(s, 'resolvedTransactionId');
      if (txId != null && !txIds.contains(txId)) {
        throw BackupException(
          'PendingBankSuggestion id=$id references missing resolvedTransactionId=$txId.',
        );
      }
      _optCurrency(s, 'currency');
    }

    final recIncomeIds = <int>{};
    for (final r in data['recurring_income_rules'] ?? const []) {
      final id = _reqInt(r, 'id');
      final accId = _reqInt(r, 'accountId');
      if (!accountIds.contains(accId)) {
        throw BackupException(
          'RecurringIncomeRule id=$id references missing accountId=$accId.',
        );
      }
      final catId = _optInt(r, 'categoryId');
      if (catId != null && !categoryIds.contains(catId)) {
        throw BackupException(
          'RecurringIncomeRule id=$id references missing categoryId=$catId.',
        );
      }
      _reqCurrency(r, 'currency');
      recIncomeIds.add(id);
    }

    final recExpenseIds = <int>{};
    for (final r in data['recurring_expense_rules'] ?? const []) {
      final id = _reqInt(r, 'id');
      final accId = _reqInt(r, 'accountId');
      if (!accountIds.contains(accId)) {
        throw BackupException(
          'RecurringExpenseRule id=$id references missing accountId=$accId.',
        );
      }
      final catId = _optInt(r, 'categoryId');
      if (catId != null && !categoryIds.contains(catId)) {
        throw BackupException(
          'RecurringExpenseRule id=$id references missing categoryId=$catId.',
        );
      }
      _reqCurrency(r, 'currency');
      recExpenseIds.add(id);
    }

    for (final o in data['recurring_occurrences'] ?? const []) {
      final id = _reqInt(o, 'id');
      final kind = _reqString(o, 'ruleKind');
      final ruleId = _reqInt(o, 'ruleId');
      if (kind == 'income' && !recIncomeIds.contains(ruleId)) {
        throw BackupException(
          'RecurringOccurrence id=$id references missing income ruleId=$ruleId.',
        );
      } else if (kind == 'expense' && !recExpenseIds.contains(ruleId)) {
        throw BackupException(
          'RecurringOccurrence id=$id references missing expense ruleId=$ruleId.',
        );
      } else if (kind != 'income' && kind != 'expense') {
        throw BackupException(
          'RecurringOccurrence id=$id has invalid ruleKind="$kind".',
        );
      }
      final accId = _reqInt(o, 'accountId');
      if (!accountIds.contains(accId)) {
        throw BackupException(
          'RecurringOccurrence id=$id references missing accountId=$accId.',
        );
      }
      final txId = _optInt(o, 'transactionId');
      if (txId != null && !txIds.contains(txId)) {
        throw BackupException(
          'RecurringOccurrence id=$id references missing transactionId=$txId.',
        );
      }
      _reqCurrency(o, 'currency');
    }

    final subIds = <int>{};
    for (final s in data['subscriptions'] ?? const []) {
      final id = _reqInt(s, 'id');
      final accId = _optInt(s, 'accountId');
      if (accId != null && !accountIds.contains(accId)) {
        throw BackupException(
          'Subscription id=$id references missing accountId=$accId.',
        );
      }
      final catId = _optInt(s, 'categoryId');
      if (catId != null && !categoryIds.contains(catId)) {
        throw BackupException(
          'Subscription id=$id references missing categoryId=$catId.',
        );
      }
      _reqCurrency(s, 'currency');
      subIds.add(id);
    }

    for (final p in data['subscription_billing_periods'] ?? const []) {
      final id = _reqInt(p, 'id');
      final subId = _reqInt(p, 'subscriptionId');
      if (!subIds.contains(subId)) {
        throw BackupException(
          'SubscriptionBillingPeriod id=$id references missing subscriptionId=$subId.',
        );
      }
      final txId = _optInt(p, 'transactionId');
      if (txId != null && !txIds.contains(txId)) {
        throw BackupException(
          'SubscriptionBillingPeriod id=$id references missing transactionId=$txId.',
        );
      }
      _reqCurrency(p, 'currency');
    }

    final batchIds = <int>{};
    for (final b in data['statement_import_batches'] ?? const []) {
      batchIds.add(_reqInt(b, 'id'));
    }

    final fileIds = <int>{};
    for (final f in data['statement_import_files'] ?? const []) {
      final id = _reqInt(f, 'id');
      final batchId = _reqInt(f, 'batchId');
      if (!batchIds.contains(batchId)) {
        throw BackupException(
          'StatementImportFile id=$id references missing batchId=$batchId.',
        );
      }
      final bankId = _optInt(f, 'selectedBankId');
      if (bankId != null && !bankIds.contains(bankId)) {
        throw BackupException(
          'StatementImportFile id=$id references missing selectedBankId=$bankId.',
        );
      }
      final accId = _optInt(f, 'selectedAccountId');
      if (accId != null && !accountIds.contains(accId)) {
        throw BackupException(
          'StatementImportFile id=$id references missing selectedAccountId=$accId.',
        );
      }
      _optCurrency(f, 'selectedCurrency');
      _optCurrency(f, 'detectedCurrency');
      fileIds.add(id);
    }

    final rowIds = <int>{};
    for (final r in data['statement_import_rows'] ?? const []) {
      final id = _reqInt(r, 'id');
      final fileId = _reqInt(r, 'fileId');
      if (!fileIds.contains(fileId)) {
        throw BackupException(
          'StatementImportRow id=$id references missing fileId=$fileId.',
        );
      }
      final catId = _optInt(r, 'categoryId');
      if (catId != null && !categoryIds.contains(catId)) {
        throw BackupException(
          'StatementImportRow id=$id references missing categoryId=$catId.',
        );
      }
      final dupTxId = _optInt(r, 'duplicateExistingTxId');
      if (dupTxId != null && !txIds.contains(dupTxId)) {
        throw BackupException(
          'StatementImportRow id=$id references missing duplicateExistingTxId=$dupTxId.',
        );
      }
      final dstAccId = _optInt(r, 'transferDestinationAccountId');
      if (dstAccId != null && !accountIds.contains(dstAccId)) {
        throw BackupException(
          'StatementImportRow id=$id references missing transferDestinationAccountId=$dstAccId.',
        );
      }
      final committedTxId = _optInt(r, 'committedTransactionId');
      if (committedTxId != null && !txIds.contains(committedTxId)) {
        throw BackupException(
          'StatementImportRow id=$id references missing committedTransactionId=$committedTxId.',
        );
      }
      final committedTrId = _optInt(r, 'committedTransferId');
      if (committedTrId != null && !transferIds.contains(committedTrId)) {
        throw BackupException(
          'StatementImportRow id=$id references missing committedTransferId=$committedTrId.',
        );
      }
      _optCurrency(r, 'currency');
      rowIds.add(id);
    }

    for (final rec in data['statement_reconciliation_results'] ?? const []) {
      final id = _reqInt(rec, 'id');
      final fileId = _reqInt(rec, 'fileId');
      if (!fileIds.contains(fileId)) {
        throw BackupException(
          'StatementReconciliationResult id=$id references missing fileId=$fileId.',
        );
      }
    }

    for (final log in data['statement_import_audit_logs'] ?? const []) {
      final id = _reqInt(log, 'id');
      final batchId = _reqInt(log, 'batchId');
      if (!batchIds.contains(batchId)) {
        throw BackupException(
          'StatementImportAuditLog id=$id references missing batchId=$batchId.',
        );
      }
      final fileId = _optInt(log, 'fileId');
      if (fileId != null && !fileIds.contains(fileId)) {
        throw BackupException(
          'StatementImportAuditLog id=$id references missing fileId=$fileId.',
        );
      }
      final rowId = _optInt(log, 'rowId');
      if (rowId != null && !rowIds.contains(rowId)) {
        throw BackupException(
          'StatementImportAuditLog id=$id references missing rowId=$rowId.',
        );
      }
    }

    // Schema v4 — Todo module (isolated from all financial tables).
    final todoCategoryIds = <int>{};
    for (final c in data['todo_categories'] ?? const []) {
      final id = _reqInt(c, 'id');
      final nameAr = _reqString(c, 'nameAr').trim();
      final nameTr = _reqString(c, 'nameTr').trim();
      if (nameAr.isEmpty || nameTr.isEmpty) {
        throw BackupException(
          'TodoCategory id=$id has empty nameAr or nameTr.',
        );
      }
      todoCategoryIds.add(id);
    }

    for (final t in data['todo_tasks'] ?? const []) {
      final id = _reqInt(t, 'id');
      final title = _reqString(t, 'title').trim();
      if (title.isEmpty) {
        throw BackupException('TodoTask id=$id has empty title.');
      }
      final priority = _optString(t, 'priority') ?? 'medium';
      if (!_validTodoPriorities.contains(priority)) {
        throw BackupException(
          'TodoTask id=$id has invalid priority "$priority".',
        );
      }
      final status = _optString(t, 'status') ?? 'pending';
      if (!_validTodoStatuses.contains(status)) {
        throw BackupException('TodoTask id=$id has invalid status "$status".');
      }
      final categoryId = _optInt(t, 'categoryId');
      if (categoryId != null && !todoCategoryIds.contains(categoryId)) {
        throw BackupException(
          'TodoTask id=$id references missing categoryId=$categoryId.',
        );
      }
    }

    for (final s in data['todo_notification_settings'] ?? const []) {
      final id = _reqInt(s, 'id');
      final upcomingMinutes = _optInt(s, 'upcomingMinutesBefore');
      if (upcomingMinutes != null && upcomingMinutes < 0) {
        throw BackupException(
          'TodoNotificationSettings id=$id has negative upcomingMinutesBefore.',
        );
      }
      final overdueHour = _optInt(s, 'overdueNotifyHour');
      if (overdueHour != null && (overdueHour < 0 || overdueHour > 23)) {
        throw BackupException(
          'TodoNotificationSettings id=$id has invalid overdueNotifyHour=$overdueHour.',
        );
      }
      final overdueMinute = _optInt(s, 'overdueNotifyMinute');
      if (overdueMinute != null && (overdueMinute < 0 || overdueMinute > 59)) {
        throw BackupException(
          'TodoNotificationSettings id=$id has invalid overdueNotifyMinute=$overdueMinute.',
        );
      }
    }

    // Schema v5 — Budgets, Calendar, Savings, Receipts, Splits, Monthly Review.
    final budgetIds = <int>{};
    for (final b in data['budgets'] ?? const []) {
      final id = _reqInt(b, 'id');
      _reqCurrency(b, 'currency');
      final limit = _reqInt(b, 'limitMinor');
      if (limit <= 0) {
        throw BackupException('Budget id=$id has non-positive limitMinor.');
      }
      final catId = _optInt(b, 'categoryId');
      if (catId != null && !categoryIds.contains(catId)) {
        throw BackupException(
          'Budget id=$id references missing categoryId=$catId.',
        );
      }
      final accId = _optInt(b, 'accountId');
      if (accId != null && !accountIds.contains(accId)) {
        throw BackupException(
          'Budget id=$id references missing accountId=$accId.',
        );
      }
      budgetIds.add(id);
    }

    for (final bp in data['budget_periods'] ?? const []) {
      final id = _reqInt(bp, 'id');
      final budgetId = _reqInt(bp, 'budgetId');
      if (!budgetIds.contains(budgetId)) {
        throw BackupException(
          'BudgetPeriod id=$id references missing budgetId=$budgetId.',
        );
      }
      final month = _reqInt(bp, 'month');
      if (month < 1 || month > 12) {
        throw BackupException('BudgetPeriod id=$id has invalid month=$month.');
      }
    }

    for (final e in data['calendar_events'] ?? const []) {
      final id = _reqInt(e, 'id');
      final eventType = _optString(e, 'eventType') ?? 'personal';
      if (!_validCalendarEventTypes.contains(eventType)) {
        throw BackupException(
          'CalendarEvent id=$id has invalid eventType "$eventType".',
        );
      }
      final recurrence = _optString(e, 'recurrence') ?? 'none';
      if (!_validCalendarRecurrences.contains(recurrence)) {
        throw BackupException(
          'CalendarEvent id=$id has invalid recurrence "$recurrence".',
        );
      }
      final status = _optString(e, 'status') ?? 'active';
      if (!_validCalendarStatuses.contains(status)) {
        throw BackupException(
          'CalendarEvent id=$id has invalid status "$status".',
        );
      }
    }

    final savingsGoalIds = <int>{};
    for (final g in data['savings_goals'] ?? const []) {
      final id = _reqInt(g, 'id');
      _reqCurrency(g, 'currency');
      final target = _reqInt(g, 'targetAmountMinor');
      if (target <= 0) {
        throw BackupException(
          'SavingsGoal id=$id has non-positive targetAmountMinor.',
        );
      }
      final mode = _optString(g, 'allocationMode') ?? 'virtual';
      if (!_validSavingsModes.contains(mode)) {
        throw BackupException(
          'SavingsGoal id=$id has invalid allocationMode "$mode".',
        );
      }
      final status = _optString(g, 'status') ?? 'active';
      if (!_validSavingsStatuses.contains(status)) {
        throw BackupException(
          'SavingsGoal id=$id has invalid status "$status".',
        );
      }
      final linkedAccId = _optInt(g, 'linkedAccountId');
      if (linkedAccId != null && !accountIds.contains(linkedAccId)) {
        throw BackupException(
          'SavingsGoal id=$id references missing linkedAccountId=$linkedAccId.',
        );
      }
      savingsGoalIds.add(id);
    }

    for (final sc in data['savings_contributions'] ?? const []) {
      final id = _reqInt(sc, 'id');
      final goalId = _reqInt(sc, 'goalId');
      if (!savingsGoalIds.contains(goalId)) {
        throw BackupException(
          'SavingsContribution id=$id references missing goalId=$goalId.',
        );
      }
      _reqCurrency(sc, 'currency');
      final kind = _optString(sc, 'kind') ?? 'deposit';
      if (!_validContributionKinds.contains(kind)) {
        throw BackupException(
          'SavingsContribution id=$id has invalid kind "$kind".',
        );
      }
      final mode = _optString(sc, 'contributionMode') ?? 'virtual_allocation';
      if (!_validContributionModes.contains(mode)) {
        throw BackupException(
          'SavingsContribution id=$id has invalid contributionMode "$mode".',
        );
      }
      final transferId = _optInt(sc, 'transferId');
      if (transferId != null && !transferIds.contains(transferId)) {
        throw BackupException(
          'SavingsContribution id=$id references missing transferId=$transferId.',
        );
      }
    }

    for (final ra in data['receipt_attachments'] ?? const []) {
      final id = _reqInt(ra, 'id');
      final txId = _optInt(ra, 'transactionId');
      if (txId != null && !txIds.contains(txId)) {
        throw BackupException(
          'ReceiptAttachment id=$id references missing transactionId=$txId.',
        );
      }
      final catId = _optInt(ra, 'categoryId');
      if (catId != null && !categoryIds.contains(catId)) {
        throw BackupException(
          'ReceiptAttachment id=$id references missing categoryId=$catId.',
        );
      }
      _validateSafeRelativePath(_reqString(ra, 'relativePath'));
      final thumbPath = _optString(ra, 'thumbnailRelativePath');
      if (thumbPath != null) _validateSafeRelativePath(thumbPath);
    }

    final txLookup = {
      for (final t in data['transactions']!) _reqInt(t, 'id'): t,
    };
    final allocSumByTx = <int, int>{};
    for (final ta in data['transaction_allocations'] ?? const []) {
      final id = _reqInt(ta, 'id');
      final txId = _reqInt(ta, 'transactionId');
      if (!txLookup.containsKey(txId)) {
        throw BackupException(
          'TransactionAllocation id=$id references missing transactionId=$txId.',
        );
      }
      final catId = _reqInt(ta, 'categoryId');
      if (!categoryIds.contains(catId)) {
        throw BackupException(
          'TransactionAllocation id=$id references missing categoryId=$catId.',
        );
      }
      final curr = _reqCurrency(ta, 'currency');
      final parentTx = txLookup[txId]!;
      if (curr != parentTx['currency']) {
        throw BackupException(
          'TransactionAllocation id=$id currency mismatch with transaction $txId.',
        );
      }
      final amt = _reqInt(ta, 'amountMinor');
      if (amt <= 0) {
        throw BackupException(
          'TransactionAllocation id=$id has non-positive amountMinor.',
        );
      }
      allocSumByTx.update(txId, (v) => v + amt, ifAbsent: () => amt);
    }
    for (final entry in allocSumByTx.entries) {
      final parentAmt = _reqInt(txLookup[entry.key]!, 'amountMinor');
      if (entry.value != parentAmt) {
        throw BackupException(
          'TransactionAllocation sum (${entry.value}) does not equal parent transaction ${entry.key} amount ($parentAmt).',
        );
      }
    }

    for (final snap in data['monthly_review_snapshots'] ?? const []) {
      final id = _reqInt(snap, 'id');
      final month = _reqInt(snap, 'month');
      if (month < 1 || month > 12) {
        throw BackupException(
          'MonthlyReviewSnapshot id=$id has invalid month=$month.',
        );
      }
    }

    for (final rate in data['exchange_rates'] ?? const []) {
      final id = _reqInt(rate, 'id');
      final scaled = _reqInt(rate, 'rateScaled10000');
      if (scaled <= 0) {
        throw BackupException(
          'ExchangeRate id=$id has non-positive rateScaled10000=$scaled.',
        );
      }
    }
  }

  String _computeChecksum(Map<String, List<Map<String, dynamic>>> data) {
    final canonical = _canonicalize(data);
    final encoded = utf8.encode(jsonEncode(canonical));
    return crypto.sha256.convert(encoded).toString();
  }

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

  Future<SecretKey> _deriveKey(
    String password,
    List<int> salt,
    int iterations,
  ) {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    return pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
  }

  List<int> _randomBytes(int length) {
    final rng = Random.secure();
    return List<int>.generate(length, (_) => rng.nextInt(256));
  }

  int _reqInt(Map<String, dynamic> row, String key) {
    final val = row[key];
    if (val is int) return val;
    if (val is num) return val.toInt();
    throw BackupException('Missing or invalid integer field "$key".');
  }

  int? _optInt(Map<String, dynamic> row, String key) {
    final val = row[key];
    if (val == null) return null;
    if (val is int) return val;
    if (val is num) return val.toInt();
    throw BackupException('Invalid integer field "$key".');
  }

  double? _optDouble(Map<String, dynamic> row, String key) {
    final val = row[key];
    if (val == null) return null;
    if (val is num) return val.toDouble();
    throw BackupException('Invalid numeric field "$key".');
  }

  String _reqString(Map<String, dynamic> row, String key) {
    final val = row[key];
    if (val is String) return val;
    throw BackupException('Missing or invalid string field "$key".');
  }

  String? _optString(Map<String, dynamic> row, String key) {
    final val = row[key];
    if (val == null) return null;
    if (val is String) return val;
    throw BackupException('Invalid string field "$key".');
  }

  bool? _optBool(Map<String, dynamic> row, String key) {
    final val = row[key];
    if (val == null) return null;
    if (val is bool) return val;
    throw BackupException('Invalid boolean field "$key".');
  }

  String _reqCurrency(Map<String, dynamic> row, String key) {
    final code = _reqString(row, key);
    if (code != CurrencyCode.tryCurrency.code &&
        code != CurrencyCode.usd.code) {
      throw BackupException('Unsupported currency code "$code" in "$key".');
    }
    return code;
  }

  String? _optCurrency(Map<String, dynamic> row, String key) {
    final code = _optString(row, key);
    if (code == null) return null;
    if (code != CurrencyCode.tryCurrency.code &&
        code != CurrencyCode.usd.code) {
      throw BackupException('Unsupported currency code "$code" in "$key".');
    }
    return code;
  }

  DateTime _parseDate(dynamic value) {
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed;
    }
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(value);
    }
    throw BackupException('Invalid date value: $value');
  }
}
