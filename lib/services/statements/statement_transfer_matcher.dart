import '../../core/currency.dart';
import '../../core/statements/statement_models.dart';
import '../../data/database/app_database.dart';
import 'statement_classifier.dart';

/// Staged row enriched with its file's exact selected account & currency.
class StagedTransferRowContext {
  const StagedTransferRowContext({
    required this.row,
    required this.accountId,
    required this.currency,
    this.accountName,
    this.maskedAccountNumber,
    this.accountIdentifier,
  });

  final StatementImportRow row;
  final int accountId;
  final CurrencyCode currency;
  final String? accountName;
  final String? maskedAccountNumber;
  final String? accountIdentifier;
}

/// Output of matching internal transfers across staged statement files.
class TransferMatchingResult {
  const TransferMatchingResult({
    required this.matchedPairs,
    required this.unmatchedCandidateRowIds,
  });

  final List<TransferMatchPair> matchedPairs;
  final List<int> unmatchedCandidateRowIds;
}

/// Cross-account 1-to-1 greedy best-score internal transfer matcher.
///
/// Ensures matching debit/credit legs between owned accounts become ONE
/// [Transfers] record instead of inflating income and expenses.
class StatementTransferMatcher {
  const StatementTransferMatcher();

  TransferMatchingResult matchTransfers({
    required List<StagedTransferRowContext> contexts,
    Map<int, Account> accountsById = const {},
  }) {
    final debits = <StagedTransferRowContext>[];
    final credits = <StagedTransferRowContext>[];

    for (final ctx in contexts) {
      if (ctx.row.isReversalOrCancelled || ctx.row.isUncertain) continue;
      if (ctx.row.transactionDate == null) continue;
      if (_isExcludedByUserClassification(ctx.row)) continue;
      final effectiveClass = StatementClassification.fromWire(
        ctx.row.userClassification ?? ctx.row.suggestedClassification,
      );
      if (effectiveClass == StatementClassification.bankFee) continue;
      final c = ctx.row.creditMinor ?? 0;
      final d = ctx.row.debitMinor ?? 0;
      if (d > 0 && c == 0) {
        debits.add(ctx);
      } else if (c > 0 && d == 0) {
        credits.add(ctx);
      }
    }

    final candidates = <_ScoredPair>[];

    for (final debitCtx in debits) {
      final debitRow = debitCtx.row;
      final debitAmount = debitRow.debitMinor ?? 0;
      final debitDate = debitRow.transactionDate!;
      final debitRef = StatementClassifier.normalizeReference(
        debitRow.referenceId,
      );

      for (final creditCtx in credits) {
        // Must be different owned accounts.
        if (debitCtx.accountId == creditCtx.accountId) continue;

        final creditRow = creditCtx.row;
        final creditAmount = creditRow.creditMinor ?? 0;
        final creditDate = creditRow.transactionDate!;

        // Exact same minor amount & currency.
        if (debitAmount != creditAmount || debitAmount <= 0) continue;
        if (debitCtx.currency != creditCtx.currency) continue;

        // Date within ±2 calendar days.
        final dayDiff = DateTime(debitDate.year, debitDate.month, debitDate.day)
            .difference(
              DateTime(creditDate.year, creditDate.month, creditDate.day),
            )
            .inDays
            .abs();
        if (dayDiff > 2) continue;

        final creditRef = StatementClassifier.normalizeReference(
          creditRow.referenceId,
        );
        final sameRef =
            debitRef.isNotEmpty &&
            creditRef.isNotEmpty &&
            debitRef == creditRef;

        final debitLooksInternal = _looksLikeInternalTransfer(debitRow);
        final creditLooksInternal = _looksLikeInternalTransfer(creditRow);
        final bothLookInternal = debitLooksInternal && creditLooksInternal;

        final destAccount = accountsById[creditCtx.accountId];
        final srcAccount = accountsById[debitCtx.accountId];
        final referencesCounterpart =
            _referencesAccount(
              debitRow,
              creditCtx.accountName ?? destAccount?.name,
              creditCtx.maskedAccountNumber ?? destAccount?.maskedAccountNumber,
              creditCtx.accountIdentifier ?? destAccount?.accountIdentifier,
            ) ||
            _referencesAccount(
              creditRow,
              debitCtx.accountName ?? srcAccount?.name,
              debitCtx.maskedAccountNumber ?? srcAccount?.maskedAccountNumber,
              debitCtx.accountIdentifier ?? srcAccount?.accountIdentifier,
            );

        // Require either:
        //  - identical reference ID (same Fiş No / transfer ref),
        //  - explicit cross-reference to the counterpart owned account, OR
        //  - both legs explicitly classified/described as internal transfers (e.g. Virman).
        // Two unrelated external HAVALE/EFT/FAST rows with different refs and
        // no counterpart reference must NOT be falsely paired just because they
        // share a round amount within ±2 days.
        if (!sameRef && !bothLookInternal && !referencesCounterpart) {
          continue;
        }

        double score;
        String reason;
        if (sameRef) {
          score = 1.0 - (dayDiff * 0.02);
          reason =
              'Matching reference ($debitRef), exact amount, '
              'and ${dayDiff}d date difference';
        } else if (referencesCounterpart) {
          score = 0.90 - (dayDiff * 0.04);
          reason =
              'Account identifier/name cross-reference, exact amount, '
              'and ${dayDiff}d date difference';
        } else {
          score = 0.78 - (dayDiff * 0.05);
          reason =
              'Both legs appear to be internal transfers with exact amount '
              'and ${dayDiff}d date difference';
        }

        candidates.add(
          _ScoredPair(
            pair: TransferMatchPair(
              debitRowId: debitRow.id,
              creditRowId: creditRow.id,
              sourceAccountId: debitCtx.accountId,
              destinationAccountId: creditCtx.accountId,
              amountMinor: debitAmount,
              currency: debitCtx.currency,
              confidence: score.clamp(0.5, 1.0),
              reason: reason,
            ),
            score: score,
            dayDiff: dayDiff,
          ),
        );
      }
    }

    // Greedy 1-to-1 best-score assignment (no row matched twice).
    candidates.sort((a, b) {
      final scoreCmp = b.score.compareTo(a.score);
      if (scoreCmp != 0) return scoreCmp;
      final dayCmp = a.dayDiff.compareTo(b.dayDiff);
      if (dayCmp != 0) return dayCmp;
      final debitCmp = a.pair.debitRowId.compareTo(b.pair.debitRowId);
      if (debitCmp != 0) return debitCmp;
      return a.pair.creditRowId.compareTo(b.pair.creditRowId);
    });

    final usedDebitIds = <int>{};
    final usedCreditIds = <int>{};
    final matched = <TransferMatchPair>[];

    for (final candidate in candidates) {
      if (usedDebitIds.contains(candidate.pair.debitRowId)) continue;
      if (usedCreditIds.contains(candidate.pair.creditRowId)) continue;
      usedDebitIds.add(candidate.pair.debitRowId);
      usedCreditIds.add(candidate.pair.creditRowId);
      matched.add(candidate.pair);
    }

    final unmatched = <int>[];
    for (final ctx in contexts) {
      final row = ctx.row;
      if (row.isReversalOrCancelled || row.isUncertain) continue;
      if (usedDebitIds.contains(row.id) || usedCreditIds.contains(row.id)) {
        continue;
      }
      if (_isExcludedByUserClassification(row)) continue;

      final effectiveClass = StatementClassification.fromWire(
        row.userClassification ?? row.suggestedClassification,
      );
      if (effectiveClass == StatementClassification.bankFee) continue;
      if (effectiveClass == StatementClassification.internalTransfer ||
          _mentionsOtherOwnedAccount(ctx, contexts, accountsById)) {
        unmatched.add(row.id);
      }
    }

    return TransferMatchingResult(
      matchedPairs: matched,
      unmatchedCandidateRowIds: unmatched,
    );
  }

  /// Returns true when the user explicitly reclassified [row] to anything
  /// other than [StatementClassification.internalTransfer].
  bool _isExcludedByUserClassification(StatementImportRow row) {
    if (row.userClassification == null) return false;
    final userClass = StatementClassification.fromWire(row.userClassification);
    return userClass != StatementClassification.internalTransfer;
  }

  bool _looksLikeInternalTransfer(StatementImportRow row) {
    if (_isExcludedByUserClassification(row)) return false;
    final effectiveClass = StatementClassification.fromWire(
      row.userClassification ?? row.suggestedClassification,
    );
    if (effectiveClass == StatementClassification.internalTransfer) {
      return true;
    }
    final norm = StatementClassifier.normalizeForMatch(
      '${row.rawDescription} ${row.counterparty ?? ''}',
    );
    return norm.contains('virman') ||
        norm.contains('kendi hesap') ||
        norm.contains('hesaplar arasi') ||
        norm.contains('internal transfer') ||
        norm.contains('تحويل بين حسابات');
  }

  bool _looksLikeTransfer(StatementImportRow row) {
    final effectiveClass = StatementClassification.fromWire(
      row.userClassification ?? row.suggestedClassification,
    );
    if (effectiveClass == StatementClassification.internalTransfer ||
        effectiveClass == StatementClassification.externalTransfer) {
      return true;
    }
    final norm = StatementClassifier.normalizeForMatch(
      '${row.rawDescription} ${row.counterparty ?? ''}',
    );
    return norm.contains('virman') ||
        norm.contains('havale') ||
        norm.contains('eft') ||
        norm.contains('fast') ||
        norm.contains('transfer') ||
        norm.contains('iban') ||
        norm.contains('kendi hesap') ||
        norm.contains('hesaplar arasi') ||
        norm.contains('تحويل');
  }

  bool _referencesAccount(
    StatementImportRow row,
    String? accountName,
    String? maskedNumber,
    String? identifier,
  ) {
    final combined = '${row.rawDescription} ${row.counterparty ?? ''}';
    final rawDigits = StatementClassifier.extractDigits(combined);
    final norm = StatementClassifier.normalizeForMatch(combined);

    for (final number in [maskedNumber, identifier]) {
      final digits = StatementClassifier.extractDigits(number);
      if (digits.length >= 4) {
        final tail4 = digits.substring(digits.length - 4);
        if (rawDigits.contains(tail4)) return true;
      }
    }

    if (accountName != null) {
      final accTailDigits = StatementClassifier.extractDigits(accountName);
      if (accTailDigits.length >= 4) {
        final tail4 = accTailDigits.substring(accTailDigits.length - 4);
        if (rawDigits.contains(tail4)) return true;
      }

      final normName = StatementClassifier.normalizeForMatch(accountName);
      if (normName.length >= 5 && norm.contains(normName)) {
        return true;
      }
    }

    return false;
  }

  bool _mentionsOtherOwnedAccount(
    StagedTransferRowContext ctx,
    List<StagedTransferRowContext> allContexts,
    Map<int, Account> accountsById,
  ) {
    if (!_looksLikeTransfer(ctx.row)) return false;

    final otherAccounts = <int, Account>{...accountsById};
    for (final other in allContexts) {
      if (other.accountId == ctx.accountId) continue;
      final acc = otherAccounts[other.accountId];
      if (_referencesAccount(
        ctx.row,
        other.accountName ?? acc?.name,
        other.maskedAccountNumber ?? acc?.maskedAccountNumber,
        other.accountIdentifier ?? acc?.accountIdentifier,
      )) {
        return true;
      }
    }

    for (final entry in accountsById.entries) {
      if (entry.key == ctx.accountId) continue;
      final acc = entry.value;
      if (_referencesAccount(
        ctx.row,
        acc.name,
        acc.maskedAccountNumber,
        acc.accountIdentifier,
      )) {
        return true;
      }
    }

    return false;
  }
}

class _ScoredPair {
  const _ScoredPair({
    required this.pair,
    required this.score,
    required this.dayDiff,
  });

  final TransferMatchPair pair;
  final double score;
  final int dayDiff;
}
