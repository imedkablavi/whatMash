import 'dart:convert';

import '../currency.dart';

/// All 14 supported statement transaction classifications.
enum StatementClassification {
  income('income'),
  expense('expense'),
  internalTransfer('internal_transfer'),
  externalTransfer('external_transfer'),
  subscriptionPayment('subscription_payment'),
  recurringIncome('recurring_income'),
  recurringExpense('recurring_expense'),
  debtRepaymentCandidate('debt_repayment_candidate'),
  refund('refund'),
  bankFee('bank_fee'),
  interest('interest'),
  cashWithdrawal('cash_withdrawal'),
  cashDeposit('cash_deposit'),
  unclassified('unclassified');

  const StatementClassification(this.wireValue);

  final String wireValue;

  static StatementClassification fromWire(String? value) {
    for (final c in StatementClassification.values) {
      if (c.wireValue == value) return c;
    }
    return StatementClassification.unclassified;
  }

  /// True for classifications that should NOT automatically be treated as
  /// ordinary spending or income without explicit confirmation/matching.
  bool get requiresExtraReview => switch (this) {
    StatementClassification.internalTransfer => true,
    StatementClassification.debtRepaymentCandidate => true,
    StatementClassification.unclassified => true,
    _ => false,
  };
}

/// User-configurable column mapping for unknown CSV/Excel bank statement layouts.
class ColumnMappingConfig {
  const ColumnMappingConfig({
    this.dateColumn,
    this.postingDateColumn,
    this.descriptionColumn,
    this.referenceColumn,
    this.counterpartyColumn,
    this.creditColumn,
    this.debitColumn,
    this.signedAmountColumn,
    this.directionColumn,
    this.currencyColumn,
    this.runningBalanceColumn,
    this.headerRowIndex = 0,
    this.decimalSeparator,
    this.defaultCurrency,
  });

  final int? dateColumn;
  final int? postingDateColumn;
  final int? descriptionColumn;
  final int? referenceColumn;
  final int? counterpartyColumn;
  final int? creditColumn;
  final int? debitColumn;
  final int? signedAmountColumn;
  final int? directionColumn;
  final int? currencyColumn;
  final int? runningBalanceColumn;
  final int headerRowIndex;
  final String? decimalSeparator;
  final CurrencyCode? defaultCurrency;

  Map<String, dynamic> toJson() => {
    'dateColumn': dateColumn,
    'postingDateColumn': postingDateColumn,
    'descriptionColumn': descriptionColumn,
    'referenceColumn': referenceColumn,
    'counterpartyColumn': counterpartyColumn,
    'creditColumn': creditColumn,
    'debitColumn': debitColumn,
    'signedAmountColumn': signedAmountColumn,
    'directionColumn': directionColumn,
    'currencyColumn': currencyColumn,
    'runningBalanceColumn': runningBalanceColumn,
    'headerRowIndex': headerRowIndex,
    'decimalSeparator': decimalSeparator,
    'defaultCurrency': defaultCurrency?.code,
  };

  String toJsonString() => jsonEncode(toJson());

  factory ColumnMappingConfig.fromJson(Map<String, dynamic> json) {
    return ColumnMappingConfig(
      dateColumn: (json['dateColumn'] as num?)?.toInt(),
      postingDateColumn: (json['postingDateColumn'] as num?)?.toInt(),
      descriptionColumn: (json['descriptionColumn'] as num?)?.toInt(),
      referenceColumn: (json['referenceColumn'] as num?)?.toInt(),
      counterpartyColumn: (json['counterpartyColumn'] as num?)?.toInt(),
      creditColumn: (json['creditColumn'] as num?)?.toInt(),
      debitColumn: (json['debitColumn'] as num?)?.toInt(),
      signedAmountColumn: (json['signedAmountColumn'] as num?)?.toInt(),
      directionColumn: (json['directionColumn'] as num?)?.toInt(),
      currencyColumn: (json['currencyColumn'] as num?)?.toInt(),
      runningBalanceColumn: (json['runningBalanceColumn'] as num?)?.toInt(),
      headerRowIndex: (json['headerRowIndex'] as num?)?.toInt() ?? 0,
      decimalSeparator: json['decimalSeparator']?.toString(),
      defaultCurrency: CurrencyCode.tryParse(
        json['defaultCurrency']?.toString(),
      ),
    );
  }
}

/// One parsed statement row preserved alongside its original raw cell values.
class ParsedStatementRow {
  const ParsedStatementRow({
    required this.rowIndex,
    this.transactionDate,
    this.postingDate,
    required this.rawDescription,
    required this.normalizedDescription,
    this.referenceId,
    this.counterparty,
    this.creditMinor,
    this.debitMinor,
    this.currency,
    this.runningBalanceMinor,
    required this.rawCells,
    this.isUncertain = false,
    this.uncertaintyReason,
  });

  final int rowIndex;
  final DateTime? transactionDate;
  final DateTime? postingDate;
  final String rawDescription;
  final String normalizedDescription;
  final String? referenceId;
  final String? counterparty;
  final int? creditMinor;
  final int? debitMinor;
  final CurrencyCode? currency;
  final int? runningBalanceMinor;
  final Map<String, String> rawCells;
  final bool isUncertain;
  final String? uncertaintyReason;

  String get rawRowJson => jsonEncode(rawCells);

  bool get isCredit => (creditMinor ?? 0) > 0 && (debitMinor ?? 0) == 0;
  bool get isDebit => (debitMinor ?? 0) > 0 && (creditMinor ?? 0) == 0;
}

/// A single account section inside a statement file (supports multi-account documents).
class ParsedStatementSection {
  const ParsedStatementSection({
    this.sectionLabel,
    this.detectedAccountIdentifier,
    this.detectedCurrency,
    this.periodStart,
    this.periodEnd,
    this.reportedOpeningBalanceMinor,
    this.reportedClosingBalanceMinor,
    this.openingBalanceProvenance,
    this.inferredOpeningBalanceDate,
    this.chainMismatchCount = 0,
    required this.headers,
    required this.rawDataRows,
    required this.rows,
    this.columnMapping,
    this.warnings = const [],
  });

  final String? sectionLabel;
  final String? detectedAccountIdentifier;
  final CurrencyCode? detectedCurrency;
  final DateTime? periodStart;
  final DateTime? periodEnd;
  final int? reportedOpeningBalanceMinor;
  final int? reportedClosingBalanceMinor;

  /// One of: explicit_statement, inferred_from_oldest_row, unavailable
  final String? openingBalanceProvenance;
  final DateTime? inferredOpeningBalanceDate;
  final int chainMismatchCount;
  final List<String> headers;
  final List<List<String>> rawDataRows;
  final List<ParsedStatementRow> rows;
  final ColumnMappingConfig? columnMapping;
  final List<String> warnings;
}

/// Full output returned by an [AbstractStatementParser].
class ParsedStatementResult {
  const ParsedStatementResult({
    required this.parserName,
    required this.fileFormat,
    required this.confidence,
    required this.sections,
    this.detectedBankName,
    this.unsupportedFields = const [],
    this.warnings = const [],
    this.requiresManualMapping = false,
    this.isAmbiguousMultiAccount = false,
  });

  final String parserName;

  /// One of: csv, xlsx, xls, pdf_text, pdf_scanned
  final String fileFormat;

  /// 0.0 (unrecognized) to 1.0 (verified bank-specific layout).
  final double confidence;
  final List<ParsedStatementSection> sections;
  final String? detectedBankName;
  final List<String> unsupportedFields;
  final List<String> warnings;
  final bool requiresManualMapping;
  final bool isAmbiguousMultiAccount;

  int get totalRowCount =>
      sections.fold<int>(0, (sum, s) => sum + s.rows.length);
}

class DuplicateComparisonItem {
  const DuplicateComparisonItem({
    required this.stagedRowId,
    required this.existingTransactionId,
    required this.matchType,
    required this.existingDate,
    required this.existingAmountMinor,
    required this.existingCurrency,
    required this.existingDescription,
    required this.existingReference,
    required this.existingType,
    required this.importedDate,
    required this.importedAmountMinor,
    required this.importedCurrency,
    required this.importedDescription,
    required this.importedReference,
    required this.similarityScore,
  });

  final int stagedRowId;
  final int existingTransactionId;

  /// One of: exact_reference, fuzzy_candidate
  final String matchType;
  final DateTime existingDate;
  final int existingAmountMinor;
  final CurrencyCode existingCurrency;
  final String existingDescription;
  final String? existingReference;
  final String existingType;
  final DateTime? importedDate;
  final int importedAmountMinor;
  final CurrencyCode? importedCurrency;
  final String importedDescription;
  final String? importedReference;
  final double similarityScore;
}

class TransferMatchPair {
  const TransferMatchPair({
    required this.debitRowId,
    required this.creditRowId,
    required this.sourceAccountId,
    required this.destinationAccountId,
    required this.amountMinor,
    required this.currency,
    required this.confidence,
    required this.reason,
  });

  final int debitRowId;
  final int creditRowId;
  final int sourceAccountId;
  final int destinationAccountId;
  final int amountMinor;
  final CurrencyCode currency;
  final double confidence;
  final String reason;
}

class ReconciliationSummary {
  const ReconciliationSummary({
    required this.fileId,
    this.reportedOpeningMinor,
    this.reportedClosingMinor,
    required this.totalCreditsMinor,
    required this.totalDebitsMinor,
    this.expectedClosingMinor,
    this.differenceMinor,
    this.accountPeriodExpectedMinor,
    required this.status,
    this.suspiciousRowIndices = const [],
    this.diagnosticNotes = '',
    this.exceptionalOverrideConfirmed = false,
    this.exceptionalOverrideReason,
  });

  final int fileId;
  final int? reportedOpeningMinor;
  final int? reportedClosingMinor;
  final int totalCreditsMinor;
  final int totalDebitsMinor;
  final int? expectedClosingMinor;
  final int? differenceMinor;
  final int? accountPeriodExpectedMinor;

  /// One of: reconciled, discrepancy, unavailable, exceptional_override
  final String status;
  final List<int> suspiciousRowIndices;
  final String diagnosticNotes;
  final bool exceptionalOverrideConfirmed;
  final String? exceptionalOverrideReason;

  bool get blocksNormalCommit => status == 'discrepancy';
}

class RecurringPatternSuggestion {
  const RecurringPatternSuggestion({
    required this.description,
    required this.normalizedKey,
    required this.suggestedKind,
    required this.amountMinor,
    required this.currency,
    required this.estimatedFrequency,
    required this.occurrenceDates,
    required this.accountId,
    this.categoryId,
    this.isSubscriptionCandidate = false,
    this.isTransferCandidate = false,
  });

  final String description;
  final String normalizedKey;

  /// One of: recurring_income, recurring_expense, subscription, transfer
  final String suggestedKind;
  final int amountMinor;
  final CurrencyCode currency;

  /// One of: weekly, biweekly, monthly, custom
  final String estimatedFrequency;
  final List<DateTime> occurrenceDates;
  final int accountId;
  final int? categoryId;
  final bool isSubscriptionCandidate;
  final bool isTransferCandidate;
}

class ImportPreviewSummary {
  const ImportPreviewSummary({
    required this.batchId,
    required this.totalFiles,
    required this.totalRows,
    required this.newTransactionsCount,
    required this.incomeCandidatesCount,
    required this.expenseCandidatesCount,
    required this.matchedTransferPairsCount,
    required this.unmatchedTransferCandidatesCount,
    required this.subscriptionCandidatesCount,
    required this.recurringCandidatesCount,
    required this.debtRepaymentCandidatesCount,
    required this.uncertainRowsCount,
    required this.duplicateCandidatesCount,
    required this.conflictFilesCount,
    required this.discrepancyFilesCount,
    required this.canCommitNormally,
    this.unresolvedInternalTransfersCount = 0,
    this.pendingReviewRowsCount = 0,
    this.blockingReasons = const [],
  });

  final int batchId;
  final int totalFiles;
  final int totalRows;
  final int newTransactionsCount;
  final int incomeCandidatesCount;
  final int expenseCandidatesCount;
  final int matchedTransferPairsCount;
  final int unmatchedTransferCandidatesCount;
  final int subscriptionCandidatesCount;
  final int recurringCandidatesCount;
  final int debtRepaymentCandidatesCount;
  final int uncertainRowsCount;
  final int duplicateCandidatesCount;
  final int conflictFilesCount;
  final int discrepancyFilesCount;
  final int unresolvedInternalTransfersCount;
  final int pendingReviewRowsCount;
  final bool canCommitNormally;
  final List<String> blockingReasons;
}

class StatementCommitSummary {
  const StatementCommitSummary({
    required this.batchId,
    required this.committedTransactions,
    required this.committedTransfers,
    required this.excludedDuplicates,
    required this.skippedRows,
    required this.reconciledFiles,
    required this.unreconciledOverrideFiles,
  });

  final int batchId;
  final int committedTransactions;
  final int committedTransfers;
  final int excludedDuplicates;
  final int skippedRows;
  final int reconciledFiles;
  final int unreconciledOverrideFiles;
}
