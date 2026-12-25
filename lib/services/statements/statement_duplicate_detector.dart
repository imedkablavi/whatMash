import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto;

import '../../core/currency.dart';
import '../../core/statements/statement_models.dart';
import '../../data/database/app_database.dart';
import 'statement_classifier.dart';

/// Read-only duplicate detector comparing staged statement rows against
/// existing [Transactions] and [Transfers] on the EXACT selected account.
///
/// Never deletes, overwrites, or merges existing records.
class StatementDuplicateDetector {
  const StatementDuplicateDetector();

  /// Computes the base deterministic composite fingerprint (without occurrence
  /// index) for an account-scoped statement row.
  static String buildBaseFingerprint({
    required int accountId,
    required String currency,
    required DateTime? date,
    required String? reference,
    required int signedAmountMinor,
    required String description,
    int? runningBalanceMinor,
  }) {
    final datePart = date != null
        ? '${date.year.toString().padLeft(4, '0')}-'
              '${date.month.toString().padLeft(2, '0')}-'
              '${date.day.toString().padLeft(2, '0')}'
        : 'nodate';
    final refPart = StatementClassifier.normalizeReference(reference);
    final descPart = StatementClassifier.normalizeForMatch(description);
    final balPart = runningBalanceMinor?.toString() ?? 'nobal';
    return 'stmt:a$accountId:${currency.toUpperCase()}:$datePart:$refPart:'
        '$signedAmountMinor:$descPart:$balPart';
  }

  /// Computes the final deterministic composite dedupe key (including
  /// [occurrenceIndex] for identical rows within the same file/batch).
  static String buildCompositeFingerprint({
    required int accountId,
    required String currency,
    required DateTime? date,
    required String? reference,
    required int signedAmountMinor,
    required String description,
    int? runningBalanceMinor,
    int occurrenceIndex = 0,
  }) {
    final base = buildBaseFingerprint(
      accountId: accountId,
      currency: currency,
      date: date,
      reference: reference,
      signedAmountMinor: signedAmountMinor,
      description: description,
      runningBalanceMinor: runningBalanceMinor,
    );
    final raw = '$base:#$occurrenceIndex';
    return 'stmt_${crypto.sha256.convert(utf8.encode(raw)).toString().substring(0, 24)}';
  }

  /// Computes deterministic `row.id -> compositeFingerprint` keys for a list
  /// of rows belonging to the same account/file, ordered by `rowIndex`.
  static Map<int, String> buildRowFingerprints({
    required int accountId,
    required String fallbackCurrency,
    required List<StatementImportRow> rows,
  }) {
    final sorted = [...rows]..sort((a, b) => a.rowIndex.compareTo(b.rowIndex));
    final seenBaseCounts = <String, int>{};
    final result = <int, String>{};

    for (final row in sorted) {
      final c = row.creditMinor ?? 0;
      final d = row.debitMinor ?? 0;
      final signed = (c > 0 && d == 0) ? c : ((d > 0 && c == 0) ? -d : 0);
      final currency = (row.currency != null && row.currency!.isNotEmpty)
          ? row.currency!
          : fallbackCurrency;
      final desc = row.normalizedDescription.isNotEmpty
          ? row.normalizedDescription
          : row.rawDescription;

      final base = buildBaseFingerprint(
        accountId: accountId,
        currency: currency,
        date: row.transactionDate,
        reference: row.referenceId,
        signedAmountMinor: signed,
        description: desc,
        runningBalanceMinor: row.runningBalanceMinor,
      );
      final occ = seenBaseCounts[base] ?? 0;
      seenBaseCounts[base] = occ + 1;

      final raw = '$base:#$occ';
      result[row.id] =
          'stmt_${crypto.sha256.convert(utf8.encode(raw)).toString().substring(0, 24)}';
    }

    return result;
  }

  /// Returns all detected duplicate comparison items (exact reference and
  /// fuzzy candidates) for [stagedRows] belonging to [accountId].
  List<DuplicateComparisonItem> detectDuplicates({
    required int accountId,
    required List<StatementImportRow> stagedRows,
    required List<Transaction> existingTransactions,
    List<Transfer> existingTransfers = const [],
  }) {
    final accountTxs = existingTransactions
        .where((t) => t.accountId == accountId && !t.isVoided)
        .toList();

    final accountTransfers = existingTransfers
        .where(
          (tr) =>
              tr.sourceAccountId == accountId ||
              tr.destinationAccountId == accountId,
        )
        .toList();

    final sortedRows = [...stagedRows]
      ..sort((a, b) => a.rowIndex.compareTo(b.rowIndex));
    final rowFingerprints = buildRowFingerprints(
      accountId: accountId,
      fallbackCurrency: '',
      rows: sortedRows,
    );

    final results = <DuplicateComparisonItem>[];

    for (final row in sortedRows) {
      final rowAmount = _effectiveAmountMinor(row);
      if (rowAmount <= 0) continue;

      final rowCurrency = CurrencyCode.tryParse(row.currency);
      if (rowCurrency == null) continue;

      final isCredit = (row.creditMinor ?? 0) > 0 && (row.debitMinor ?? 0) == 0;
      final isDebit = (row.debitMinor ?? 0) > 0 && (row.creditMinor ?? 0) == 0;
      if (!isCredit && !isDebit) continue;

      final rowRef = StatementClassifier.normalizeReference(row.referenceId);
      final rowNormDesc = StatementClassifier.normalizeForMatch(
        row.normalizedDescription.isNotEmpty
            ? row.normalizedDescription
            : row.rawDescription,
      );
      final rowFp = rowFingerprints[row.id];

      DuplicateComparisonItem? bestMatch;

      // 1. Check existing Transactions on the exact selected account.
      for (final tx in accountTxs) {
        if (tx.currency != rowCurrency.code) continue;
        if (tx.amountMinor != rowAmount) continue;

        final txRef = StatementClassifier.normalizeReference(tx.reference);
        final txDedupe = tx.dedupeKey ?? '';

        // Tier 1a: Exact composite fingerprint match (idempotent re-import).
        if (rowFp != null && txDedupe.isNotEmpty && txDedupe == rowFp) {
          bestMatch = DuplicateComparisonItem(
            stagedRowId: row.id,
            existingTransactionId: tx.id,
            matchType: 'exact_reference',
            existingDate: tx.date,
            existingAmountMinor: tx.amountMinor,
            existingCurrency: rowCurrency,
            existingDescription: tx.description,
            existingReference: tx.reference,
            existingType: tx.type,
            importedDate: row.transactionDate,
            importedAmountMinor: rowAmount,
            importedCurrency: rowCurrency,
            importedDescription: row.rawDescription,
            importedReference: row.referenceId,
            similarityScore: 1.0,
          );
          break;
        }

        final txIsCredit = tx.type == 'income' || tx.type == 'debt_collection';
        final txIsDebit = tx.type == 'expense' || tx.type == 'debt_repayment';
        final directionMatches =
            (isCredit && txIsCredit) || (isDebit && txIsDebit);

        // Tier 1b: Manual transaction (source != 'statement_import') with
        // matching reference + exact amount + currency + direction.
        // Imported statement transactions MUST NOT match on bare Fiş No alone
        // because legitimate fee/BSMV/message rows share a Fiş No.
        if (directionMatches &&
            tx.source != 'statement_import' &&
            rowRef.isNotEmpty &&
            txRef.isNotEmpty &&
            txRef == rowRef) {
          bestMatch = DuplicateComparisonItem(
            stagedRowId: row.id,
            existingTransactionId: tx.id,
            matchType: 'exact_reference',
            existingDate: tx.date,
            existingAmountMinor: tx.amountMinor,
            existingCurrency: rowCurrency,
            existingDescription: tx.description,
            existingReference: tx.reference,
            existingType: tx.type,
            importedDate: row.transactionDate,
            importedAmountMinor: rowAmount,
            importedCurrency: rowCurrency,
            importedDescription: row.rawDescription,
            importedReference: row.referenceId,
            similarityScore: 1.0,
          );
          break;
        }

        // Tier 1c: Legacy imported transaction without composite dedupeKey.
        final txNormDesc = StatementClassifier.normalizeForMatch(
          tx.description,
        );
        if (directionMatches &&
            tx.source == 'statement_import' &&
            !txDedupe.startsWith('stmt_') &&
            rowRef.isNotEmpty &&
            txRef.isNotEmpty &&
            txRef == rowRef &&
            _withinDays(row.transactionDate, tx.date, 0) &&
            txNormDesc == rowNormDesc) {
          bestMatch = DuplicateComparisonItem(
            stagedRowId: row.id,
            existingTransactionId: tx.id,
            matchType: 'exact_reference',
            existingDate: tx.date,
            existingAmountMinor: tx.amountMinor,
            existingCurrency: rowCurrency,
            existingDescription: tx.description,
            existingReference: tx.reference,
            existingType: tx.type,
            importedDate: row.transactionDate,
            importedAmountMinor: rowAmount,
            importedCurrency: rowCurrency,
            importedDescription: row.rawDescription,
            importedReference: row.referenceId,
            similarityScore: 1.0,
          );
          break;
        }

        // Tier 2: Fuzzy candidate — exact amount + currency + direction + ±1 day + desc similarity >= 0.45.
        if (!directionMatches) continue;
        if (!_withinDays(row.transactionDate, tx.date, 1)) continue;

        final sim = computeDescriptionSimilarity(rowNormDesc, txNormDesc);
        if (sim >= 0.45) {
          final clampedSim = math.min(0.99, sim);
          if (bestMatch == null ||
              (bestMatch.matchType != 'exact_reference' &&
                  clampedSim > bestMatch.similarityScore)) {
            bestMatch = DuplicateComparisonItem(
              stagedRowId: row.id,
              existingTransactionId: tx.id,
              matchType: 'fuzzy_candidate',
              existingDate: tx.date,
              existingAmountMinor: tx.amountMinor,
              existingCurrency: rowCurrency,
              existingDescription: tx.description,
              existingReference: tx.reference,
              existingType: tx.type,
              importedDate: row.transactionDate,
              importedAmountMinor: rowAmount,
              importedCurrency: rowCurrency,
              importedDescription: row.rawDescription,
              importedReference: row.referenceId,
              similarityScore: clampedSim,
            );
          }
        }
      }

      // 2. Also check existing Transfers on the exact selected account.
      // Only check when no exact_reference transaction match was already found.
      if (bestMatch == null || bestMatch.matchType != 'exact_reference') {
        for (final tr in accountTransfers) {
          final isIncoming = tr.destinationAccountId == accountId;
          final trAmount = isIncoming
              ? tr.destinationAmountMinor
              : tr.sourceAmountMinor;
          final trCurrency = isIncoming
              ? tr.destinationCurrency
              : tr.sourceCurrency;

          if (trCurrency != rowCurrency.code) continue;
          if (trAmount != rowAmount) continue;

          final trRef = StatementClassifier.normalizeReference(tr.reference);
          final directionMatches =
              (isCredit && isIncoming) || (isDebit && !isIncoming);
          final trNormDesc = StatementClassifier.normalizeForMatch(
            tr.description,
          );
          final isImportedTransfer = (tr.notes ?? '').startsWith(
            'statement_import',
          );
          final rowClass = StatementClassification.fromWire(
            row.userClassification ?? row.suggestedClassification,
          );
          final isRowBankFee = rowClass == StatementClassification.bankFee;
          final isTransferLegOrSameDesc =
              rowClass == StatementClassification.internalTransfer ||
              rowClass == StatementClassification.externalTransfer ||
              trNormDesc == rowNormDesc;

          // Exact reference match against existing transfer.
          // Fee rows sharing a Fiş No must NEVER falsely match a Transfer.
          // For imported transfers, match either leg of the same transfer
          // (whose debit/credit descriptions may name the opposite account)
          // by requiring exact account, direction, amount, currency, same date,
          // exact reference, and transfer classification or matching description.
          if (!isRowBankFee &&
              directionMatches &&
              rowRef.isNotEmpty &&
              trRef.isNotEmpty &&
              trRef == rowRef &&
              (!isImportedTransfer ||
                  (_withinDays(row.transactionDate, tr.date, 0) &&
                      isTransferLegOrSameDesc))) {
            bestMatch = DuplicateComparisonItem(
              stagedRowId: row.id,
              existingTransactionId:
                  -tr.id, // negative ID signals Transfer record
              matchType: 'exact_reference',
              existingDate: tr.date,
              existingAmountMinor: trAmount,
              existingCurrency: rowCurrency,
              existingDescription: tr.description,
              existingReference: tr.reference,
              existingType: isIncoming ? 'transfer_in' : 'transfer_out',
              importedDate: row.transactionDate,
              importedAmountMinor: rowAmount,
              importedCurrency: rowCurrency,
              importedDescription: row.rawDescription,
              importedReference: row.referenceId,
              similarityScore: 1.0,
            );
            break;
          }

          // Direction must match for fuzzy candidate.
          if (!directionMatches) continue;
          if (!_withinDays(row.transactionDate, tr.date, 1)) continue;

          final sim = computeDescriptionSimilarity(rowNormDesc, trNormDesc);
          if (sim >= 0.45) {
            final clampedSim = math.min(0.99, sim);
            if (bestMatch == null || clampedSim > bestMatch.similarityScore) {
              bestMatch = DuplicateComparisonItem(
                stagedRowId: row.id,
                existingTransactionId: -tr.id,
                matchType: 'fuzzy_candidate',
                existingDate: tr.date,
                existingAmountMinor: trAmount,
                existingCurrency: rowCurrency,
                existingDescription: tr.description,
                existingReference: tr.reference,
                existingType: isIncoming ? 'transfer_in' : 'transfer_out',
                importedDate: row.transactionDate,
                importedAmountMinor: rowAmount,
                importedCurrency: rowCurrency,
                importedDescription: row.rawDescription,
                importedReference: row.referenceId,
                similarityScore: clampedSim,
              );
            }
          }
        }
      }

      if (bestMatch != null) {
        results.add(bestMatch);
      }
    }

    return results;
  }

  /// Computes normalized token Jaccard similarity (with exact-match shortcut)
  /// between two already-normalized description strings.
  static double computeDescriptionSimilarity(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    if (a == b) return 0.99;

    final tokensA = _significantTokens(a);
    final tokensB = _significantTokens(b);
    if (tokensA.isEmpty || tokensB.isEmpty) return 0.0;

    final intersection = tokensA.intersection(tokensB).length;
    final union = tokensA.union(tokensB).length;
    if (union == 0) return 0.0;
    return intersection / union;
  }

  static Set<String> _significantTokens(String normalized) {
    return normalized
        .split(' ')
        .map((t) => t.trim())
        .where((t) => t.length >= 2)
        .toSet();
  }

  static int _effectiveAmountMinor(StatementImportRow row) {
    final c = row.creditMinor ?? 0;
    final d = row.debitMinor ?? 0;
    if (c > 0 && d == 0) return c;
    if (d > 0 && c == 0) return d;
    return 0;
  }

  static bool _withinDays(DateTime? a, DateTime b, int maxDays) {
    if (a == null) return false;
    final da = DateTime(a.year, a.month, a.day);
    final db = DateTime(b.year, b.month, b.day);
    return da.difference(db).inDays.abs() <= maxDays;
  }
}
