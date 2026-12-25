import '../../core/currency.dart';
import '../../core/statements/statement_models.dart';
import '../../data/database/app_database.dart';
import 'statement_classifier.dart';

/// Read-only recurring pattern & subscription candidate detector.
///
/// Produces suggestions ONLY — never writes into `recurring_*` or
/// `subscriptions` tables automatically.
class RecurringPatternDetector {
  const RecurringPatternDetector();

  /// Detects recurring patterns from staged rows (and optionally recent
  /// confirmed transactions on the same accounts).
  List<RecurringPatternSuggestion> detectSuggestions({
    required List<
      ({StatementImportRow row, int accountId, CurrencyCode currency})
    >
    stagedRows,
    List<Transaction> existingTransactions = const [],
  }) {
    final observations = <_Observation>[];

    for (final entry in stagedRows) {
      final row = entry.row;
      if (row.isReversalOrCancelled || row.isUncertain) continue;
      if (row.approvalStatus == 'excluded') continue;
      final date = row.transactionDate;
      if (date == null) continue;

      final credit = row.creditMinor ?? 0;
      final debit = row.debitMinor ?? 0;
      final isCredit = credit > 0 && debit == 0;
      final isDebit = debit > 0 && credit == 0;
      if (!isCredit && !isDebit) continue;

      final amount = isCredit ? credit : debit;
      final stem = _descriptionStem(
        row.normalizedDescription.isNotEmpty
            ? row.normalizedDescription
            : row.rawDescription,
      );
      if (stem.isEmpty) continue;

      final effectiveClass = StatementClassification.fromWire(
        row.userClassification ?? row.suggestedClassification,
      );

      observations.add(
        _Observation(
          accountId: entry.accountId,
          currency: entry.currency,
          isCredit: isCredit,
          amountMinor: amount,
          date: DateTime(date.year, date.month, date.day),
          description: row.rawDescription.trim().isNotEmpty
              ? row.rawDescription.trim()
              : stem,
          stem: stem,
          classification: effectiveClass,
          categoryId: row.categoryId,
        ),
      );
    }

    for (final tx in existingTransactions) {
      final currency = CurrencyCode.tryParse(tx.currency);
      if (currency == null) continue;
      if (tx.amountMinor <= 0) continue;

      final isCredit = tx.type == 'income';
      final isDebit = tx.type == 'expense';
      if (!isCredit && !isDebit) continue;

      final stem = _descriptionStem(tx.description);
      if (stem.isEmpty) continue;

      observations.add(
        _Observation(
          accountId: tx.accountId,
          currency: currency,
          isCredit: isCredit,
          amountMinor: tx.amountMinor,
          date: DateTime(tx.date.year, tx.date.month, tx.date.day),
          description: tx.description.trim().isNotEmpty
              ? tx.description.trim()
              : stem,
          stem: stem,
          classification: isCredit
              ? StatementClassification.income
              : StatementClassification.expense,
          categoryId: tx.categoryId,
        ),
      );
    }

    // Group by accountId + currency + direction + normalized description stem.
    final groups = <String, List<_Observation>>{};
    for (final obs in observations) {
      final key =
          '${obs.accountId}|${obs.currency.code}|${obs.isCredit ? 'in' : 'out'}|${obs.stem}';
      groups.putIfAbsent(key, () => []).add(obs);
    }

    final suggestions = <RecurringPatternSuggestion>[];

    for (final entry in groups.entries) {
      final items = entry.value..sort((a, b) => a.date.compareTo(b.date));

      // Deduplicate same-day identical observations (e.g. staged row already imported).
      final uniqueByDate = <_Observation>[];
      for (final item in items) {
        if (uniqueByDate.isNotEmpty &&
            uniqueByDate.last.date == item.date &&
            uniqueByDate.last.amountMinor == item.amountMinor) {
          continue;
        }
        uniqueByDate.add(item);
      }

      if (uniqueByDate.length < 2) continue;

      // Cluster by approximate amount (±5% or exact).
      final clusters = _clusterByAmount(uniqueByDate);
      for (final cluster in clusters) {
        if (cluster.length < 2) continue;

        final intervals = <int>[];
        for (var i = 1; i < cluster.length; i++) {
          final diff = cluster[i].date.difference(cluster[i - 1].date).inDays;
          if (diff > 0) intervals.add(diff);
        }
        if (intervals.isEmpty) continue;

        final frequency = _estimateFrequency(intervals);
        if (frequency == null) continue;

        // Require regular cadence; avoid noisy 2-point matches with irregular gaps.
        if (!_intervalsConsistent(intervals, frequency)) continue;

        final representative = cluster.last;
        final kindInfo = _determineSuggestedKind(representative, cluster);

        suggestions.add(
          RecurringPatternSuggestion(
            description: representative.description,
            normalizedKey: entry.key,
            suggestedKind: kindInfo.kind,
            amountMinor: representative.amountMinor,
            currency: representative.currency,
            estimatedFrequency: frequency,
            occurrenceDates: cluster.map((c) => c.date).toList(),
            accountId: representative.accountId,
            categoryId: representative.categoryId,
            isSubscriptionCandidate: kindInfo.isSubscription,
            isTransferCandidate: kindInfo.isTransfer,
          ),
        );
      }
    }

    suggestions.sort((a, b) {
      final countCmp = b.occurrenceDates.length.compareTo(
        a.occurrenceDates.length,
      );
      if (countCmp != 0) return countCmp;
      return a.description.toLowerCase().compareTo(b.description.toLowerCase());
    });

    return suggestions;
  }

  String _descriptionStem(String raw) {
    final norm = StatementClassifier.normalizeForMatch(raw);
    if (norm.isEmpty) return '';

    // Remove isolated numeric tokens (months, dates, reference fragments).
    final tokens = norm
        .split(' ')
        .where((t) => t.isNotEmpty && !RegExp(r'^[0-9]+$').hasMatch(t))
        .where((t) => t.length >= 2)
        .take(4)
        .toList();

    return tokens.join(' ');
  }

  List<List<_Observation>> _clusterByAmount(List<_Observation> items) {
    final clusters = <List<_Observation>>[];

    for (final item in items) {
      var placed = false;
      for (final cluster in clusters) {
        final anchor = cluster.first.amountMinor;
        final diff = (item.amountMinor - anchor).abs();
        // Exact match OR within ±5% (integer-safe: diff * 100 <= anchor * 5).
        if (diff == 0 || diff * 100 <= anchor * 5) {
          cluster.add(item);
          placed = true;
          break;
        }
      }
      if (!placed) {
        clusters.add([item]);
      }
    }

    return clusters;
  }

  String? _estimateFrequency(List<int> intervals) {
    final sorted = [...intervals]..sort();
    final median = sorted[sorted.length ~/ 2];

    if (median >= 6 && median <= 8) return 'weekly';
    if (median >= 12 && median <= 16) return 'biweekly';
    if (median >= 26 && median <= 35) return 'monthly';
    if (median >= 80 && median <= 100 && intervals.length >= 2) {
      return 'custom';
    }
    return null;
  }

  bool _intervalsConsistent(List<int> intervals, String frequency) {
    for (final d in intervals) {
      final ok = switch (frequency) {
        'weekly' => d >= 5 && d <= 9,
        'biweekly' => d >= 11 && d <= 17,
        'monthly' => d >= 25 && d <= 36,
        'custom' => d >= 75 && d <= 105,
        _ => false,
      };
      if (!ok) return false;
    }
    return true;
  }

  ({String kind, bool isSubscription, bool isTransfer}) _determineSuggestedKind(
    _Observation representative,
    List<_Observation> cluster,
  ) {
    final hasTransfer = cluster.any(
      (c) =>
          c.classification == StatementClassification.internalTransfer ||
          c.classification == StatementClassification.externalTransfer,
    );
    if (hasTransfer) {
      return (kind: 'transfer', isSubscription: false, isTransfer: true);
    }

    if (representative.isCredit) {
      return (
        kind: 'recurring_income',
        isSubscription: false,
        isTransfer: false,
      );
    }

    final hasSubscription = cluster.any(
      (c) => c.classification == StatementClassification.subscriptionPayment,
    );
    if (hasSubscription) {
      return (kind: 'subscription', isSubscription: true, isTransfer: false);
    }

    return (
      kind: 'recurring_expense',
      isSubscription: false,
      isTransfer: false,
    );
  }
}

class _Observation {
  const _Observation({
    required this.accountId,
    required this.currency,
    required this.isCredit,
    required this.amountMinor,
    required this.date,
    required this.description,
    required this.stem,
    required this.classification,
    this.categoryId,
  });

  final int accountId;
  final CurrencyCode currency;
  final bool isCredit;
  final int amountMinor;
  final DateTime date;
  final String description;
  final String stem;
  final StatementClassification classification;
  final int? categoryId;
}
