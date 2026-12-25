import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../../core/statements/abstract_statement_parser.dart';
import '../../core/statements/statement_models.dart';
import '../../core/statements/statement_parser_registry.dart';
import '../../data/database/app_database.dart';
import '../../data/repositories/bank_account_repository.dart';
import '../../data/repositories/recurring_repository.dart';
import '../../data/repositories/subscription_repository.dart';
import 'recurring_pattern_detector.dart';
import 'statement_classifier.dart';
import 'statement_duplicate_detector.dart';
import 'statement_reconciler.dart';
import 'statement_transfer_matcher.dart';

/// Complete staged detail for a single imported statement file/section.
class StatementImportFileDetail {
  const StatementImportFileDetail({
    required this.file,
    required this.rows,
    this.reconciliation,
    this.bank,
    this.account,
  });

  final StatementImportFile file;
  final List<StatementImportRow> rows;
  final StatementReconciliationResult? reconciliation;
  final Bank? bank;
  final Account? account;

  List<String> get rawHeaders {
    try {
      final decoded = jsonDecode(file.rawHeadersJson);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).toList();
      }
    } catch (_) {}
    return const [];
  }

  List<String> get unsupportedFields {
    try {
      final decoded = jsonDecode(file.unsupportedFieldsJson);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).toList();
      }
    } catch (_) {}
    return const [];
  }

  ColumnMappingConfig? get columnMapping {
    final raw = file.columnMappingJson;
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return ColumnMappingConfig.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }
}

/// Complete detail view for a staged statement import batch.
class StatementImportBatchDetail {
  const StatementImportBatchDetail({
    required this.batch,
    required this.files,
    required this.auditLogs,
    required this.preview,
    required this.matchedTransferPairs,
  });

  final StatementImportBatche batch;
  final List<StatementImportFileDetail> files;
  final List<StatementImportAuditLog> auditLogs;
  final ImportPreviewSummary preview;
  final List<TransferMatchPair> matchedTransferPairs;
}

/// An unmatched internal-transfer row awaiting user linking.
class UnmatchedTransferCandidate {
  const UnmatchedTransferCandidate({
    required this.row,
    required this.file,
    this.batchStatus = 'staging',
    this.sourceAccount,
    this.sourceBank,
  });

  final StatementImportRow row;
  final StatementImportFile file;
  final String batchStatus;
  final Account? sourceAccount;
  final Bank? sourceBank;
}

/// Orchestrates isolated multi-bank statement staging, validation,
/// classification, duplicate detection, cross-account internal transfer
/// matching, balance reconciliation, recurring pattern suggestions, and
/// single-transaction atomic commit.
class StatementImportService {
  StatementImportService(
    this._db, {
    StatementParserRegistry? parserRegistry,
    StatementClassifier? classifier,
    StatementDuplicateDetector? duplicateDetector,
    StatementTransferMatcher? transferMatcher,
    StatementReconciler? reconciler,
    RecurringPatternDetector? recurringDetector,
  }) : _parserRegistry = parserRegistry ?? StatementParserRegistry(),
       _classifier = classifier ?? const StatementClassifier(),
       _duplicateDetector =
           duplicateDetector ?? const StatementDuplicateDetector(),
       _transferMatcher = transferMatcher ?? const StatementTransferMatcher(),
       _reconciler = reconciler ?? const StatementReconciler(),
       _recurringDetector =
           recurringDetector ?? const RecurringPatternDetector(),
       _bankAccountRepo = BankAccountRepository(_db),
       _recurringRepo = RecurringRepository(_db),
       _subscriptionRepo = SubscriptionRepository(_db);

  final AppDatabase _db;
  final StatementParserRegistry _parserRegistry;
  final StatementClassifier _classifier;
  final StatementDuplicateDetector _duplicateDetector;
  final StatementTransferMatcher _transferMatcher;
  final StatementReconciler _reconciler;
  final RecurringPatternDetector _recurringDetector;
  final BankAccountRepository _bankAccountRepo;
  final RecurringRepository _recurringRepo;
  final SubscriptionRepository _subscriptionRepo;

  // ---------------------------------------------------------------------------
  // Account Identity & Currency Validation
  // ---------------------------------------------------------------------------

  /// Validates a statement's detected account identifier and currency against
  /// the user's EXACT selected account.
  ///
  /// Returns one of: `'verified'`, `'user_confirmed_unverified'`, `'conflict'`.
  String validateAccountIdentity({
    required Account selectedAccount,
    required Bank selectedBank,
    String? detectedAccountIdentifier,
    CurrencyCode? detectedCurrency,
    List<Account> sameBankAccounts = const [],
  }) {
    // 1. Strict currency check — mismatch ALWAYS conflicts and blocks commit.
    if (detectedCurrency != null &&
        detectedCurrency.code != selectedAccount.currency) {
      return 'conflict';
    }

    // 2. If statement contains no account identifier, user must confirm manually.
    final detectedTail = StatementClassifier.normalizeTail(
      detectedAccountIdentifier,
    );
    if (detectedTail == null) {
      return 'user_confirmed_unverified';
    }

    // 3. Gather candidate identifiers from the selected account.
    final selectedTails = _accountCandidateTails(selectedAccount);
    if (selectedTails.isNotEmpty) {
      for (final tail in selectedTails) {
        if (_tailsMatch(detectedTail, tail)) {
          return 'verified';
        }
      }
      // Statement identifier contradicts the selected account's known digits.
      return 'conflict';
    }

    // 4. Selected account has no identifier/digits stored.
    // Check if the statement identifier matches a DIFFERENT account in the same bank.
    for (final other in sameBankAccounts) {
      if (other.id == selectedAccount.id) continue;
      if (other.bankId != selectedBank.id) continue;
      final otherTails = _accountCandidateTails(other);
      for (final tail in otherTails) {
        if (_tailsMatch(detectedTail, tail)) {
          return 'conflict';
        }
      }
    }

    return 'user_confirmed_unverified';
  }

  List<String> _accountCandidateTails(Account account) {
    final candidates = <String>[];
    for (final raw in [
      account.maskedAccountNumber,
      account.accountIdentifier,
      account.name,
    ]) {
      final tail = StatementClassifier.normalizeTail(raw);
      if (tail != null) {
        candidates.add(tail);
      }
    }
    return candidates;
  }

  bool _tailsMatch(String a, String b) {
    if (a == b) return true;
    final minLen = a.length < b.length ? a.length : b.length;
    if (minLen < 4) return false;
    final compareLen = minLen >= 6 ? 6 : 4;
    final suffixA = a.substring(a.length - compareLen);
    final suffixB = b.substring(b.length - compareLen);
    return suffixA == suffixB;
  }

  // ---------------------------------------------------------------------------
  // Batch Creation & File Staging (Isolated — ZERO writes to live tables)
  // ---------------------------------------------------------------------------

  Future<int> createBatch({String? notes}) async {
    final now = DateTime.now();
    final batchId = await _db
        .into(_db.statementImportBatches)
        .insert(
          StatementImportBatchesCompanion.insert(
            status: const Value('staging'),
            notes: Value(
              notes != null && notes.trim().isNotEmpty ? notes.trim() : null,
            ),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
    await _logAudit(
      batchId: batchId,
      eventType: 'batch_created',
      details: {'notes': notes},
    );
    return batchId;
  }

  /// Maximum permitted raw statement file size (20 MB) before parsing.
  static const int maxStatementFileBytes = 20 * 1024 * 1024;

  /// Parses and stages raw statement bytes into isolated staging tables.
  ///
  /// Creates ONE `StatementImportFiles` row per [ParsedStatementSection] so
  /// multi-account documents can be mapped independently. Never mutates any
  /// live financial table.
  Future<List<int>> stageFileBytes({
    required int batchId,
    required String fileName,
    required Uint8List bytes,
    int? bankId,
    int? accountId,
    ColumnMappingConfig? columnMapping,
  }) async {
    if (bytes.length > maxStatementFileBytes) {
      throw const ValidationException(
        'Statement file exceeds the 20 MB maximum allowed size.',
        code: 'statement_file_too_large',
      );
    }

    final batch = await _getBatchOrThrow(batchId);
    if (batch.status == 'committed') {
      throw const ValidationException(
        'Cannot add files to an already committed import batch.',
      );
    }

    Bank? selectedBank;
    Account? selectedAccount;
    List<Account> sameBankAccounts = const [];
    if (bankId != null || accountId != null) {
      if (bankId == null || accountId == null) {
        throw const ValidationException(
          'Both bankId and accountId must be provided together.',
        );
      }
      selectedBank = await _bankAccountRepo.getBankById(bankId);
      if (selectedBank == null) {
        throw ValidationException('Bank not found (id=$bankId).');
      }
      selectedAccount = await _bankAccountRepo.getAccountById(accountId);
      if (selectedAccount == null) {
        throw ValidationException('Account not found (id=$accountId).');
      }
      if (selectedAccount.bankId != bankId) {
        throw const ValidationException(
          'Selected account does not belong to the selected bank.',
        );
      }
      sameBankAccounts = await _bankAccountRepo.getAccounts(bankId: bankId);
    }

    final sha256 = crypto.sha256.convert(bytes).toString();
    final parsed = _parserRegistry.parseFile(
      fileName: fileName,
      bytes: bytes,
      bankNameHint: selectedBank?.name,
      columnMapping: columnMapping,
    );

    final ownAccountHints = await _buildOwnAccountHints();
    final now = DateTime.now();
    final createdFileIds = <int>[];

    await _db.transaction(() async {
      if (parsed.sections.isEmpty) {
        final fileId = await _db
            .into(_db.statementImportFiles)
            .insert(
              StatementImportFilesCompanion.insert(
                batchId: batchId,
                fileName: fileName,
                fileFormat: parsed.fileFormat,
                fileSha256: sha256,
                selectedBankId: Value(bankId),
                selectedAccountId: Value(accountId),
                selectedCurrency: Value(selectedAccount?.currency),
                parserName: parsed.parserName,
                parserConfidence: Value(parsed.confidence),
                unsupportedFieldsJson: Value(
                  jsonEncode(parsed.unsupportedFields),
                ),
                accountIdentityStatus: Value(
                  selectedAccount != null
                      ? 'user_confirmed_unverified'
                      : 'unmapped',
                ),
                columnMappingJson: Value(columnMapping?.toJsonString()),
                status: const Value('pending_mapping'),
                createdAt: Value(now),
                updatedAt: Value(now),
              ),
            );
        createdFileIds.add(fileId);
        await _logAudit(
          batchId: batchId,
          fileId: fileId,
          eventType: 'file_staged',
          details: {
            'fileName': fileName,
            'fileFormat': parsed.fileFormat,
            'parserName': parsed.parserName,
            'rowCount': 0,
            'warnings': parsed.warnings,
          },
        );
      } else {
        for (final section in parsed.sections) {
          String identityStatus = 'unmapped';
          if (selectedAccount != null && selectedBank != null) {
            identityStatus = validateAccountIdentity(
              selectedAccount: selectedAccount,
              selectedBank: selectedBank,
              detectedAccountIdentifier: section.detectedAccountIdentifier,
              detectedCurrency: section.detectedCurrency,
              sameBankAccounts: sameBankAccounts,
            );
          }

          final fileStatus = selectedAccount == null
              ? 'pending_mapping'
              : (identityStatus == 'conflict'
                    ? 'blocked_conflict'
                    : 'analyzed');

          final effectiveMapping = section.columnMapping ?? columnMapping;

          final fileId = await _db
              .into(_db.statementImportFiles)
              .insert(
                StatementImportFilesCompanion.insert(
                  batchId: batchId,
                  fileName: fileName,
                  fileFormat: parsed.fileFormat,
                  fileSha256: sha256,
                  selectedBankId: Value(bankId),
                  selectedAccountId: Value(accountId),
                  selectedCurrency: Value(selectedAccount?.currency),
                  parserName: parsed.parserName,
                  parserConfidence: Value(parsed.confidence),
                  unsupportedFieldsJson: Value(
                    jsonEncode(parsed.unsupportedFields),
                  ),
                  detectedAccountIdentifier: Value(
                    section.detectedAccountIdentifier,
                  ),
                  accountIdentityStatus: Value(identityStatus),
                  detectedCurrency: Value(section.detectedCurrency?.code),
                  periodStart: Value(section.periodStart),
                  periodEnd: Value(section.periodEnd),
                  reportedOpeningBalanceMinor: Value(
                    section.reportedOpeningBalanceMinor,
                  ),
                  reportedClosingBalanceMinor: Value(
                    section.reportedClosingBalanceMinor,
                  ),
                  openingBalanceProvenance: Value(
                    section.openingBalanceProvenance,
                  ),
                  inferredOpeningBalanceDate: Value(
                    section.inferredOpeningBalanceDate,
                  ),
                  chainMismatchCount: Value(section.chainMismatchCount),
                  rawHeadersJson: Value(jsonEncode(section.headers)),
                  columnMappingJson: Value(effectiveMapping?.toJsonString()),
                  sectionLabel: Value(section.sectionLabel),
                  status: Value(fileStatus),
                  createdAt: Value(now),
                  updatedAt: Value(now),
                ),
              );

          final canResolveCurrency =
              selectedAccount != null && identityStatus != 'conflict';

          for (final row in section.rows) {
            final cleaned = canResolveCurrency && row.currency == null
                ? _clearMissingCurrencyReason(
                    isUncertain: row.isUncertain,
                    reason: row.uncertaintyReason,
                  )
                : (isUncertain: row.isUncertain, reason: row.uncertaintyReason);

            final cls = _classifier.classify(
              transactionDate: row.transactionDate,
              creditMinor: row.creditMinor,
              debitMinor: row.debitMinor,
              description: row.rawDescription,
              counterparty: row.counterparty,
              parserUncertain: cleaned.isUncertain,
              parserUncertaintyReason: cleaned.reason,
              ownAccountHints: ownAccountHints,
            );

            final effectiveCurrency =
                row.currency?.code ??
                section.detectedCurrency?.code ??
                selectedAccount?.currency;

            await _db
                .into(_db.statementImportRows)
                .insert(
                  StatementImportRowsCompanion.insert(
                    fileId: fileId,
                    rowIndex: row.rowIndex,
                    transactionDate: Value(row.transactionDate),
                    postingDate: Value(row.postingDate),
                    rawDescription: Value(row.rawDescription),
                    normalizedDescription: Value(row.normalizedDescription),
                    referenceId: Value(row.referenceId),
                    counterparty: Value(row.counterparty),
                    creditMinor: Value(row.creditMinor),
                    debitMinor: Value(row.debitMinor),
                    currency: Value(effectiveCurrency),
                    runningBalanceMinor: Value(row.runningBalanceMinor),
                    rawRowJson: Value(row.rawRowJson),
                    suggestedClassification: Value(
                      cls.classification.wireValue,
                    ),
                    isReversalOrCancelled: Value(cls.isReversalOrCancelled),
                    isUncertain: Value(cls.isUncertain),
                    uncertaintyReason: Value(cls.uncertaintyReason),
                    approvalStatus: const Value('pending'),
                    createdAt: Value(now),
                  ),
                );
          }

          createdFileIds.add(fileId);
          await _logAudit(
            batchId: batchId,
            fileId: fileId,
            eventType: 'file_staged',
            details: {
              'fileName': fileName,
              'sectionLabel': section.sectionLabel,
              'fileFormat': parsed.fileFormat,
              'parserName': parsed.parserName,
              'parserConfidence': parsed.confidence,
              'rowCount': section.rows.length,
              'accountIdentityStatus': identityStatus,
              'warnings': [...parsed.warnings, ...section.warnings],
            },
          );
        }
      }

      await _refreshBatchCounts(batchId);
    });

    if (selectedAccount != null) {
      await reanalyzeBatch(batchId);
    }

    return createdFileIds;
  }

  /// Explicitly maps a staged file/section to a specific Bank and Account,
  /// validates account identity & currency, reclassifies rows, and runs full
  /// batch analysis (duplicates, internal transfers, reconciliation).
  Future<void> assignFileBankAndAccount({
    required int fileId,
    required int bankId,
    required int accountId,
  }) async {
    final file = await _getFileOrThrow(fileId);
    final batch = await _getBatchOrThrow(file.batchId);
    if (batch.status == 'committed') {
      throw const ValidationException(
        'Cannot modify account mapping for a committed batch.',
      );
    }

    final bank = await _bankAccountRepo.getBankById(bankId);
    if (bank == null) {
      throw ValidationException('Bank not found (id=$bankId).');
    }
    final account = await _bankAccountRepo.getAccountById(accountId);
    if (account == null) {
      throw ValidationException('Account not found (id=$accountId).');
    }
    if (account.bankId != bankId) {
      throw const ValidationException(
        'Selected account does not belong to the selected bank.',
      );
    }

    final sameBankAccounts = await _bankAccountRepo.getAccounts(bankId: bankId);
    final detectedCurrency = CurrencyCode.tryParse(file.detectedCurrency);
    final identityStatus = validateAccountIdentity(
      selectedAccount: account,
      selectedBank: bank,
      detectedAccountIdentifier: file.detectedAccountIdentifier,
      detectedCurrency: detectedCurrency,
      sameBankAccounts: sameBankAccounts,
    );

    final newStatus = identityStatus == 'conflict'
        ? 'blocked_conflict'
        : 'analyzed';
    final ownAccountHints = await _buildOwnAccountHints();

    await _db.transaction(() async {
      await (_db.update(
        _db.statementImportFiles,
      )..where((f) => f.id.equals(fileId))).write(
        StatementImportFilesCompanion(
          selectedBankId: Value(bankId),
          selectedAccountId: Value(accountId),
          selectedCurrency: Value(account.currency),
          accountIdentityStatus: Value(identityStatus),
          status: Value(newStatus),
          updatedAt: Value(DateTime.now()),
        ),
      );

      final rows = await (_db.select(
        _db.statementImportRows,
      )..where((r) => r.fileId.equals(fileId))).get();
      final canResolveCurrency = identityStatus != 'conflict';
      for (final row in rows) {
        final effectiveRowCurrency = row.currency ?? account.currency;
        final cleaned =
            canResolveCurrency &&
                (row.currency == null || row.currency == account.currency)
            ? _clearMissingCurrencyReason(
                isUncertain: row.isUncertain,
                reason: row.uncertaintyReason,
              )
            : (isUncertain: row.isUncertain, reason: row.uncertaintyReason);

        final cls = _classifier.classify(
          transactionDate: row.transactionDate,
          creditMinor: row.creditMinor,
          debitMinor: row.debitMinor,
          description: row.rawDescription,
          counterparty: row.counterparty,
          parserUncertain: cleaned.isUncertain,
          parserUncertaintyReason: cleaned.reason,
          ownAccountHints: ownAccountHints,
        );

        await (_db.update(
          _db.statementImportRows,
        )..where((r) => r.id.equals(row.id))).write(
          StatementImportRowsCompanion(
            currency: row.currency == null
                ? Value(effectiveRowCurrency)
                : const Value.absent(),
            suggestedClassification: Value(cls.classification.wireValue),
            isReversalOrCancelled: Value(cls.isReversalOrCancelled),
            isUncertain: Value(cls.isUncertain),
            uncertaintyReason: Value(cls.uncertaintyReason),
          ),
        );
      }

      await _logAudit(
        batchId: file.batchId,
        fileId: fileId,
        eventType: identityStatus == 'conflict'
            ? 'identity_conflict'
            : 'account_assigned',
        details: {
          'bankId': bankId,
          'accountId': accountId,
          'selectedCurrency': account.currency,
          'detectedCurrency': file.detectedCurrency,
          'detectedAccountIdentifier': file.detectedAccountIdentifier,
          'accountIdentityStatus': identityStatus,
        },
      );
    });

    await reanalyzeBatch(file.batchId);
  }

  /// Re-parses a staged file from its preserved `rawHeadersJson` and
  /// `rawRowJson` values using a user-supplied [ColumnMappingConfig] without
  /// needing the original file bytes.
  Future<void> remapFileColumns({
    required int fileId,
    required ColumnMappingConfig mapping,
  }) async {
    final file = await _getFileOrThrow(fileId);
    final batch = await _getBatchOrThrow(file.batchId);
    if (batch.status == 'committed') {
      throw const ValidationException(
        'Cannot remap columns for a committed batch.',
      );
    }

    final existingRows =
        await (_db.select(_db.statementImportRows)
              ..where((r) => r.fileId.equals(fileId))
              ..orderBy([(r) => OrderingTerm.asc(r.rowIndex)]))
            .get();

    final headers = _decodeHeaders(file.rawHeadersJson);
    final rawDataRows = existingRows.map((r) {
      return _reconstructRawCellsList(r.rawRowJson, headers);
    }).toList();

    final reconstructedSection = ParsedStatementSection(
      sectionLabel: file.sectionLabel,
      detectedAccountIdentifier: file.detectedAccountIdentifier,
      detectedCurrency: CurrencyCode.tryParse(file.detectedCurrency),
      periodStart: file.periodStart,
      periodEnd: file.periodEnd,
      reportedOpeningBalanceMinor: file.reportedOpeningBalanceMinor,
      reportedClosingBalanceMinor: file.reportedClosingBalanceMinor,
      headers: headers,
      rawDataRows: rawDataRows,
      rows: const [],
      columnMapping: mapping,
    );

    final reparsedSection = _reparseSection(
      file: file,
      existingSection: reconstructedSection,
      mapping: mapping,
    );

    final ownAccountHints = await _buildOwnAccountHints();
    final now = DateTime.now();

    await _db.transaction(() async {
      // Detach rowId audit references before replacing staged rows.
      await (_db.update(_db.statementImportAuditLogs)
            ..where((l) => l.fileId.equals(fileId)))
          .write(const StatementImportAuditLogsCompanion(rowId: Value(null)));

      await (_db.delete(
        _db.statementImportRows,
      )..where((r) => r.fileId.equals(fileId))).go();

      for (final row in reparsedSection.rows) {
        final cls = _classifier.classifyParsedRow(
          row,
          ownAccountHints: ownAccountHints,
        );
        final effectiveCurrency =
            row.currency?.code ??
            reparsedSection.detectedCurrency?.code ??
            mapping.defaultCurrency?.code ??
            file.selectedCurrency;

        await _db
            .into(_db.statementImportRows)
            .insert(
              StatementImportRowsCompanion.insert(
                fileId: fileId,
                rowIndex: row.rowIndex,
                transactionDate: Value(row.transactionDate),
                postingDate: Value(row.postingDate),
                rawDescription: Value(row.rawDescription),
                normalizedDescription: Value(row.normalizedDescription),
                referenceId: Value(row.referenceId),
                counterparty: Value(row.counterparty),
                creditMinor: Value(row.creditMinor),
                debitMinor: Value(row.debitMinor),
                currency: Value(effectiveCurrency),
                runningBalanceMinor: Value(row.runningBalanceMinor),
                rawRowJson: Value(row.rawRowJson),
                suggestedClassification: Value(cls.classification.wireValue),
                isReversalOrCancelled: Value(cls.isReversalOrCancelled),
                isUncertain: Value(cls.isUncertain),
                uncertaintyReason: Value(cls.uncertaintyReason),
                approvalStatus: const Value('pending'),
                createdAt: Value(now),
              ),
            );
      }

      await (_db.update(
        _db.statementImportFiles,
      )..where((f) => f.id.equals(fileId))).write(
        StatementImportFilesCompanion(
          columnMappingJson: Value(mapping.toJsonString()),
          periodStart: Value(reparsedSection.periodStart ?? file.periodStart),
          periodEnd: Value(reparsedSection.periodEnd ?? file.periodEnd),
          openingBalanceProvenance: Value(
            reparsedSection.openingBalanceProvenance ??
                file.openingBalanceProvenance,
          ),
          inferredOpeningBalanceDate: Value(
            reparsedSection.inferredOpeningBalanceDate ??
                file.inferredOpeningBalanceDate,
          ),
          chainMismatchCount: Value(reparsedSection.chainMismatchCount),
          updatedAt: Value(now),
        ),
      );

      await _refreshBatchCounts(file.batchId);
      await _logAudit(
        batchId: file.batchId,
        fileId: fileId,
        eventType: 'columns_remapped',
        details: {
          'mapping': mapping.toJson(),
          'rowCount': reparsedSection.rows.length,
        },
      );
    });

    await reanalyzeBatch(file.batchId);
  }

  // ---------------------------------------------------------------------------
  // Batch Analysis (Duplicates, Cross-Account Transfers, Reconciliation)
  // ---------------------------------------------------------------------------

  Future<void> reanalyzeBatch(int batchId) async {
    final batch = await _getBatchOrThrow(batchId);
    if (batch.status == 'committed') return;

    final files =
        await (_db.select(_db.statementImportFiles)
              ..where((f) => f.batchId.equals(batchId))
              ..orderBy([(f) => OrderingTerm.asc(f.id)]))
            .get();
    if (files.isEmpty) return;

    final accounts = await _db.select(_db.accounts).get();
    final accountsById = {for (final a in accounts) a.id: a};
    final existingTransactions = await _db.select(_db.transactions).get();
    final existingTransfers = await _db.select(_db.transfers).get();

    final fileIds = files.map((f) => f.id).toList();
    final allRows =
        await (_db.select(_db.statementImportRows)
              ..where((r) => r.fileId.isIn(fileIds))
              ..orderBy([(r) => OrderingTerm.asc(r.rowIndex)]))
            .get();

    final rowsByFile = <int, List<StatementImportRow>>{};
    for (final row in allRows) {
      rowsByFile.putIfAbsent(row.fileId, () => []).add(row);
    }

    final existingRecs = await (_db.select(
      _db.statementReconciliationResults,
    )..where((r) => r.fileId.isIn(fileIds))).get();
    final recByFileId = {for (final r in existingRecs) r.fileId: r};

    await _db.transaction(() async {
      // 1. Duplicate detection per mapped file on the EXACT selected account.
      final transferContexts = <StagedTransferRowContext>[];
      for (final file in files) {
        final rows = rowsByFile[file.id] ?? const [];
        final accountId = file.selectedAccountId;
        final currency = CurrencyCode.tryParse(file.selectedCurrency);

        if (accountId == null || currency == null) {
          continue;
        }

        final dupItems = _duplicateDetector.detectDuplicates(
          accountId: accountId,
          stagedRows: rows,
          existingTransactions: existingTransactions,
          existingTransfers: existingTransfers,
        );
        final dupByRowId = {for (final d in dupItems) d.stagedRowId: d};

        for (final row in rows) {
          final dup = dupByRowId[row.id];
          final newDupStatus = dup?.matchType ?? 'none';
          // Never store negative synthetic Transfer IDs in FK column.
          final newDupExistingTxId =
              (dup != null && dup.existingTransactionId > 0)
              ? dup.existingTransactionId
              : null;
          final resetDecision =
              dup == null && row.duplicateDecision != 'pending';

          await (_db.update(
            _db.statementImportRows,
          )..where((r) => r.id.equals(row.id))).write(
            StatementImportRowsCompanion(
              duplicateStatus: Value(newDupStatus),
              duplicateExistingTxId: Value(newDupExistingTxId),
              duplicateDecision: resetDecision
                  ? const Value('pending')
                  : const Value.absent(),
            ),
          );

          if (file.accountIdentityStatus != 'conflict') {
            final acc = accountsById[accountId];
            transferContexts.add(
              StagedTransferRowContext(
                row: row,
                accountId: accountId,
                currency: currency,
                accountName: acc?.name,
                maskedAccountNumber: acc?.maskedAccountNumber,
                accountIdentifier: acc?.accountIdentifier,
              ),
            );
          }
        }
      }

      // 2. Cross-account internal transfer matching across mapped non-conflict files.
      final matchResult = _transferMatcher.matchTransfers(
        contexts: transferContexts,
        accountsById: accountsById,
      );

      final matchedPartner = <int, int>{};
      for (final pair in matchResult.matchedPairs) {
        matchedPartner[pair.debitRowId] = pair.creditRowId;
        matchedPartner[pair.creditRowId] = pair.debitRowId;
      }
      final unmatchedIds = matchResult.unmatchedCandidateRowIds.toSet();

      for (final row in allRows) {
        String matchStatus = 'none';
        int? counterpartId;
        if (matchedPartner.containsKey(row.id)) {
          matchStatus = 'matched_pair';
          counterpartId = matchedPartner[row.id];
        } else if (unmatchedIds.contains(row.id)) {
          matchStatus = 'unmatched_candidate';
        }

        await (_db.update(
          _db.statementImportRows,
        )..where((r) => r.id.equals(row.id))).write(
          StatementImportRowsCompanion(
            transferMatchStatus: Value(matchStatus),
            matchedCounterpartRowId: Value(counterpartId),
          ),
        );
      }

      // 3. Balance reconciliation per file (NEVER mutates accounts.openingBalanceMinor).
      final now = DateTime.now();
      for (final file in files) {
        final rows = rowsByFile[file.id] ?? const [];
        int? priorBalance;
        if (file.selectedAccountId != null &&
            accountsById.containsKey(file.selectedAccountId!)) {
          priorBalance = await _bankAccountRepo.computeAccountBalanceMinor(
            file.selectedAccountId!,
          );
        }

        final existingRec = recByFileId[file.id];
        final summary = _reconciler.reconcile(
          file: file,
          rows: rows,
          priorConfirmedAccountBalanceMinor: priorBalance,
          preserveOverride: true,
          existingOverrideConfirmed:
              existingRec?.exceptionalOverrideConfirmed ?? false,
          existingOverrideReason: existingRec?.exceptionalOverrideReason,
        );

        await (_db.delete(
          _db.statementReconciliationResults,
        )..where((r) => r.fileId.equals(file.id))).go();

        await _db
            .into(_db.statementReconciliationResults)
            .insert(
              StatementReconciliationResultsCompanion.insert(
                fileId: file.id,
                reportedOpeningMinor: Value(summary.reportedOpeningMinor),
                reportedClosingMinor: Value(summary.reportedClosingMinor),
                totalCreditsMinor: Value(summary.totalCreditsMinor),
                totalDebitsMinor: Value(summary.totalDebitsMinor),
                expectedClosingMinor: Value(summary.expectedClosingMinor),
                differenceMinor: Value(summary.differenceMinor),
                accountPeriodExpectedMinor: Value(
                  summary.accountPeriodExpectedMinor,
                ),
                status: Value(summary.status),
                suspiciousRowIndicesJson: Value(
                  jsonEncode(summary.suspiciousRowIndices),
                ),
                diagnosticNotes: Value(summary.diagnosticNotes),
                exceptionalOverrideConfirmed: Value(
                  summary.exceptionalOverrideConfirmed,
                ),
                exceptionalOverrideReason: Value(
                  summary.exceptionalOverrideReason,
                ),
                computedAt: Value(now),
              ),
            );

        final newFileStatus = switch (file) {
          _ when file.status == 'committed' => 'committed',
          _ when file.selectedAccountId == null => 'pending_mapping',
          _ when file.accountIdentityStatus == 'conflict' => 'blocked_conflict',
          _ when summary.blocksNormalCommit => 'analyzed',
          _ => 'ready',
        };

        await (_db.update(
          _db.statementImportFiles,
        )..where((f) => f.id.equals(file.id))).write(
          StatementImportFilesCompanion(
            status: Value(newFileStatus),
            updatedAt: Value(now),
          ),
        );
      }

      await _refreshBatchCounts(batchId);
      await _logAudit(
        batchId: batchId,
        eventType: 'batch_reanalyzed',
        details: {
          'files': files.length,
          'matchedTransferPairs': matchResult.matchedPairs.length,
          'unmatchedTransferCandidates':
              matchResult.unmatchedCandidateRowIds.length,
        },
      );
    });
  }

  // ---------------------------------------------------------------------------
  // Row Review & Override Actions
  // ---------------------------------------------------------------------------

  Future<void> _ensureBatchEditable(int batchId, String action) async {
    final batch = await _getBatchOrThrow(batchId);
    if (batch.status == 'committed' ||
        batch.status == 'cancelled' ||
        batch.status == 'rolled_back') {
      throw ValidationException(
        'Cannot $action for a ${batch.status} import batch.',
        code: 'batch_not_editable',
      );
    }
  }

  Future<void> updateRowClassification({
    required int rowId,
    required StatementClassification classification,
    int? categoryId,
  }) async {
    final row = await _getRowOrThrow(rowId);
    final file = await _getFileOrThrow(row.fileId);
    await _ensureBatchEditable(file.batchId, 'update row classification');

    await _db.transaction(() async {
      await (_db.update(
        _db.statementImportRows,
      )..where((r) => r.id.equals(rowId))).write(
        StatementImportRowsCompanion(
          userClassification: Value(classification.wireValue),
          categoryId: categoryId != null
              ? Value(categoryId)
              : const Value.absent(),
        ),
      );

      await _logAudit(
        batchId: file.batchId,
        fileId: file.id,
        rowId: rowId,
        eventType: 'row_classification_updated',
        details: {
          'classification': classification.wireValue,
          'categoryId': categoryId,
        },
      );
    });

    await reanalyzeBatch(file.batchId);
  }

  Future<void> updateRowDuplicateDecision({
    required int rowId,
    required String decision,
  }) async {
    const valid = {
      'keep_existing',
      'import_separate',
      'exclude_verified_duplicate',
    };
    if (!valid.contains(decision)) {
      throw ValidationException('Invalid duplicate decision: $decision');
    }

    final row = await _getRowOrThrow(rowId);
    final file = await _getFileOrThrow(row.fileId);
    await _ensureBatchEditable(file.batchId, 'update duplicate decision');

    final newApproval =
        (decision == 'keep_existing' ||
            decision == 'exclude_verified_duplicate')
        ? 'excluded'
        : 'approved';

    await (_db.update(
      _db.statementImportRows,
    )..where((r) => r.id.equals(rowId))).write(
      StatementImportRowsCompanion(
        duplicateDecision: Value(decision),
        approvalStatus: Value(newApproval),
      ),
    );

    await _logAudit(
      batchId: file.batchId,
      fileId: file.id,
      rowId: rowId,
      eventType: 'row_duplicate_decision',
      details: {'decision': decision},
    );
  }

  Future<void> updateRowApproval({
    required int rowId,
    required String approvalStatus,
  }) async {
    const valid = {'approved', 'excluded', 'pending'};
    if (!valid.contains(approvalStatus)) {
      throw ValidationException('Invalid approval status: $approvalStatus');
    }

    final row = await _getRowOrThrow(rowId);
    final file = await _getFileOrThrow(row.fileId);
    await _ensureBatchEditable(file.batchId, 'update row approval');

    await (_db.update(
      _db.statementImportRows,
    )..where((r) => r.id.equals(rowId))).write(
      StatementImportRowsCompanion(approvalStatus: Value(approvalStatus)),
    );

    await _logAudit(
      batchId: file.batchId,
      fileId: file.id,
      rowId: rowId,
      eventType: 'row_approval_updated',
      details: {'approvalStatus': approvalStatus},
    );

    // Reconciliation depends on excluded rows.
    await _recomputeFileReconciliation(file.id);
  }

  /// Approves all safe rows in [fileId]: non-uncertain, non-reversal, and
  /// either non-duplicate or explicitly resolved as `import_separate`.
  Future<int> approveAllSafeRows(int fileId) async {
    final file = await _getFileOrThrow(fileId);
    await _ensureBatchEditable(file.batchId, 'approve rows');
    final rows = await (_db.select(
      _db.statementImportRows,
    )..where((r) => r.fileId.equals(fileId))).get();

    var approvedCount = 0;
    await _db.transaction(() async {
      for (final row in rows) {
        if (row.approvalStatus == 'excluded') continue;
        if (row.isUncertain || row.isReversalOrCancelled) continue;

        final hasUnresolvedDuplicate =
            row.duplicateStatus != 'none' &&
            row.duplicateDecision != 'import_separate';
        if (hasUnresolvedDuplicate) continue;

        await (_db.update(
          _db.statementImportRows,
        )..where((r) => r.id.equals(row.id))).write(
          const StatementImportRowsCompanion(approvalStatus: Value('approved')),
        );
        approvedCount++;
      }

      await _logAudit(
        batchId: file.batchId,
        fileId: fileId,
        eventType: 'approve_all_safe',
        details: {'approvedCount': approvedCount},
      );
    });

    return approvedCount;
  }

  /// Explicitly links an unmatched internal-transfer candidate row to a
  /// destination/counterpart account (and optionally a staged counterpart row).
  Future<void> linkUnmatchedTransfer({
    required int rowId,
    required int destinationAccountId,
    int? counterpartRowId,
  }) async {
    final row = await _getRowOrThrow(rowId);
    final file = await _getFileOrThrow(row.fileId);
    await _ensureBatchEditable(file.batchId, 'link unmatched transfer');

    if (file.selectedAccountId == null || file.selectedCurrency == null) {
      throw const ValidationException(
        'Source statement file must be mapped to an account before linking a transfer.',
        code: 'unmapped_file',
      );
    }
    if (file.accountIdentityStatus == 'conflict' ||
        file.status == 'blocked_conflict') {
      throw const ValidationException(
        'Cannot link a transfer on a file with an account identity or currency conflict.',
        code: 'account_conflict',
      );
    }
    if (file.selectedAccountId == destinationAccountId) {
      throw const ValidationException(
        'Cannot link a transfer to the same account.',
      );
    }

    final destAccount = await _bankAccountRepo.getAccountById(
      destinationAccountId,
    );
    if (destAccount == null) {
      throw ValidationException(
        'Destination account not found (id=$destinationAccountId).',
      );
    }
    if (destAccount.isArchived) {
      throw const ValidationException(
        'Cannot link a transfer to an archived destination account.',
        code: 'account_archived',
      );
    }
    if (destAccount.currency != file.selectedCurrency) {
      throw ValidationException(
        'Cannot link a transfer across different currencies (${file.selectedCurrency} -> ${destAccount.currency}).',
        code: 'currency_mismatch',
      );
    }

    StatementImportRow? oldCounterpart;
    if (row.matchedCounterpartRowId != null &&
        row.matchedCounterpartRowId != counterpartRowId) {
      oldCounterpart =
          await (_db.select(_db.statementImportRows)
                ..where((r) => r.id.equals(row.matchedCounterpartRowId!)))
              .getSingleOrNull();
    }

    if (counterpartRowId != null) {
      if (counterpartRowId == rowId) {
        throw const ValidationException(
          'Cannot link a transfer row to itself.',
        );
      }
      final counterpartRow = await _getRowOrThrow(counterpartRowId);
      final counterpartFile = await _getFileOrThrow(counterpartRow.fileId);
      if (counterpartFile.batchId != file.batchId) {
        throw const ValidationException(
          'Counterpart transfer row must belong to the same import batch.',
        );
      }
      if (counterpartFile.selectedAccountId == null ||
          counterpartFile.selectedCurrency == null) {
        throw const ValidationException(
          'Counterpart statement file must be mapped to an account before linking.',
          code: 'unmapped_file',
        );
      }
      if (counterpartFile.accountIdentityStatus == 'conflict' ||
          counterpartFile.status == 'blocked_conflict') {
        throw const ValidationException(
          'Cannot link a transfer to a counterpart file with an account conflict.',
          code: 'account_conflict',
        );
      }
      if (counterpartFile.selectedAccountId != destinationAccountId) {
        throw const ValidationException(
          'Counterpart transfer row does not belong to the destination account.',
        );
      }
      if (counterpartFile.selectedCurrency != file.selectedCurrency) {
        throw ValidationException(
          'Cannot link transfer rows across different currencies (${file.selectedCurrency} -> ${counterpartFile.selectedCurrency}).',
          code: 'currency_mismatch',
        );
      }
      if (row.isReversalOrCancelled || counterpartRow.isReversalOrCancelled) {
        throw const ValidationException(
          'Cannot link a reversal or cancelled row as an internal transfer.',
        );
      }
      if ((row.duplicateStatus != 'none' &&
              row.duplicateDecision != 'import_separate') ||
          (counterpartRow.duplicateStatus != 'none' &&
              counterpartRow.duplicateDecision != 'import_separate')) {
        throw const ValidationException(
          'Resolve duplicate decisions on both rows before linking as a transfer.',
          code: 'statement_duplicate_unresolved',
        );
      }
      final rowCredit = row.creditMinor ?? 0;
      final rowDebit = row.debitMinor ?? 0;
      final cpCredit = counterpartRow.creditMinor ?? 0;
      final cpDebit = counterpartRow.debitMinor ?? 0;
      final rowIsDebit = rowDebit > 0 && rowCredit == 0;
      final rowIsCredit = rowCredit > 0 && rowDebit == 0;
      final cpIsDebit = cpDebit > 0 && cpCredit == 0;
      final cpIsCredit = cpCredit > 0 && cpDebit == 0;
      final rowAmt = rowIsCredit ? rowCredit : rowDebit;
      final cpAmt = cpIsCredit ? cpCredit : cpDebit;
      if (!((rowIsDebit && cpIsCredit) || (rowIsCredit && cpIsDebit)) ||
          rowAmt <= 0 ||
          rowAmt != cpAmt) {
        throw const ValidationException(
          'Linked transfer rows must have opposite directions and identical positive amounts.',
        );
      }
      if (row.transactionDate != null &&
          counterpartRow.transactionDate != null) {
        final d1 = DateTime(
          row.transactionDate!.year,
          row.transactionDate!.month,
          row.transactionDate!.day,
        );
        final d2 = DateTime(
          counterpartRow.transactionDate!.year,
          counterpartRow.transactionDate!.month,
          counterpartRow.transactionDate!.day,
        );
        if (d1.difference(d2).inDays.abs() > 2) {
          throw const ValidationException(
            'Linked transfer rows must be within 2 calendar days of each other.',
          );
        }
      }
    }

    await _db.transaction(() async {
      if (oldCounterpart != null) {
        await (_db.update(
          _db.statementImportRows,
        )..where((r) => r.id.equals(oldCounterpart!.id))).write(
          const StatementImportRowsCompanion(
            transferMatchStatus: Value('none'),
            matchedCounterpartRowId: Value(null),
            transferDestinationAccountId: Value(null),
          ),
        );
      }

      await (_db.update(
        _db.statementImportRows,
      )..where((r) => r.id.equals(rowId))).write(
        StatementImportRowsCompanion(
          userClassification: Value(
            StatementClassification.internalTransfer.wireValue,
          ),
          transferDestinationAccountId: Value(destinationAccountId),
          transferMatchStatus: Value(
            counterpartRowId != null ? 'matched_pair' : 'unmatched_candidate',
          ),
          matchedCounterpartRowId: Value(counterpartRowId),
          approvalStatus: const Value('approved'),
        ),
      );

      if (counterpartRowId != null) {
        await (_db.update(
          _db.statementImportRows,
        )..where((r) => r.id.equals(counterpartRowId))).write(
          StatementImportRowsCompanion(
            userClassification: Value(
              StatementClassification.internalTransfer.wireValue,
            ),
            transferDestinationAccountId: Value(file.selectedAccountId),
            transferMatchStatus: const Value('matched_pair'),
            matchedCounterpartRowId: Value(rowId),
            approvalStatus: const Value('approved'),
          ),
        );
      }

      await _logAudit(
        batchId: file.batchId,
        fileId: file.id,
        rowId: rowId,
        eventType: 'transfer_linked',
        details: {
          'destinationAccountId': destinationAccountId,
          'counterpartRowId': counterpartRowId,
        },
      );
    });
  }

  /// Marks a file's balance discrepancy as overridden with a mandatory
  /// non-empty explanation and full audit log entry.
  Future<void> confirmExceptionalOverride({
    required int fileId,
    required String reason,
  }) async {
    final trimmed = reason.trim();
    if (trimmed.isEmpty) {
      throw const ValidationException(
        'An explicit reason is required to override a balance discrepancy.',
      );
    }

    final file = await _getFileOrThrow(fileId);
    await _ensureBatchEditable(file.batchId, 'confirm exceptional override');
    final rec = await (_db.select(
      _db.statementReconciliationResults,
    )..where((r) => r.fileId.equals(fileId))).getSingleOrNull();
    if (rec == null) {
      throw const ValidationException(
        'No reconciliation record exists for this file yet.',
      );
    }

    await _db.transaction(() async {
      await (_db.update(
        _db.statementReconciliationResults,
      )..where((r) => r.id.equals(rec.id))).write(
        StatementReconciliationResultsCompanion(
          status: const Value('exceptional_override'),
          exceptionalOverrideConfirmed: const Value(true),
          exceptionalOverrideReason: Value(trimmed),
          computedAt: Value(DateTime.now()),
        ),
      );

      if (file.accountIdentityStatus != 'conflict' &&
          file.selectedAccountId != null) {
        await (_db.update(
          _db.statementImportFiles,
        )..where((f) => f.id.equals(fileId))).write(
          StatementImportFilesCompanion(
            status: const Value('ready'),
            updatedAt: Value(DateTime.now()),
          ),
        );
      }

      await _logAudit(
        batchId: file.batchId,
        fileId: fileId,
        eventType: 'exceptional_override_confirmed',
        details: {'reason': trimmed, 'differenceMinor': rec.differenceMinor},
      );
    });
  }

  // ---------------------------------------------------------------------------
  // Preview, Duplicates, Recurring Suggestions
  // ---------------------------------------------------------------------------

  Future<ImportPreviewSummary> getBatchPreview(int batchId) async {
    final detail = await getBatchDetail(batchId);
    return detail.preview;
  }

  Future<List<DuplicateComparisonItem>> getDuplicateComparisons(
    int fileId,
  ) async {
    final file = await _getFileOrThrow(fileId);
    final accountId = file.selectedAccountId;
    if (accountId == null) return const [];

    final rows =
        await (_db.select(_db.statementImportRows)
              ..where((r) => r.fileId.equals(fileId))
              ..orderBy([(r) => OrderingTerm.asc(r.rowIndex)]))
            .get();
    final existingTxs = await (_db.select(
      _db.transactions,
    )..where((t) => t.accountId.equals(accountId))).get();
    final existingTransfers =
        await (_db.select(_db.transfers)..where(
              (tr) =>
                  tr.sourceAccountId.equals(accountId) |
                  tr.destinationAccountId.equals(accountId),
            ))
            .get();

    return _duplicateDetector.detectDuplicates(
      accountId: accountId,
      stagedRows: rows,
      existingTransactions: existingTxs,
      existingTransfers: existingTransfers,
    );
  }

  Future<List<RecurringPatternSuggestion>> getRecurringSuggestions(
    int batchId,
  ) async {
    final files = await (_db.select(
      _db.statementImportFiles,
    )..where((f) => f.batchId.equals(batchId))).get();
    if (files.isEmpty) return const [];

    final mappedFiles = files
        .where((f) => f.selectedAccountId != null && f.selectedCurrency != null)
        .toList();
    if (mappedFiles.isEmpty) return const [];

    final fileById = {for (final f in mappedFiles) f.id: f};
    final rows = await (_db.select(
      _db.statementImportRows,
    )..where((r) => r.fileId.isIn(fileById.keys.toList()))).get();

    final accountIds = mappedFiles
        .map((f) => f.selectedAccountId!)
        .toSet()
        .toList();
    final existingTxs = await (_db.select(
      _db.transactions,
    )..where((t) => t.accountId.isIn(accountIds))).get();

    final stagedEntries =
        <({StatementImportRow row, int accountId, CurrencyCode currency})>[];
    for (final row in rows) {
      final f = fileById[row.fileId];
      if (f == null) continue;
      final currency = CurrencyCode.tryParse(f.selectedCurrency);
      if (currency == null) continue;
      stagedEntries.add((
        row: row,
        accountId: f.selectedAccountId!,
        currency: currency,
      ));
    }

    return _recurringDetector.detectSuggestions(
      stagedRows: stagedEntries,
      existingTransactions: existingTxs,
    );
  }

  /// Explicitly creates a recurring income/expense rule or subscription ONLY
  /// after user confirmation.
  Future<int> confirmRecurringSuggestion(
    RecurringPatternSuggestion suggestion, {
    String recordingMode = 'confirmation',
  }) async {
    if (suggestion.occurrenceDates.isEmpty) {
      throw const ValidationException(
        'Cannot create recurring rule without occurrence dates.',
      );
    }

    final sortedDates = [...suggestion.occurrenceDates]..sort();
    final startDate = sortedDates.first;
    final latestDate = sortedDates.last;

    if (suggestion.suggestedKind == 'subscription' ||
        suggestion.isSubscriptionCandidate) {
      final billingFrequency = switch (suggestion.estimatedFrequency) {
        'weekly' => 'weekly',
        'monthly' => 'monthly',
        'biweekly' => 'custom',
        _ => 'custom',
      };
      return _subscriptionRepo.createSubscription(
        name: suggestion.description,
        amountMinor: suggestion.amountMinor,
        currency: suggestion.currency,
        billingFrequency: billingFrequency,
        customIntervalDays: suggestion.estimatedFrequency == 'biweekly'
            ? 14
            : (billingFrequency == 'custom' ? 30 : null),
        startDate: startDate,
        nextBillingDate: _nextSuggestedDate(
          latestDate,
          suggestion.estimatedFrequency,
        ),
        accountId: suggestion.accountId,
        categoryId: suggestion.categoryId,
        recordingMode: recordingMode,
      );
    }

    if (suggestion.suggestedKind == 'recurring_income') {
      return _recurringRepo.createIncomeRule(
        name: suggestion.description,
        amountMinor: suggestion.amountMinor,
        currency: suggestion.currency,
        frequency: suggestion.estimatedFrequency,
        customIntervalDays: suggestion.estimatedFrequency == 'custom'
            ? 90
            : null,
        dayOfMonth: suggestion.estimatedFrequency == 'monthly'
            ? startDate.day
            : null,
        accountId: suggestion.accountId,
        categoryId: suggestion.categoryId,
        recordingMode: recordingMode,
        startDate: startDate,
        nextScheduledDate: _nextSuggestedDate(
          latestDate,
          suggestion.estimatedFrequency,
        ),
      );
    }

    return _recurringRepo.createExpenseRule(
      name: suggestion.description,
      amountMinor: suggestion.amountMinor,
      currency: suggestion.currency,
      frequency: suggestion.estimatedFrequency,
      customIntervalDays: suggestion.estimatedFrequency == 'custom' ? 90 : null,
      dayOfMonth: suggestion.estimatedFrequency == 'monthly'
          ? startDate.day
          : null,
      accountId: suggestion.accountId,
      categoryId: suggestion.categoryId,
      recordingMode: recordingMode,
      startDate: startDate,
      nextScheduledDate: _nextSuggestedDate(
        latestDate,
        suggestion.estimatedFrequency,
      ),
    );
  }

  DateTime _nextSuggestedDate(DateTime latest, String frequency) {
    return switch (frequency) {
      'weekly' => DateTime(latest.year, latest.month, latest.day + 7),
      'biweekly' => DateTime(latest.year, latest.month, latest.day + 14),
      'monthly' => DateTime(latest.year, latest.month + 1, latest.day),
      _ => DateTime(latest.year, latest.month, latest.day + 90),
    };
  }

  // ---------------------------------------------------------------------------
  // Atomic Final Commit Engine
  // ---------------------------------------------------------------------------

  ({
    List<({int rowId, String reason})> unresolvedTransfers,
    List<int> pendingReviewRows,
  })
  _validateBatchRowsReadyForCommit({
    required List<StatementImportFile> files,
    required List<StatementImportRow> rows,
    required Map<int, Account> accountsById,
  }) {
    final fileById = {for (final f in files) f.id: f};
    final rowById = {for (final r in rows) r.id: r};
    final unresolvedTransfers = <({int rowId, String reason})>[];
    final pendingReviewRows = <int>[];

    for (final row in rows) {
      if (row.isReversalOrCancelled) continue;
      if (row.approvalStatus == 'excluded') continue;
      if (row.duplicateDecision == 'keep_existing' ||
          row.duplicateDecision == 'exclude_verified_duplicate') {
        continue;
      }

      final file = fileById[row.fileId];
      final effectiveClass = StatementClassification.fromWire(
        row.userClassification ?? row.suggestedClassification,
      );
      final isInternalTransfer =
          effectiveClass == StatementClassification.internalTransfer ||
          (row.userClassification == null &&
              row.transferMatchStatus == 'unmatched_candidate');

      if (isInternalTransfer) {
        if (row.approvalStatus == 'pending') {
          if (row.duplicateStatus == 'none') {
            unresolvedTransfers.add((
              rowId: row.id,
              reason: 'transfer_pending_review',
            ));
          }
          continue;
        }

        if (row.transferMatchStatus == 'matched_pair' &&
            row.matchedCounterpartRowId != null) {
          final partner = rowById[row.matchedCounterpartRowId!];
          String? pairError;
          if (partner == null) {
            pairError = 'partner_missing';
          } else if (partner.approvalStatus != 'approved') {
            pairError = partner.approvalStatus == 'excluded'
                ? 'partner_excluded'
                : 'partner_not_approved';
          } else if (partner.isReversalOrCancelled) {
            pairError = 'partner_reversal_or_cancelled';
          } else if (partner.duplicateDecision ==
                  'exclude_verified_duplicate' ||
              partner.duplicateDecision == 'keep_existing') {
            pairError = 'partner_excluded';
          } else if (partner.duplicateStatus != 'none' &&
              partner.duplicateDecision != 'import_separate') {
            pairError = 'partner_unresolved_duplicate';
          } else if (StatementClassification.fromWire(
                partner.userClassification ?? partner.suggestedClassification,
              ) !=
              StatementClassification.internalTransfer) {
            pairError = 'stale_classification';
          } else if (partner.transferMatchStatus != 'matched_pair' ||
              partner.matchedCounterpartRowId != row.id) {
            pairError = 'non_mutual_match';
          } else {
            final partnerFile = fileById[partner.fileId];
            if (file == null ||
                partnerFile == null ||
                file.selectedAccountId == null ||
                file.selectedBankId == null ||
                file.selectedCurrency == null ||
                partnerFile.selectedAccountId == null ||
                partnerFile.selectedBankId == null ||
                partnerFile.selectedCurrency == null) {
              pairError = 'partner_missing';
            } else if (file.accountIdentityStatus == 'conflict' ||
                file.status == 'blocked_conflict' ||
                partnerFile.accountIdentityStatus == 'conflict' ||
                partnerFile.status == 'blocked_conflict') {
              pairError = 'account_conflict';
            } else if (file.selectedAccountId ==
                partnerFile.selectedAccountId) {
              pairError = 'same_account';
            } else if (file.selectedCurrency != partnerFile.selectedCurrency) {
              pairError = 'currency_mismatch';
            } else if (row.transactionDate == null ||
                partner.transactionDate == null) {
              pairError = 'date_mismatch';
            } else {
              final rC = row.creditMinor ?? 0;
              final rD = row.debitMinor ?? 0;
              final pC = partner.creditMinor ?? 0;
              final pD = partner.debitMinor ?? 0;
              final rIsDebit = rD > 0 && rC == 0;
              final rIsCredit = rC > 0 && rD == 0;
              final pIsDebit = pD > 0 && pC == 0;
              final pIsCredit = pC > 0 && pD == 0;
              final rAmt = rIsCredit ? rC : rD;
              final pAmt = pIsCredit ? pC : pD;
              if (!((rIsDebit && pIsCredit) || (rIsCredit && pIsDebit)) ||
                  rAmt <= 0 ||
                  rAmt != pAmt) {
                pairError = 'amount_or_direction_mismatch';
              } else {
                final d1 = DateTime(
                  row.transactionDate!.year,
                  row.transactionDate!.month,
                  row.transactionDate!.day,
                );
                final d2 = DateTime(
                  partner.transactionDate!.year,
                  partner.transactionDate!.month,
                  partner.transactionDate!.day,
                );
                if (d1.difference(d2).inDays.abs() > 2) {
                  pairError = 'date_mismatch';
                }
              }
            }
          }
          if (pairError != null) {
            unresolvedTransfers.add((rowId: row.id, reason: pairError));
          }
        } else {
          final destId = row.transferDestinationAccountId;
          final sourceId = file?.selectedAccountId;
          final sourceCurr = file?.selectedCurrency;
          if (destId == null || destId == sourceId) {
            unresolvedTransfers.add((
              rowId: row.id,
              reason: 'unmatched_transfer_no_destination',
            ));
          } else {
            final destAccount = accountsById[destId];
            if (destAccount == null) {
              unresolvedTransfers.add((
                rowId: row.id,
                reason: 'destination_account_missing',
              ));
            } else if (destAccount.isArchived) {
              unresolvedTransfers.add((
                rowId: row.id,
                reason: 'destination_account_archived',
              ));
            } else if (sourceCurr != null &&
                destAccount.currency != sourceCurr) {
              unresolvedTransfers.add((
                rowId: row.id,
                reason: 'currency_mismatch',
              ));
            }
          }
        }
        continue;
      }

      if (row.approvalStatus == 'pending' && row.duplicateStatus == 'none') {
        pendingReviewRows.add(row.id);
      } else if (row.approvalStatus == 'approved' &&
          row.duplicateStatus != 'none' &&
          row.duplicateDecision != 'import_separate') {
        pendingReviewRows.add(row.id);
      }
    }

    return (
      unresolvedTransfers: unresolvedTransfers,
      pendingReviewRows: pendingReviewRows,
    );
  }

  /// Commits all approved rows of [batchId] inside ONE atomic SQLite
  /// transaction.
  ///
  /// Any error (or [testFailureHook] exception) rolls back the entire batch
  /// cleanly with zero partial writes or side effects on existing data.
  Future<StatementCommitSummary> commitBatch(
    int batchId, {
    bool allowUnreconciledOverride = false,
    Future<void> Function()? testFailureHook,
  }) async {
    final batch = await _getBatchOrThrow(batchId);
    if (batch.status == 'committed') {
      throw const ValidationException(
        'This import batch has already been committed.',
      );
    }
    if (batch.status == 'cancelled') {
      throw const ValidationException(
        'Cannot commit a cancelled import batch.',
      );
    }
    if (batch.status == 'rolled_back') {
      throw const ValidationException(
        'Cannot commit a rolled-back import batch.',
      );
    }

    final files =
        await (_db.select(_db.statementImportFiles)
              ..where((f) => f.batchId.equals(batchId))
              ..orderBy([(f) => OrderingTerm.asc(f.id)]))
            .get();
    if (files.isEmpty) {
      throw const ValidationException('Import batch contains no files.');
    }

    final fileIds = files.map((f) => f.id).toList();
    final recs = await (_db.select(
      _db.statementReconciliationResults,
    )..where((r) => r.fileId.isIn(fileIds))).get();
    final recByFileId = {for (final r in recs) r.fileId: r};

    var reconciledFiles = 0;
    var overrideFiles = 0;

    for (final file in files) {
      if (file.selectedAccountId == null ||
          file.selectedBankId == null ||
          file.selectedCurrency == null ||
          file.accountIdentityStatus == 'unmapped' ||
          file.status == 'pending_mapping') {
        throw ValidationException(
          'File "${file.fileName}" is unmapped. Exact bank and account selection is required.',
          code: 'unmapped_file',
        );
      }
      if (file.accountIdentityStatus == 'conflict' ||
          file.status == 'blocked_conflict') {
        throw ValidationException(
          'File "${file.fileName}" has an account identifier or currency conflict and cannot be committed.',
          code: 'account_conflict',
        );
      }

      final rec = recByFileId[file.id];
      if (rec != null) {
        if (rec.status == 'discrepancy') {
          throw ValidationException(
            'File "${file.fileName}" has an unresolved balance discrepancy. '
            'Confirm an explicit exceptional override with a reason before committing.',
            code: 'reconciliation_discrepancy',
          );
        }
        if (rec.status == 'exceptional_override') {
          if (!rec.exceptionalOverrideConfirmed || !allowUnreconciledOverride) {
            throw ValidationException(
              'File "${file.fileName}" requires allowUnreconciledOverride=true to commit with an exceptional override.',
              code: 'override_required',
            );
          }
          overrideFiles++;
        } else if (rec.status == 'reconciled') {
          reconciledFiles++;
        }
      }
    }

    final fileById = {for (final f in files) f.id: f};
    final rows =
        await (_db.select(_db.statementImportRows)
              ..where((r) => r.fileId.isIn(fileIds))
              ..orderBy([
                (r) => OrderingTerm.asc(r.fileId),
                (r) => OrderingTerm.asc(r.rowIndex),
              ]))
            .get();
    final rowById = {for (final r in rows) r.id: r};

    final allAccounts = await _db.select(_db.accounts).get();
    final accountsById = {for (final a in allAccounts) a.id: a};
    final readiness = _validateBatchRowsReadyForCommit(
      files: files,
      rows: rows,
      accountsById: accountsById,
    );
    if (readiness.unresolvedTransfers.isNotEmpty) {
      final reasons = readiness.unresolvedTransfers
          .map((e) => e.reason)
          .toSet()
          .join(', ');
      throw ValidationException(
        '${readiness.unresolvedTransfers.length} unresolved internal transfer row(s) '
        'must be linked, reclassified, or excluded before committing ($reasons).',
        code: 'unresolved_internal_transfers',
      );
    }
    if (readiness.pendingReviewRows.isNotEmpty) {
      throw ValidationException(
        '${readiness.pendingReviewRows.length} pending/unresolved row(s) '
        'must be approved or excluded before committing.',
        code: 'unresolved_pending_rows',
      );
    }

    // Precompute deterministic account-scoped composite fingerprints per file
    // (including occurrence index for identical rows within the same file) so
    // re-importing the same statement always produces the exact same dedupeKey.
    final rowsByFileForFp = <int, List<StatementImportRow>>{};
    for (final r in rows) {
      rowsByFileForFp.putIfAbsent(r.fileId, () => []).add(r);
    }
    final fingerprintByRowId = <int, String>{};
    for (final file in files) {
      final fileRows = rowsByFileForFp[file.id] ?? const [];
      if (fileRows.isEmpty ||
          file.selectedAccountId == null ||
          file.selectedCurrency == null) {
        continue;
      }
      fingerprintByRowId.addAll(
        StatementDuplicateDetector.buildRowFingerprints(
          accountId: file.selectedAccountId!,
          fallbackCurrency: file.selectedCurrency!,
          rows: fileRows,
        ),
      );
    }

    var committedTransactions = 0;
    var committedTransfers = 0;
    var excludedDuplicates = 0;
    var skippedRows = 0;

    await _db.transaction(() async {
      final processedRowIds = <int>{};
      final now = DateTime.now();

      for (final row in rows) {
        if (processedRowIds.contains(row.id)) continue;

        final file = fileById[row.fileId]!;
        final accountId = file.selectedAccountId!;
        final currency = CurrencyCode.fromCode(file.selectedCurrency!);

        // Skip rows not approved.
        if (row.approvalStatus != 'approved') {
          skippedRows++;
          continue;
        }

        // Skip reversals/cancelled rows cleanly with audit log.
        if (row.isReversalOrCancelled) {
          skippedRows++;
          processedRowIds.add(row.id);
          await _logAudit(
            batchId: batchId,
            fileId: file.id,
            rowId: row.id,
            eventType: 'row_skipped_reversal',
            details: {'description': row.rawDescription},
          );
          continue;
        }

        // Skip verified/kept duplicates cleanly.
        if (row.duplicateDecision == 'exclude_verified_duplicate' ||
            row.duplicateDecision == 'keep_existing') {
          excludedDuplicates++;
          skippedRows++;
          processedRowIds.add(row.id);
          await _logAudit(
            batchId: batchId,
            fileId: file.id,
            rowId: row.id,
            eventType: 'row_skipped_duplicate',
            details: {'decision': row.duplicateDecision},
          );
          continue;
        }

        // Block committing unresolved exact/fuzzy duplicates without explicit choice.
        if (row.duplicateStatus != 'none' &&
            row.duplicateDecision != 'import_separate') {
          skippedRows++;
          processedRowIds.add(row.id);
          await _logAudit(
            batchId: batchId,
            fileId: file.id,
            rowId: row.id,
            eventType: 'row_skipped_unresolved_duplicate',
            details: {'duplicateStatus': row.duplicateStatus},
          );
          continue;
        }

        final credit = row.creditMinor ?? 0;
        final debit = row.debitMinor ?? 0;
        final isCredit = credit > 0 && debit == 0;
        final isDebit = debit > 0 && credit == 0;
        if (row.transactionDate == null || (!isCredit && !isDebit)) {
          skippedRows++;
          processedRowIds.add(row.id);
          continue;
        }

        final amountMinor = isCredit ? credit : debit;
        final effectiveClass = StatementClassification.fromWire(
          row.userClassification ?? row.suggestedClassification,
        );

        // Matched transfer pair -> EXACTLY ONE Transfers record!
        // Always honor current effectiveClass over stale transferMatchStatus.
        if (effectiveClass == StatementClassification.internalTransfer &&
            row.transferMatchStatus == 'matched_pair' &&
            row.matchedCounterpartRowId != null) {
          final partnerId = row.matchedCounterpartRowId!;
          final partner = rowById[partnerId];
          String? skipReason;

          if (partner == null) {
            skipReason = 'partner_missing';
          } else if (partner.approvalStatus != 'approved') {
            skipReason = partner.approvalStatus == 'excluded'
                ? 'partner_excluded'
                : 'partner_not_approved';
          } else if (partner.isReversalOrCancelled) {
            skipReason = 'partner_reversal_or_cancelled';
          } else if (partner.duplicateDecision ==
                  'exclude_verified_duplicate' ||
              partner.duplicateDecision == 'keep_existing') {
            skipReason = 'partner_excluded';
          } else if (partner.duplicateStatus != 'none' &&
              partner.duplicateDecision != 'import_separate') {
            skipReason = 'partner_unresolved_duplicate';
          } else if (StatementClassification.fromWire(
                partner.userClassification ?? partner.suggestedClassification,
              ) !=
              StatementClassification.internalTransfer) {
            skipReason = 'stale_classification';
          } else if (partner.transferMatchStatus != 'matched_pair' ||
              partner.matchedCounterpartRowId != row.id) {
            skipReason = 'non_mutual_match';
          } else if (processedRowIds.contains(partner.id)) {
            skipReason = 'partner_already_processed';
          } else {
            final partnerFile = fileById[partner.fileId];
            if (partnerFile == null ||
                partnerFile.selectedAccountId == null ||
                partnerFile.selectedBankId == null ||
                partnerFile.selectedCurrency == null ||
                file.selectedAccountId == null ||
                file.selectedBankId == null ||
                file.selectedCurrency == null) {
              skipReason = 'partner_missing';
            } else if (file.accountIdentityStatus == 'conflict' ||
                file.status == 'blocked_conflict' ||
                partnerFile.accountIdentityStatus == 'conflict' ||
                partnerFile.status == 'blocked_conflict') {
              skipReason = 'account_conflict';
            } else {
              final partnerAccountId = partnerFile.selectedAccountId!;
              final partnerCurrency = CurrencyCode.fromCode(
                partnerFile.selectedCurrency!,
              );
              final partnerCredit = partner.creditMinor ?? 0;
              final partnerDebit = partner.debitMinor ?? 0;
              final partnerIsCredit = partnerCredit > 0 && partnerDebit == 0;
              final partnerIsDebit = partnerDebit > 0 && partnerCredit == 0;
              final partnerAmountMinor = partnerIsCredit
                  ? partnerCredit
                  : (partnerIsDebit ? partnerDebit : 0);

              if (accountId == partnerAccountId) {
                skipReason = 'same_account';
              } else if (currency != partnerCurrency) {
                skipReason = 'currency_mismatch';
              } else if (partner.transactionDate == null) {
                skipReason = 'date_mismatch';
              } else if (!((isDebit && partnerIsCredit) ||
                      (isCredit && partnerIsDebit)) ||
                  amountMinor <= 0 ||
                  partnerAmountMinor != amountMinor) {
                skipReason = 'amount_or_direction_mismatch';
              } else {
                final d1 = DateTime(
                  row.transactionDate!.year,
                  row.transactionDate!.month,
                  row.transactionDate!.day,
                );
                final d2 = DateTime(
                  partner.transactionDate!.year,
                  partner.transactionDate!.month,
                  partner.transactionDate!.day,
                );
                if (d1.difference(d2).inDays.abs() > 2) {
                  skipReason = 'date_mismatch';
                }
              }

              if (skipReason == null) {
                final sourceAccountId = isDebit ? accountId : partnerAccountId;
                final destAccountId = isDebit ? partnerAccountId : accountId;
                final sourceCurrency = isDebit ? currency : partnerCurrency;
                final destCurrency = isDebit ? partnerCurrency : currency;
                final transferDate = isDebit
                    ? row.transactionDate!
                    : partner.transactionDate!;
                final transferDesc = row.rawDescription.isNotEmpty
                    ? row.rawDescription
                    : partner.rawDescription;
                final transferRef = row.referenceId ?? partner.referenceId;

                final transferId = await _db
                    .into(_db.transfers)
                    .insert(
                      TransfersCompanion.insert(
                        sourceAccountId: sourceAccountId,
                        destinationAccountId: destAccountId,
                        sourceAmountMinor: amountMinor,
                        sourceCurrency: sourceCurrency.code,
                        destinationAmountMinor: amountMinor,
                        destinationCurrency: destCurrency.code,
                        description: Value(transferDesc),
                        date: transferDate,
                        notes: Value('statement_import batch#$batchId'),
                        reference: Value(transferRef),
                        createdAt: Value(now),
                        updatedAt: Value(now),
                      ),
                    );

                await (_db.update(
                  _db.statementImportRows,
                )..where((r) => r.id.equals(row.id))).write(
                  StatementImportRowsCompanion(
                    committedTransferId: Value(transferId),
                  ),
                );
                await (_db.update(
                  _db.statementImportRows,
                )..where((r) => r.id.equals(partner.id))).write(
                  StatementImportRowsCompanion(
                    committedTransferId: Value(transferId),
                  ),
                );

                processedRowIds.add(row.id);
                processedRowIds.add(partner.id);
                committedTransfers++;
                continue;
              }
            }
          }

          // Validation failed: never create a Transfers record and never
          // silently convert to income/expense. Do NOT add partner.id to
          // processedRowIds so partner is handled independently on its turn.
          skippedRows++;
          processedRowIds.add(row.id);
          await _logAudit(
            batchId: batchId,
            fileId: file.id,
            rowId: row.id,
            eventType: 'row_skipped_unresolved_transfer_pair',
            details: {
              'reason': skipReason,
              'partnerRowId': partnerId,
              'description': row.rawDescription,
            },
          );
          continue;
        }

        // Unmatched internal transfer candidate:
        // - If user linked a destination account -> insert ONE Transfers record.
        // - Otherwise skip safely (NEVER turn into an ordinary expense/income!).
        if (effectiveClass == StatementClassification.internalTransfer ||
            (row.userClassification == null &&
                row.transferMatchStatus == 'unmatched_candidate')) {
          final linkedAccountId = row.transferDestinationAccountId;
          if (linkedAccountId != null && linkedAccountId != accountId) {
            final destAccount = await _bankAccountRepo.getAccountById(
              linkedAccountId,
            );
            if (destAccount == null || destAccount.currency != currency.code) {
              throw ValidationException(
                'Linked transfer destination account currency mismatch on row ${row.rowIndex}.',
                code: 'currency_mismatch',
              );
            }
            if (destAccount.isArchived) {
              throw ValidationException(
                'Linked transfer destination account is archived on row ${row.rowIndex}.',
                code: 'account_archived',
              );
            }

            final sourceAccountId = isDebit ? accountId : linkedAccountId;
            final destAccountId = isDebit ? linkedAccountId : accountId;

            final transferId = await _db
                .into(_db.transfers)
                .insert(
                  TransfersCompanion.insert(
                    sourceAccountId: sourceAccountId,
                    destinationAccountId: destAccountId,
                    sourceAmountMinor: amountMinor,
                    sourceCurrency: currency.code,
                    destinationAmountMinor: amountMinor,
                    destinationCurrency: currency.code,
                    description: Value(row.rawDescription),
                    date: row.transactionDate!,
                    notes: Value('statement_import batch#$batchId'),
                    reference: Value(row.referenceId),
                    createdAt: Value(now),
                    updatedAt: Value(now),
                  ),
                );

            await (_db.update(
              _db.statementImportRows,
            )..where((r) => r.id.equals(row.id))).write(
              StatementImportRowsCompanion(
                committedTransferId: Value(transferId),
              ),
            );

            processedRowIds.add(row.id);
            committedTransfers++;
            continue;
          }

          skippedRows++;
          processedRowIds.add(row.id);
          await _logAudit(
            batchId: batchId,
            fileId: file.id,
            rowId: row.id,
            eventType: 'row_skipped_unmatched_transfer',
            details: {'description': row.rawDescription},
          );
          continue;
        }

        // Guard against mixed/wrong-currency rows inside a single statement file.
        if (row.currency != null &&
            row.currency!.trim().isNotEmpty &&
            row.currency!.trim().toUpperCase() != currency.code) {
          throw ValidationException(
            'Row ${row.rowIndex} currency (${row.currency}) does not match selected account currency (${currency.code}).',
            code: 'currency_mismatch',
          );
        }

        // Standard income / expense transaction posting.
        final txType = _mapClassificationToTransactionType(
          effectiveClass,
          isCredit: isCredit,
        );
        final dedupeKey =
            fingerprintByRowId[row.id] ??
            _buildDedupeKey(
              row: row,
              accountId: accountId,
              currency: currency,
              amountMinor: amountMinor,
              isCredit: isCredit,
            );

        final txId = await _db
            .into(_db.transactions)
            .insert(
              TransactionsCompanion.insert(
                type: txType,
                accountId: accountId,
                categoryId: Value(row.categoryId),
                amountMinor: amountMinor,
                currency: currency.code,
                description: Value(row.rawDescription),
                date: row.transactionDate!,
                notes: Value(
                  'statement_import batch#$batchId file#${file.id} '
                  '[${effectiveClass.wireValue}]',
                ),
                reference: Value(row.referenceId),
                source: const Value('statement_import'),
                dedupeKey: Value(dedupeKey),
                createdAt: Value(now),
                updatedAt: Value(now),
              ),
            );

        await (_db.update(
          _db.statementImportRows,
        )..where((r) => r.id.equals(row.id))).write(
          StatementImportRowsCompanion(committedTransactionId: Value(txId)),
        );

        processedRowIds.add(row.id);
        committedTransactions++;
      }

      if (testFailureHook != null) {
        await testFailureHook();
      }

      for (final file in files) {
        await (_db.update(
          _db.statementImportFiles,
        )..where((f) => f.id.equals(file.id))).write(
          StatementImportFilesCompanion(
            status: const Value('committed'),
            updatedAt: Value(now),
          ),
        );

        // Update account reconciliation metadata (NEVER modify openingBalanceMinor).
        final accountId = file.selectedAccountId;
        if (accountId != null) {
          await (_db.update(
            _db.accounts,
          )..where((a) => a.id.equals(accountId))).write(
            AccountsCompanion(
              lastStatementBalanceMinor:
                  file.reportedClosingBalanceMinor != null
                  ? Value(file.reportedClosingBalanceMinor)
                  : const Value.absent(),
              lastStatementBalanceDate: file.periodEnd != null
                  ? Value(file.periodEnd)
                  : const Value.absent(),
              lastReconciledAt: Value(now),
              updatedAt: Value(now),
            ),
          );
        }
      }

      await (_db.update(
        _db.statementImportBatches,
      )..where((b) => b.id.equals(batchId))).write(
        StatementImportBatchesCompanion(
          status: const Value('committed'),
          committedRows: Value(committedTransactions + committedTransfers),
          skippedRows: Value(skippedRows),
          updatedAt: Value(now),
        ),
      );

      await _logAudit(
        batchId: batchId,
        eventType: 'batch_committed',
        details: {
          'committedTransactions': committedTransactions,
          'committedTransfers': committedTransfers,
          'excludedDuplicates': excludedDuplicates,
          'skippedRows': skippedRows,
          'reconciledFiles': reconciledFiles,
          'unreconciledOverrideFiles': overrideFiles,
        },
      );
    });

    return StatementCommitSummary(
      batchId: batchId,
      committedTransactions: committedTransactions,
      committedTransfers: committedTransfers,
      excludedDuplicates: excludedDuplicates,
      skippedRows: skippedRows,
      reconciledFiles: reconciledFiles,
      unreconciledOverrideFiles: overrideFiles,
    );
  }

  /// Explicitly adopts a statement file's inferred opening balance onto its
  /// target account ONLY when the user has confirmed doing so.
  Future<void> applyInferredOpeningBalanceIfConfirmed({
    required int fileId,
  }) async {
    final file = await _getFileOrThrow(fileId);
    final batch = await _getBatchOrThrow(file.batchId);
    if (batch.status == 'cancelled' || batch.status == 'rolled_back') {
      throw ValidationException(
        'Cannot apply opening balance from a ${batch.status} import batch.',
        code: 'batch_not_editable',
      );
    }
    final accountId = file.selectedAccountId;
    if (accountId == null) {
      throw const ValidationException(
        'File must be mapped to an account before applying an opening balance.',
      );
    }
    if (file.openingBalanceProvenance != 'inferred_from_oldest_row' ||
        file.reportedOpeningBalanceMinor == null) {
      throw const ValidationException(
        'File does not have an inferred opening balance available to apply.',
      );
    }

    final account = await _bankAccountRepo.getAccountById(accountId);
    if (account == null) {
      throw ValidationException('Account not found (id=$accountId).');
    }

    final now = DateTime.now();
    await _db.transaction(() async {
      await (_db.update(
        _db.accounts,
      )..where((a) => a.id.equals(accountId))).write(
        AccountsCompanion(
          openingBalanceMinor: Value(file.reportedOpeningBalanceMinor!),
          openingBalanceDate: Value(
            file.inferredOpeningBalanceDate ?? file.periodStart,
          ),
          openingBalanceSource: const Value('inferred_statement'),
          updatedAt: Value(now),
        ),
      );

      await _logAudit(
        batchId: file.batchId,
        fileId: file.id,
        eventType: 'inferred_opening_balance_applied',
        details: {
          'accountId': accountId,
          'previousOpeningBalanceMinor': account.openingBalanceMinor,
          'appliedOpeningBalanceMinor': file.reportedOpeningBalanceMinor,
          'inferredOpeningBalanceDate':
              (file.inferredOpeningBalanceDate ?? file.periodStart)
                  ?.toIso8601String(),
        },
      );
    });
  }

  /// Atomically rolls back a committed import batch, refusing safely if any
  /// committed transaction is linked to a debt payment or receipt attachment.
  Future<void> rollbackCommittedBatch(
    int batchId, {
    required String reason,
  }) async {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw const ValidationException(
        'An explicit reason is required to roll back a committed import batch.',
      );
    }

    await _db.transaction(() async {
      final batch = await _getBatchOrThrow(batchId);
      if (batch.status != 'committed') {
        throw ValidationException(
          'Only committed import batches can be rolled back (status=${batch.status}).',
        );
      }

      final files = await (_db.select(
        _db.statementImportFiles,
      )..where((f) => f.batchId.equals(batchId))).get();
      final fileIds = files.map((f) => f.id).toList();
      final rows = fileIds.isEmpty
          ? const <StatementImportRow>[]
          : await (_db.select(
              _db.statementImportRows,
            )..where((r) => r.fileId.isIn(fileIds))).get();

      final txIds = rows
          .map((r) => r.committedTransactionId)
          .whereType<int>()
          .toSet()
          .toList();
      final transferIds = rows
          .map((r) => r.committedTransferId)
          .whereType<int>()
          .toSet()
          .toList();

      if (txIds.isNotEmpty) {
        final linkedDebtPayments = await (_db.select(
          _db.debtPayments,
        )..where((p) => p.cashTransactionId.isIn(txIds))).get();
        if (linkedDebtPayments.isNotEmpty) {
          throw ProtectedEntityException(
            'Cannot roll back batch #$batchId because ${linkedDebtPayments.length} '
            'committed transaction(s) are linked to debt payments.',
            code: 'linked_debt_payment',
          );
        }

        final linkedReceipts = await (_db.select(
          _db.receiptAttachments,
        )..where((r) => r.transactionId.isIn(txIds))).get();
        if (linkedReceipts.isNotEmpty) {
          throw ProtectedEntityException(
            'Cannot roll back batch #$batchId because ${linkedReceipts.length} '
            'committed transaction(s) are linked to receipt attachments.',
            code: 'linked_receipt_attachment',
          );
        }
      }

      // Clear links on staged rows (both this batch's committed links and any
      // duplicateExistingTxId references in other batches) before deletion.
      if (fileIds.isNotEmpty) {
        await (_db.update(
          _db.statementImportRows,
        )..where((r) => r.fileId.isIn(fileIds))).write(
          const StatementImportRowsCompanion(
            committedTransactionId: Value(null),
            committedTransferId: Value(null),
          ),
        );
      }

      if (txIds.isNotEmpty) {
        await (_db.update(
          _db.statementImportRows,
        )..where((r) => r.duplicateExistingTxId.isIn(txIds))).write(
          const StatementImportRowsCompanion(
            duplicateExistingTxId: Value(null),
          ),
        );
        await (_db.delete(
          _db.transactions,
        )..where((t) => t.id.isIn(txIds))).go();
      }

      if (transferIds.isNotEmpty) {
        await (_db.delete(
          _db.transfers,
        )..where((t) => t.id.isIn(transferIds))).go();
      }

      final now = DateTime.now();
      for (final file in files) {
        await (_db.update(
          _db.statementImportFiles,
        )..where((f) => f.id.equals(file.id))).write(
          StatementImportFilesCompanion(
            rolledBackAt: Value(now),
            updatedAt: Value(now),
          ),
        );
      }

      await (_db.update(
        _db.statementImportBatches,
      )..where((b) => b.id.equals(batchId))).write(
        StatementImportBatchesCompanion(
          status: const Value('rolled_back'),
          updatedAt: Value(now),
        ),
      );

      await _logAudit(
        batchId: batchId,
        eventType: 'batch_rolled_back',
        details: {
          'reason': trimmedReason,
          'deletedTransactions': txIds.length,
          'deletedTransfers': transferIds.length,
        },
      );
    });
  }

  String _mapClassificationToTransactionType(
    StatementClassification classification, {
    required bool isCredit,
  }) {
    // Always preserve the statement's actual cash-flow direction so a credit
    // (e.g. "Consulting Fee" or fee refund) can never be flipped to an expense,
    // and a debit (e.g. interest charged) can never be flipped to income.
    return isCredit ? 'income' : 'expense';
  }

  ({bool isUncertain, String? reason}) _clearMissingCurrencyReason({
    required bool isUncertain,
    required String? reason,
  }) {
    if (!isUncertain) return (isUncertain: false, reason: reason);
    if (reason == null || reason.trim().isEmpty) {
      return (isUncertain: true, reason: reason);
    }
    final parts = reason
        .split(';')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty && p != 'missing_currency')
        .toList();
    if (parts.isEmpty) {
      return (isUncertain: false, reason: null);
    }
    return (isUncertain: true, reason: parts.join('; '));
  }

  String _buildDedupeKey({
    required StatementImportRow row,
    required int accountId,
    required CurrencyCode currency,
    required int amountMinor,
    required bool isCredit,
    int occurrenceIndex = 0,
  }) {
    final signed = isCredit ? amountMinor : -amountMinor;
    final desc = row.normalizedDescription.isNotEmpty
        ? row.normalizedDescription
        : row.rawDescription;
    return StatementDuplicateDetector.buildCompositeFingerprint(
      accountId: accountId,
      currency: currency.code,
      date: row.transactionDate,
      reference: row.referenceId,
      signedAmountMinor: signed,
      description: desc,
      runningBalanceMinor: row.runningBalanceMinor,
      occurrenceIndex: occurrenceIndex,
    );
  }

  // ---------------------------------------------------------------------------
  // Queries & Watchers
  // ---------------------------------------------------------------------------

  Stream<List<StatementImportBatche>> watchBatches() {
    return (_db.select(
      _db.statementImportBatches,
    )..orderBy([(b) => OrderingTerm.desc(b.createdAt)])).watch();
  }

  Future<List<StatementImportBatche>> getBatches() {
    return (_db.select(
      _db.statementImportBatches,
    )..orderBy([(b) => OrderingTerm.desc(b.createdAt)])).get();
  }

  Future<List<StatementImportAuditLog>> getAuditLogs(int batchId) {
    return (_db.select(_db.statementImportAuditLogs)
          ..where((l) => l.batchId.equals(batchId))
          ..orderBy([(l) => OrderingTerm.desc(l.createdAt)]))
        .get();
  }

  Future<StatementImportBatchDetail> getBatchDetail(int batchId) async {
    final batch = await _getBatchOrThrow(batchId);
    final files =
        await (_db.select(_db.statementImportFiles)
              ..where((f) => f.batchId.equals(batchId))
              ..orderBy([(f) => OrderingTerm.asc(f.id)]))
            .get();
    final banks = await _db.select(_db.banks).get();
    final accounts = await _db.select(_db.accounts).get();
    final bankById = {for (final b in banks) b.id: b};
    final accountById = {for (final a in accounts) a.id: a};

    final fileIds = files.map((f) => f.id).toList();
    final allRows = fileIds.isEmpty
        ? const <StatementImportRow>[]
        : await (_db.select(_db.statementImportRows)
                ..where((r) => r.fileId.isIn(fileIds))
                ..orderBy([(r) => OrderingTerm.asc(r.rowIndex)]))
              .get();
    final recs = fileIds.isEmpty
        ? const <StatementReconciliationResult>[]
        : await (_db.select(
            _db.statementReconciliationResults,
          )..where((r) => r.fileId.isIn(fileIds))).get();
    final recByFileId = {for (final r in recs) r.fileId: r};

    final rowsByFile = <int, List<StatementImportRow>>{};
    for (final r in allRows) {
      rowsByFile.putIfAbsent(r.fileId, () => []).add(r);
    }

    final fileDetails = <StatementImportFileDetail>[];
    final blockingReasons = <String>[];
    var conflictFilesCount = 0;
    var discrepancyFilesCount = 0;

    for (final file in files) {
      final rec = recByFileId[file.id];
      final rows = rowsByFile[file.id] ?? const [];
      fileDetails.add(
        StatementImportFileDetail(
          file: file,
          rows: rows,
          reconciliation: rec,
          bank: file.selectedBankId != null
              ? bankById[file.selectedBankId!]
              : null,
          account: file.selectedAccountId != null
              ? accountById[file.selectedAccountId!]
              : null,
        ),
      );

      if (file.selectedAccountId == null ||
          file.accountIdentityStatus == 'unmapped') {
        blockingReasons.add(
          'File "${file.fileName}" requires bank & account mapping.',
        );
      }
      if (file.accountIdentityStatus == 'conflict' ||
          file.status == 'blocked_conflict') {
        conflictFilesCount++;
        blockingReasons.add(
          'File "${file.fileName}" has an account identifier or currency conflict.',
        );
      }
      if (rec != null && rec.status == 'discrepancy') {
        discrepancyFilesCount++;
        blockingReasons.add(
          'File "${file.fileName}" has a balance discrepancy (${rec.differenceMinor} minor units).',
        );
      }
    }

    var incomeCount = 0;
    var expenseCount = 0;
    var unmatchedTransferCount = 0;
    var subscriptionCount = 0;
    var recurringCount = 0;
    var debtRepaymentCount = 0;
    var uncertainCount = 0;
    var duplicateCount = 0;
    var newTxCount = 0;

    final matchedPairKeys = <String>{};
    final matchedTransferPairs = <TransferMatchPair>[];
    final rowById = {for (final r in allRows) r.id: r};
    final fileById = {for (final f in files) f.id: f};

    for (final row in allRows) {
      if (row.isUncertain) uncertainCount++;
      if (row.duplicateStatus != 'none') duplicateCount++;

      if (row.transferMatchStatus == 'matched_pair' &&
          row.matchedCounterpartRowId != null) {
        final a = row.id;
        final b = row.matchedCounterpartRowId!;
        final key = a < b ? '$a:$b' : '$b:$a';
        if (matchedPairKeys.add(key)) {
          final partner = rowById[b];
          final fileA = fileById[row.fileId];
          final fileB = partner != null ? fileById[partner.fileId] : null;
          if (partner != null &&
              fileA?.selectedAccountId != null &&
              fileB?.selectedAccountId != null &&
              fileA?.selectedCurrency != null) {
            final isDebit = (row.debitMinor ?? 0) > 0;
            final amount = isDebit
                ? (row.debitMinor ?? 0)
                : (row.creditMinor ?? 0);
            matchedTransferPairs.add(
              TransferMatchPair(
                debitRowId: isDebit ? row.id : partner.id,
                creditRowId: isDebit ? partner.id : row.id,
                sourceAccountId: isDebit
                    ? fileA!.selectedAccountId!
                    : fileB!.selectedAccountId!,
                destinationAccountId: isDebit
                    ? fileB!.selectedAccountId!
                    : fileA!.selectedAccountId!,
                amountMinor: amount,
                currency: CurrencyCode.fromCode(fileA!.selectedCurrency!),
                confidence: 0.9,
                reason: 'Matched staged transfer pair',
              ),
            );
          }
        }
        continue;
      }

      if (row.transferMatchStatus == 'unmatched_candidate') {
        unmatchedTransferCount++;
        continue;
      }

      if (row.approvalStatus == 'excluded' || row.isReversalOrCancelled) {
        continue;
      }

      final cls = StatementClassification.fromWire(
        row.userClassification ?? row.suggestedClassification,
      );
      switch (cls) {
        case StatementClassification.income:
        case StatementClassification.refund:
        case StatementClassification.interest:
        case StatementClassification.cashDeposit:
          incomeCount++;
          newTxCount++;
          break;
        case StatementClassification.recurringIncome:
          incomeCount++;
          recurringCount++;
          newTxCount++;
          break;
        case StatementClassification.expense:
        case StatementClassification.bankFee:
        case StatementClassification.cashWithdrawal:
          expenseCount++;
          newTxCount++;
          break;
        case StatementClassification.recurringExpense:
          expenseCount++;
          recurringCount++;
          newTxCount++;
          break;
        case StatementClassification.subscriptionPayment:
          expenseCount++;
          subscriptionCount++;
          newTxCount++;
          break;
        case StatementClassification.debtRepaymentCandidate:
          expenseCount++;
          debtRepaymentCount++;
          newTxCount++;
          break;
        case StatementClassification.externalTransfer:
          if ((row.creditMinor ?? 0) > 0) {
            incomeCount++;
          } else {
            expenseCount++;
          }
          newTxCount++;
          break;
        case StatementClassification.internalTransfer:
          unmatchedTransferCount++;
          break;
        case StatementClassification.unclassified:
          break;
      }
    }

    final readiness = _validateBatchRowsReadyForCommit(
      files: files,
      rows: allRows,
      accountsById: accountById,
    );
    final blockingUnresolvedTransfers = readiness.unresolvedTransfers
        .where((e) => e.reason != 'transfer_pending_review')
        .toList();
    if (blockingUnresolvedTransfers.isNotEmpty) {
      final reasons = blockingUnresolvedTransfers
          .map((e) => e.reason)
          .toSet()
          .join(', ');
      blockingReasons.add(
        '${blockingUnresolvedTransfers.length} unresolved internal transfer row(s) ($reasons).',
      );
    }

    final preview = ImportPreviewSummary(
      batchId: batchId,
      totalFiles: files.length,
      totalRows: allRows.length,
      newTransactionsCount: newTxCount,
      incomeCandidatesCount: incomeCount,
      expenseCandidatesCount: expenseCount,
      matchedTransferPairsCount: matchedTransferPairs.length,
      unmatchedTransferCandidatesCount: unmatchedTransferCount,
      subscriptionCandidatesCount: subscriptionCount,
      recurringCandidatesCount: recurringCount,
      debtRepaymentCandidatesCount: debtRepaymentCount,
      uncertainRowsCount: uncertainCount,
      duplicateCandidatesCount: duplicateCount,
      conflictFilesCount: conflictFilesCount,
      discrepancyFilesCount: discrepancyFilesCount,
      unresolvedInternalTransfersCount: readiness.unresolvedTransfers.length,
      pendingReviewRowsCount: readiness.pendingReviewRows.length,
      canCommitNormally: blockingReasons.isEmpty && files.isNotEmpty,
      blockingReasons: blockingReasons,
    );

    final auditLogs = await getAuditLogs(batchId);

    return StatementImportBatchDetail(
      batch: batch,
      files: fileDetails,
      auditLogs: auditLogs,
      preview: preview,
      matchedTransferPairs: matchedTransferPairs,
    );
  }

  Future<List<UnmatchedTransferCandidate>>
  getUnmatchedTransferCandidates() async {
    final rows = await (_db.select(
      _db.statementImportRows,
    )..where((r) => r.transferMatchStatus.equals('unmatched_candidate'))).get();
    if (rows.isEmpty) return const [];

    final fileIds = rows.map((r) => r.fileId).toSet().toList();
    final files = await (_db.select(
      _db.statementImportFiles,
    )..where((f) => f.id.isIn(fileIds))).get();
    final fileById = {for (final f in files) f.id: f};

    final batchIds = files.map((f) => f.batchId).toSet().toList();
    final batches = batchIds.isEmpty
        ? const <StatementImportBatche>[]
        : await (_db.select(
            _db.statementImportBatches,
          )..where((b) => b.id.isIn(batchIds))).get();
    final batchStatusById = {for (final b in batches) b.id: b.status};

    final banks = await _db.select(_db.banks).get();
    final accounts = await _db.select(_db.accounts).get();
    final bankById = {for (final b in banks) b.id: b};
    final accountById = {for (final a in accounts) a.id: a};

    return rows.where((r) => fileById.containsKey(r.fileId)).map((r) {
      final file = fileById[r.fileId]!;
      final acc = file.selectedAccountId != null
          ? accountById[file.selectedAccountId!]
          : null;
      final bank = file.selectedBankId != null
          ? bankById[file.selectedBankId!]
          : null;
      return UnmatchedTransferCandidate(
        row: r,
        file: file,
        batchStatus: batchStatusById[file.batchId] ?? 'staging',
        sourceAccount: acc,
        sourceBank: bank,
      );
    }).toList();
  }

  // ---------------------------------------------------------------------------
  // Internal Helpers
  // ---------------------------------------------------------------------------

  Future<void> _recomputeFileReconciliation(int fileId) async {
    final file = await _getFileOrThrow(fileId);
    final rows = await (_db.select(
      _db.statementImportRows,
    )..where((r) => r.fileId.equals(fileId))).get();
    final existingRec = await (_db.select(
      _db.statementReconciliationResults,
    )..where((r) => r.fileId.equals(fileId))).getSingleOrNull();

    int? priorBalance;
    if (file.selectedAccountId != null) {
      priorBalance = await _bankAccountRepo.computeAccountBalanceMinor(
        file.selectedAccountId!,
      );
    }

    final summary = _reconciler.reconcile(
      file: file,
      rows: rows,
      priorConfirmedAccountBalanceMinor: priorBalance,
      preserveOverride: true,
      existingOverrideConfirmed:
          existingRec?.exceptionalOverrideConfirmed ?? false,
      existingOverrideReason: existingRec?.exceptionalOverrideReason,
    );

    await (_db.delete(
      _db.statementReconciliationResults,
    )..where((r) => r.fileId.equals(fileId))).go();

    await _db
        .into(_db.statementReconciliationResults)
        .insert(
          StatementReconciliationResultsCompanion.insert(
            fileId: file.id,
            reportedOpeningMinor: Value(summary.reportedOpeningMinor),
            reportedClosingMinor: Value(summary.reportedClosingMinor),
            totalCreditsMinor: Value(summary.totalCreditsMinor),
            totalDebitsMinor: Value(summary.totalDebitsMinor),
            expectedClosingMinor: Value(summary.expectedClosingMinor),
            differenceMinor: Value(summary.differenceMinor),
            accountPeriodExpectedMinor: Value(
              summary.accountPeriodExpectedMinor,
            ),
            status: Value(summary.status),
            suspiciousRowIndicesJson: Value(
              jsonEncode(summary.suspiciousRowIndices),
            ),
            diagnosticNotes: Value(summary.diagnosticNotes),
            exceptionalOverrideConfirmed: Value(
              summary.exceptionalOverrideConfirmed,
            ),
            exceptionalOverrideReason: Value(summary.exceptionalOverrideReason),
            computedAt: Value(DateTime.now()),
          ),
        );
  }

  Future<List<String>> _buildOwnAccountHints() async {
    final accounts = await _db.select(_db.accounts).get();
    final hints = <String>[];
    for (final a in accounts) {
      if (a.maskedAccountNumber != null &&
          a.maskedAccountNumber!.trim().isNotEmpty) {
        hints.add(a.maskedAccountNumber!.trim());
      }
      if (a.accountIdentifier != null &&
          a.accountIdentifier!.trim().isNotEmpty) {
        hints.add(a.accountIdentifier!.trim());
      }
      if (a.name.trim().isNotEmpty) {
        hints.add(a.name.trim());
      }
    }
    return hints;
  }

  Future<void> _refreshBatchCounts(int batchId) async {
    final files = await (_db.select(
      _db.statementImportFiles,
    )..where((f) => f.batchId.equals(batchId))).get();
    final fileIds = files.map((f) => f.id).toList();
    final rowCount = fileIds.isEmpty
        ? 0
        : (await (_db.select(
            _db.statementImportRows,
          )..where((r) => r.fileId.isIn(fileIds))).get()).length;

    await (_db.update(
      _db.statementImportBatches,
    )..where((b) => b.id.equals(batchId))).write(
      StatementImportBatchesCompanion(
        totalFiles: Value(files.length),
        totalRows: Value(rowCount),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> _logAudit({
    required int batchId,
    int? fileId,
    int? rowId,
    required String eventType,
    Map<String, dynamic> details = const {},
  }) async {
    await _db
        .into(_db.statementImportAuditLogs)
        .insert(
          StatementImportAuditLogsCompanion.insert(
            batchId: batchId,
            fileId: Value(fileId),
            rowId: Value(rowId),
            eventType: eventType,
            detailsJson: Value(jsonEncode(details)),
            createdAt: Value(DateTime.now()),
          ),
        );
  }

  Future<StatementImportBatche> _getBatchOrThrow(int batchId) async {
    final batch = await (_db.select(
      _db.statementImportBatches,
    )..where((b) => b.id.equals(batchId))).getSingleOrNull();
    if (batch == null) {
      throw ValidationException(
        'Statement import batch not found (id=$batchId).',
      );
    }
    return batch;
  }

  Future<StatementImportFile> _getFileOrThrow(int fileId) async {
    final file = await (_db.select(
      _db.statementImportFiles,
    )..where((f) => f.id.equals(fileId))).getSingleOrNull();
    if (file == null) {
      throw ValidationException(
        'Statement import file not found (id=$fileId).',
      );
    }
    return file;
  }

  Future<StatementImportRow> _getRowOrThrow(int rowId) async {
    final row = await (_db.select(
      _db.statementImportRows,
    )..where((r) => r.id.equals(rowId))).getSingleOrNull();
    if (row == null) {
      throw ValidationException('Statement import row not found (id=$rowId).');
    }
    return row;
  }

  List<String> _decodeHeaders(String rawHeadersJson) {
    try {
      final decoded = jsonDecode(rawHeadersJson);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).toList();
      }
    } catch (_) {}
    return const [];
  }

  List<String> _reconstructRawCellsList(
    String rawRowJson,
    List<String> headers,
  ) {
    try {
      final decoded = jsonDecode(rawRowJson);
      if (decoded is Map) {
        if (headers.isNotEmpty) {
          return headers.map((h) => decoded[h]?.toString() ?? '').toList();
        }
        return decoded.values.map((v) => v?.toString() ?? '').toList();
      }
      if (decoded is List) {
        return decoded.map((e) => e?.toString() ?? '').toList();
      }
    } catch (_) {}
    return const [];
  }

  ParsedStatementSection _reparseSection({
    required StatementImportFile file,
    required ParsedStatementSection existingSection,
    required ColumnMappingConfig mapping,
  }) {
    final AbstractStatementParser? matchingParser = _findParserByName(
      file.parserName,
    );
    if (matchingParser != null) {
      return matchingParser.reparseWithMapping(
        existingSection: existingSection,
        mapping: mapping,
      );
    }

    // Fallback self-contained remapping directly from raw cells.
    final rows = <ParsedStatementRow>[];
    for (var i = 0; i < existingSection.rawDataRows.length; i++) {
      final cells = existingSection.rawDataRows[i];
      String cellAt(int? col) => (col != null && col >= 0 && col < cells.length)
          ? cells[col].trim()
          : '';

      final dateStr = cellAt(mapping.dateColumn);
      final postingStr = cellAt(mapping.postingDateColumn);
      final desc = cellAt(mapping.descriptionColumn);
      final ref = cellAt(mapping.referenceColumn);
      final counterparty = cellAt(mapping.counterpartyColumn);
      final currStr = cellAt(mapping.currencyColumn);
      final runningStr = cellAt(mapping.runningBalanceColumn);

      int? creditMinor;
      int? debitMinor;

      if (mapping.creditColumn != null || mapping.debitColumn != null) {
        final cRaw = cellAt(mapping.creditColumn);
        final dRaw = cellAt(mapping.debitColumn);
        if (cRaw.isNotEmpty) {
          creditMinor = MoneyFormatter.parseToMinor(
            cRaw,
            allowNegative: true,
          )?.abs();
        }
        if (dRaw.isNotEmpty) {
          debitMinor = MoneyFormatter.parseToMinor(
            dRaw,
            allowNegative: true,
          )?.abs();
        }
      } else if (mapping.signedAmountColumn != null) {
        final signedRaw = cellAt(mapping.signedAmountColumn);
        final parsed = MoneyFormatter.parseToMinor(
          signedRaw,
          allowNegative: true,
        );
        if (parsed != null) {
          final dirStr = cellAt(mapping.directionColumn).toLowerCase();
          if (dirStr.contains('c') ||
              dirStr.contains('alacak') ||
              dirStr.contains('credit') ||
              dirStr.contains('giri')) {
            creditMinor = parsed.abs();
          } else if (dirStr.contains('d') ||
              dirStr.contains('borç') ||
              dirStr.contains('borc') ||
              dirStr.contains('debit') ||
              dirStr.contains('çıkı')) {
            debitMinor = parsed.abs();
          } else if (parsed >= 0) {
            creditMinor = parsed;
          } else {
            debitMinor = parsed.abs();
          }
        }
      }

      final txDate = _parseFlexibleDate(dateStr);
      final postingDate = _parseFlexibleDate(postingStr);
      final runningMinor = runningStr.isNotEmpty
          ? MoneyFormatter.parseToMinor(runningStr, allowNegative: true)
          : null;
      final currency =
          CurrencyCode.tryParse(currStr) ??
          mapping.defaultCurrency ??
          existingSection.detectedCurrency;

      final rawMap = <String, String>{};
      for (var c = 0; c < existingSection.headers.length; c++) {
        rawMap[existingSection.headers[c]] = c < cells.length ? cells[c] : '';
      }

      rows.add(
        ParsedStatementRow(
          rowIndex: i,
          transactionDate: txDate,
          postingDate: postingDate,
          rawDescription: desc,
          normalizedDescription: StatementClassifier.normalizeForMatch(desc),
          referenceId: ref.isEmpty ? null : ref,
          counterparty: counterparty.isEmpty ? null : counterparty,
          creditMinor: creditMinor,
          debitMinor: debitMinor,
          currency: currency,
          runningBalanceMinor: runningMinor,
          rawCells: rawMap,
          isUncertain:
              txDate == null ||
              ((creditMinor ?? 0) == 0 && (debitMinor ?? 0) == 0) ||
              ((creditMinor ?? 0) > 0 && (debitMinor ?? 0) > 0),
        ),
      );
    }

    return ParsedStatementSection(
      sectionLabel: existingSection.sectionLabel,
      detectedAccountIdentifier: existingSection.detectedAccountIdentifier,
      detectedCurrency:
          existingSection.detectedCurrency ?? mapping.defaultCurrency,
      periodStart: existingSection.periodStart,
      periodEnd: existingSection.periodEnd,
      reportedOpeningBalanceMinor: existingSection.reportedOpeningBalanceMinor,
      reportedClosingBalanceMinor: existingSection.reportedClosingBalanceMinor,
      headers: existingSection.headers,
      rawDataRows: existingSection.rawDataRows,
      rows: rows,
      columnMapping: mapping,
    );
  }

  AbstractStatementParser? _findParserByName(String name) {
    try {
      for (final parser in _parserRegistry.parsers) {
        if (parser.parserName == name) return parser;
      }
    } catch (_) {}
    return null;
  }

  DateTime? _parseFlexibleDate(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final iso = DateTime.tryParse(trimmed);
    if (iso != null) return DateTime(iso.year, iso.month, iso.day);

    final match = RegExp(
      r'^(\d{1,2})[./-](\d{1,2})[./-](\d{2,4})',
    ).firstMatch(trimmed);
    if (match != null) {
      final d = int.parse(match.group(1)!);
      final m = int.parse(match.group(2)!);
      var y = int.parse(match.group(3)!);
      if (y < 100) y += 2000;
      if (m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return DateTime(y, m, d);
      }
    }
    return null;
  }
}
