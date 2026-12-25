import '../../core/statements/statement_models.dart';
import '../../data/database/app_database.dart';

/// Pure balance reconciliation engine for staged statement files.
///
/// Computes exact integer minor-unit totals and diagnostics.
/// NEVER mutates `accounts.openingBalanceMinor` or any live table.
class StatementReconciler {
  const StatementReconciler();

  ReconciliationSummary reconcile({
    required StatementImportFile file,
    required List<StatementImportRow> rows,
    int? priorConfirmedAccountBalanceMinor,
    bool preserveOverride = false,
    bool existingOverrideConfirmed = false,
    String? existingOverrideReason,
  }) {
    final sortedRows = [...rows]
      ..sort((a, b) => a.rowIndex.compareTo(b.rowIndex));

    var totalCreditsMinor = 0;
    var totalDebitsMinor = 0;
    var cancelledRowsCount = 0;
    var excludedRowsCount = 0;
    var uncertainRowsCount = 0;

    for (final row in sortedRows) {
      if (row.approvalStatus == 'excluded') {
        excludedRowsCount++;
        continue;
      }
      if (row.isReversalOrCancelled) {
        cancelledRowsCount++;
      }
      if (row.isUncertain) {
        uncertainRowsCount++;
      }

      final c = row.creditMinor ?? 0;
      final d = row.debitMinor ?? 0;
      if (c > 0 && d == 0) {
        totalCreditsMinor += c;
      } else if (d > 0 && c == 0) {
        totalDebitsMinor += d;
      }
    }

    final reportedOpening = file.reportedOpeningBalanceMinor;
    final reportedClosing = file.reportedClosingBalanceMinor;

    final accountPeriodExpectedMinor = priorConfirmedAccountBalanceMinor != null
        ? priorConfirmedAccountBalanceMinor +
              totalCreditsMinor -
              totalDebitsMinor
        : null;

    if (reportedOpening == null || reportedClosing == null) {
      final notes = <String>[
        'Statement does not include both opening and closing balances; reconciliation is unavailable.',
        if (cancelledRowsCount > 0)
          '$cancelledRowsCount reversal/cancelled row(s) detected.',
        if (excludedRowsCount > 0)
          '$excludedRowsCount row(s) excluded from calculation.',
        if (uncertainRowsCount > 0)
          '$uncertainRowsCount uncertain row(s) require review.',
      ].join(' ');

      return ReconciliationSummary(
        fileId: file.id,
        reportedOpeningMinor: reportedOpening,
        reportedClosingMinor: reportedClosing,
        totalCreditsMinor: totalCreditsMinor,
        totalDebitsMinor: totalDebitsMinor,
        expectedClosingMinor: null,
        differenceMinor: null,
        accountPeriodExpectedMinor: accountPeriodExpectedMinor,
        status: 'unavailable',
        suspiciousRowIndices: const [],
        diagnosticNotes: notes,
      );
    }

    final expectedClosing =
        reportedOpening + totalCreditsMinor - totalDebitsMinor;
    final difference = reportedClosing - expectedClosing;

    if (difference == 0) {
      final isInferred =
          file.openingBalanceProvenance == 'inferred_from_oldest_row';
      final notes = <String>[
        'Reconciled exactly: opening + credits - debits equals reported closing balance.',
        if (isInferred)
          'Opening and closing balances were inferred from the verified running-balance chain; the account manual opening balance is never modified automatically.',
        if (file.chainMismatchCount > 0)
          'Warning: ${file.chainMismatchCount} running-balance chain mismatch(es) detected.',
        if (cancelledRowsCount > 0)
          'Note: $cancelledRowsCount reversal/cancelled row(s) are present in the statement.',
        if (excludedRowsCount > 0)
          '$excludedRowsCount excluded row(s) omitted.',
      ].join(' ');

      return ReconciliationSummary(
        fileId: file.id,
        reportedOpeningMinor: reportedOpening,
        reportedClosingMinor: reportedClosing,
        totalCreditsMinor: totalCreditsMinor,
        totalDebitsMinor: totalDebitsMinor,
        expectedClosingMinor: expectedClosing,
        differenceMinor: 0,
        accountPeriodExpectedMinor: accountPeriodExpectedMinor,
        status: 'reconciled',
        suspiciousRowIndices: const [],
        diagnosticNotes: notes,
      );
    }

    // Discrepancy detected: inspect running balances for breaks/anomalies.
    final suspiciousIndices = _findSuspiciousRunningBalanceRows(
      rows: sortedRows.where((r) => r.approvalStatus != 'excluded').toList(),
      openingBalanceMinor: reportedOpening,
    );

    final hints = <String>[
      'Balance discrepancy of $difference minor units '
          '(expected closing $expectedClosing vs reported closing $reportedClosing).',
    ];

    if (suspiciousIndices.isNotEmpty) {
      hints.add(
        'Running balance break(s) detected at row index(es): '
        '${suspiciousIndices.join(', ')}.',
      );
    }
    if (cancelledRowsCount > 0) {
      hints.add(
        '$cancelledRowsCount reversal/cancelled row(s) may explain the difference.',
      );
    }
    if (excludedRowsCount > 0) {
      hints.add(
        '$excludedRowsCount manually excluded row(s) are omitted from the sum.',
      );
    }
    if (uncertainRowsCount > 0) {
      hints.add(
        '$uncertainRowsCount uncertain/unparsed row(s) may be missing from the sum.',
      );
    }
    hints.add(
      'Check for omitted statement periods, missing rows, bank fees/BSMV, '
      'interest, or reversed transactions. Opening balance on the account is '
      'never modified automatically.',
    );

    final isOverridden =
        preserveOverride &&
        existingOverrideConfirmed &&
        (existingOverrideReason != null &&
            existingOverrideReason.trim().isNotEmpty);

    return ReconciliationSummary(
      fileId: file.id,
      reportedOpeningMinor: reportedOpening,
      reportedClosingMinor: reportedClosing,
      totalCreditsMinor: totalCreditsMinor,
      totalDebitsMinor: totalDebitsMinor,
      expectedClosingMinor: expectedClosing,
      differenceMinor: difference,
      accountPeriodExpectedMinor: accountPeriodExpectedMinor,
      status: isOverridden ? 'exceptional_override' : 'discrepancy',
      suspiciousRowIndices: suspiciousIndices,
      diagnosticNotes: hints.join(' '),
      exceptionalOverrideConfirmed: isOverridden,
      exceptionalOverrideReason: isOverridden ? existingOverrideReason : null,
    );
  }

  /// Checks running balances sequentially in both ascending and descending
  /// statement order (Turkish banks frequently list newest-first).
  List<int> _findSuspiciousRunningBalanceRows({
    required List<StatementImportRow> rows,
    required int openingBalanceMinor,
  }) {
    final withRunning = rows
        .where((r) => r.runningBalanceMinor != null)
        .toList();
    if (withRunning.isEmpty) return const [];

    final ascBreaks = _scanRunningBalances(withRunning, openingBalanceMinor);
    if (ascBreaks.isEmpty) return const [];

    final reversed = withRunning.reversed.toList();
    final descBreaks = _scanRunningBalances(reversed, openingBalanceMinor);

    // Pick whichever order produces fewer breaks (likely the file's true order).
    return descBreaks.length < ascBreaks.length ? descBreaks : ascBreaks;
  }

  List<int> _scanRunningBalances(
    List<StatementImportRow> orderedRows,
    int openingBalanceMinor,
  ) {
    final breaks = <int>[];
    int? prevBalance = openingBalanceMinor;

    for (final row in orderedRows) {
      final delta = (row.creditMinor ?? 0) - (row.debitMinor ?? 0);
      final reported = row.runningBalanceMinor!;
      if (prevBalance != null && prevBalance + delta != reported) {
        breaks.add(row.rowIndex);
      }
      prevBalance = reported;
    }

    return breaks;
  }
}
