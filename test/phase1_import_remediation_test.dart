import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/core/statements/statement_models.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/statements/statement_duplicate_detector.dart';
import 'package:whatmash/services/statements/statement_import_service.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late BankAccountRepository bankRepo;
  late TransactionRepository txRepo;
  late StatementImportService importService;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankRepo = BankAccountRepository(db);
    txRepo = TransactionRepository(db);
    importService = StatementImportService(db);
  });

  tearDown(() async {
    await db.close();
  });

  Uint8List csvBytes(String content) =>
      Uint8List.fromList(utf8.encode(content));

  Future<({int bankId, int accA, int accB, int accUsd})> seedAccounts() async {
    final bankId = await bankRepo.createBank(name: 'Test Bank');
    final accA = await bankRepo.createAccount(
      bankId: bankId,
      name: 'Account A',
      currency: CurrencyCode.tryCurrency,
      maskedAccountNumber: '****1001',
    );
    final accB = await bankRepo.createAccount(
      bankId: bankId,
      name: 'Account B',
      currency: CurrencyCode.tryCurrency,
      maskedAccountNumber: '****1002',
    );
    final accUsd = await bankRepo.createAccount(
      bankId: bankId,
      name: 'Account USD',
      currency: CurrencyCode.usd,
      maskedAccountNumber: '****1003',
    );
    return (bankId: bankId, accA: accA, accB: accB, accUsd: accUsd);
  }

  Future<({int batchId, int debitRowId, int creditRowId, int fileA, int fileB})>
  stageMatchedPair({
    required int bankId,
    required int accA,
    required int accB,
    String ref = 'VIR-900',
    String date = '15.05.2026',
    String amount = '500.00',
  }) async {
    final batchId = await importService.createBatch();
    final fileA = (await importService.stageFileBytes(
      batchId: batchId,
      fileName: 'accA.csv',
      bytes: csvBytes(
        'Tarih;Fiş No;Açıklama;İşlem Tutarı;Para Birimi\n'
        '$date;$ref;VIRMAN HESAP B;-$amount;TRY\n',
      ),
      bankId: bankId,
      accountId: accA,
    )).single;
    final fileB = (await importService.stageFileBytes(
      batchId: batchId,
      fileName: 'accB.csv',
      bytes: csvBytes(
        'Tarih;Fiş No;Açıklama;İşlem Tutarı;Para Birimi\n'
        '$date;$ref;VIRMAN HESAP A;+$amount;TRY\n',
      ),
      bankId: bankId,
      accountId: accB,
    )).single;
    final detail = await importService.getBatchDetail(batchId);
    final debitRow = detail.files
        .firstWhere((f) => f.file.id == fileA)
        .rows
        .single;
    final creditRow = detail.files
        .firstWhere((f) => f.file.id == fileB)
        .rows
        .single;
    expect(debitRow.transferMatchStatus, 'matched_pair');
    expect(creditRow.transferMatchStatus, 'matched_pair');
    expect(debitRow.matchedCounterpartRowId, creditRow.id);
    expect(creditRow.matchedCounterpartRowId, debitRow.id);
    return (
      batchId: batchId,
      debitRowId: debitRow.id,
      creditRowId: creditRow.id,
      fileA: fileA,
      fileB: fileB,
    );
  }

  group('P1 — Internal transfer approval bypass guard', () {
    test('1. debit approved, credit pending -> no transfer created', () async {
      final s = await seedAccounts();
      final p = await stageMatchedPair(
        bankId: s.bankId,
        accA: s.accA,
        accB: s.accB,
      );
      await importService.updateRowApproval(
        rowId: p.debitRowId,
        approvalStatus: 'approved',
      );
      await importService.updateRowApproval(
        rowId: p.creditRowId,
        approvalStatus: 'pending',
      );

      await expectLater(
        () => importService.commitBatch(p.batchId),
        throwsA(
          isA<ValidationException>().having(
            (e) => e.code,
            'code',
            'unresolved_internal_transfers',
          ),
        ),
      );
      expect(await db.select(db.transfers).get(), isEmpty);
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(
        (await importService.getBatchDetail(p.batchId)).batch.status,
        'staging',
      );
    });

    test('2. debit pending, credit approved -> no transfer created', () async {
      final s = await seedAccounts();
      final p = await stageMatchedPair(
        bankId: s.bankId,
        accA: s.accA,
        accB: s.accB,
      );
      await importService.updateRowApproval(
        rowId: p.debitRowId,
        approvalStatus: 'pending',
      );
      await importService.updateRowApproval(
        rowId: p.creditRowId,
        approvalStatus: 'approved',
      );

      await expectLater(
        () => importService.commitBatch(p.batchId),
        throwsA(
          isA<ValidationException>().having(
            (e) => e.code,
            'code',
            'unresolved_internal_transfers',
          ),
        ),
      );
      expect(await db.select(db.transfers).get(), isEmpty);
      expect(
        (await importService.getBatchDetail(p.batchId)).batch.status,
        'staging',
      );
    });

    test('3. one leg excluded -> no transfer created', () async {
      final s = await seedAccounts();
      final p = await stageMatchedPair(
        bankId: s.bankId,
        accA: s.accA,
        accB: s.accB,
      );
      await importService.updateRowApproval(
        rowId: p.debitRowId,
        approvalStatus: 'approved',
      );
      await importService.updateRowApproval(
        rowId: p.creditRowId,
        approvalStatus: 'excluded',
      );

      await expectLater(
        () => importService.commitBatch(p.batchId),
        throwsA(
          isA<ValidationException>().having(
            (e) => e.code,
            'code',
            'unresolved_internal_transfers',
          ),
        ),
      );
      expect(await db.select(db.transfers).get(), isEmpty);
      expect(
        (await importService.getBatchDetail(p.batchId)).batch.status,
        'staging',
      );
    });

    test(
      '4. one leg has unresolved duplicate -> no transfer created',
      () async {
        final s = await seedAccounts();
        final p = await stageMatchedPair(
          bankId: s.bankId,
          accA: s.accA,
          accB: s.accB,
        );
        await importService.updateRowApproval(
          rowId: p.debitRowId,
          approvalStatus: 'approved',
        );
        await importService.updateRowApproval(
          rowId: p.creditRowId,
          approvalStatus: 'approved',
        );
        // Simulate unresolved duplicate on credit leg.
        await (db.update(
          db.statementImportRows,
        )..where((r) => r.id.equals(p.creditRowId))).write(
          const StatementImportRowsCompanion(
            duplicateStatus: Value('fuzzy_candidate'),
            duplicateDecision: Value('pending'),
          ),
        );

        await expectLater(
          () => importService.commitBatch(p.batchId),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'unresolved_internal_transfers',
            ),
          ),
        );
        expect(await db.select(db.transfers).get(), isEmpty);
        expect(
          (await importService.getBatchDetail(p.batchId)).batch.status,
          'staging',
        );
      },
    );

    test('5. both approved -> exactly one transfer committed', () async {
      final s = await seedAccounts();
      final p = await stageMatchedPair(
        bankId: s.bankId,
        accA: s.accA,
        accB: s.accB,
      );
      await importService.updateRowApproval(
        rowId: p.debitRowId,
        approvalStatus: 'approved',
      );
      await importService.updateRowApproval(
        rowId: p.creditRowId,
        approvalStatus: 'approved',
      );

      final summary = await importService.commitBatch(p.batchId);
      expect(summary.committedTransfers, 1);
      expect(summary.committedTransactions, 0);
      final transfers = await db.select(db.transfers).get();
      expect(transfers, hasLength(1));
      expect(transfers.single.sourceAccountId, s.accA);
      expect(transfers.single.destinationAccountId, s.accB);
      expect(transfers.single.sourceAmountMinor, 50000);
    });

    test(
      '6. both approved but one file has conflicting account identity -> blocked',
      () async {
        final s = await seedAccounts();
        final p = await stageMatchedPair(
          bankId: s.bankId,
          accA: s.accA,
          accB: s.accB,
        );
        await importService.updateRowApproval(
          rowId: p.debitRowId,
          approvalStatus: 'approved',
        );
        await importService.updateRowApproval(
          rowId: p.creditRowId,
          approvalStatus: 'approved',
        );
        await (db.update(
          db.statementImportFiles,
        )..where((f) => f.id.equals(p.fileB))).write(
          const StatementImportFilesCompanion(
            accountIdentityStatus: Value('conflict'),
            status: Value('blocked_conflict'),
          ),
        );

        expect(
          () => importService.commitBatch(p.batchId),
          throwsA(isA<ValidationException>()),
        );
        expect(await db.select(db.transfers).get(), isEmpty);
      },
    );

    test(
      '7. both approved with mismatched currencies -> no transfer committed',
      () async {
        final s = await seedAccounts();
        final batchId = await importService.createBatch();
        final fileA = (await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'try.csv',
          bytes: csvBytes(
            'Tarih;Fiş No;Açıklama;İşlem Tutarı;Para Birimi\n'
            '15.05.2026;VIR-X;VIRMAN DIGER HESAP;-500.00;TRY\n',
          ),
          bankId: s.bankId,
          accountId: s.accA,
        )).single;
        final fileUsd = (await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'usd.csv',
          bytes: csvBytes(
            'Tarih;Fiş No;Açıklama;İşlem Tutarı;Para Birimi\n'
            '15.05.2026;VIR-X;VIRMAN DIGER HESAP;+500.00;USD\n',
          ),
          bankId: s.bankId,
          accountId: s.accUsd,
        )).single;
        final detail = await importService.getBatchDetail(batchId);
        final rowA = detail.files
            .firstWhere((f) => f.file.id == fileA)
            .rows
            .single;
        final rowUsd = detail.files
            .firstWhere((f) => f.file.id == fileUsd)
            .rows
            .single;
        // Force a stale cross-currency pair in DB to prove commitBatch rejects it.
        await (db.update(
          db.statementImportRows,
        )..where((r) => r.id.equals(rowA.id))).write(
          StatementImportRowsCompanion(
            transferMatchStatus: const Value('matched_pair'),
            matchedCounterpartRowId: Value(rowUsd.id),
            approvalStatus: const Value('approved'),
          ),
        );
        await (db.update(
          db.statementImportRows,
        )..where((r) => r.id.equals(rowUsd.id))).write(
          StatementImportRowsCompanion(
            transferMatchStatus: const Value('matched_pair'),
            matchedCounterpartRowId: Value(rowA.id),
            approvalStatus: const Value('approved'),
          ),
        );

        await expectLater(
          () => importService.commitBatch(batchId),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'unresolved_internal_transfers',
            ),
          ),
        );
        expect(await db.select(db.transfers).get(), isEmpty);
        expect(
          (await importService.getBatchDetail(batchId)).batch.status,
          'staging',
        );
      },
    );

    test(
      '8. identical candidate rows match 1-to-1 without double-consuming',
      () async {
        final s = await seedAccounts();
        final batchId = await importService.createBatch();
        final fileA = (await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'multiA.csv',
          bytes: csvBytes(
            'Tarih;Fiş No;Açıklama;İşlem Tutarı;Para Birimi\n'
            '15.05.2026;VIR-1;VIRMAN HESAP B;-200.00;TRY\n'
            '15.05.2026;VIR-2;VIRMAN HESAP B;-200.00;TRY\n',
          ),
          bankId: s.bankId,
          accountId: s.accA,
        )).single;
        final fileB = (await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'multiB.csv',
          bytes: csvBytes(
            'Tarih;Fiş No;Açıklama;İşlem Tutarı;Para Birimi\n'
            '15.05.2026;VIR-1;VIRMAN HESAP A;+200.00;TRY\n',
          ),
          bankId: s.bankId,
          accountId: s.accB,
        )).single;
        await importService.approveAllSafeRows(fileA);
        await importService.approveAllSafeRows(fileB);

        // The 2nd debit (VIR-2) is genuinely unmatched, so committing while it
        // remains approved must be blocked rather than silently dropped.
        await expectLater(
          () => importService.commitBatch(batchId),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'unresolved_internal_transfers',
            ),
          ),
        );
        expect(await db.select(db.transfers).get(), isEmpty);

        // Excluding the unmatched VIR-2 row allows committing the exact 1-to-1 pair.
        final detail = await importService.getBatchDetail(batchId);
        final unmatchedRow = detail.files
            .expand((f) => f.rows)
            .singleWhere((r) => r.referenceId == 'VIR-2');
        await importService.updateRowApproval(
          rowId: unmatchedRow.id,
          approvalStatus: 'excluded',
        );

        final summary = await importService.commitBatch(batchId);
        expect(summary.committedTransfers, 1);
        expect(summary.committedTransactions, 0);
        expect(await db.select(db.transfers).get(), hasLength(1));
      },
    );

    test(
      '9. re-importing committed pair detects duplicates and adds 0',
      () async {
        final s = await seedAccounts();
        final p1 = await stageMatchedPair(
          bankId: s.bankId,
          accA: s.accA,
          accB: s.accB,
        );
        await importService.updateRowApproval(
          rowId: p1.debitRowId,
          approvalStatus: 'approved',
        );
        await importService.updateRowApproval(
          rowId: p1.creditRowId,
          approvalStatus: 'approved',
        );
        expect(
          (await importService.commitBatch(p1.batchId)).committedTransfers,
          1,
        );

        final p2 = await stageMatchedPair(
          bankId: s.bankId,
          accA: s.accA,
          accB: s.accB,
        );
        final detail2 = await importService.getBatchDetail(p2.batchId);
        final allRows2 = detail2.files.expand((f) => f.rows).toList();
        expect(
          allRows2.every((r) => r.duplicateStatus == 'exact_reference'),
          isTrue,
        );
        await importService.approveAllSafeRows(p2.fileA);
        await importService.approveAllSafeRows(p2.fileB);
        final summary2 = await importService.commitBatch(p2.batchId);
        expect(summary2.committedTransfers, 0);
        expect(await db.select(db.transfers).get(), hasLength(1));
      },
    );

    test(
      '10. transactional failure during commit rolls back entire pair',
      () async {
        final s = await seedAccounts();
        final p = await stageMatchedPair(
          bankId: s.bankId,
          accA: s.accA,
          accB: s.accB,
        );
        await importService.updateRowApproval(
          rowId: p.debitRowId,
          approvalStatus: 'approved',
        );
        await importService.updateRowApproval(
          rowId: p.creditRowId,
          approvalStatus: 'approved',
        );

        await expectLater(
          importService.commitBatch(
            p.batchId,
            testFailureHook: () async {
              throw StateError('injected failure');
            },
          ),
          throwsA(isA<StateError>()),
        );
        expect(await db.select(db.transfers).get(), isEmpty);
        final rows = await db.select(db.statementImportRows).get();
        expect(rows.every((r) => r.committedTransferId == null), isTrue);
      },
    );
  });

  group('P1 — Reanalyze after classification change', () {
    for (final target in [
      StatementClassification.expense,
      StatementClassification.income,
      StatementClassification.bankFee,
      StatementClassification.externalTransfer,
    ]) {
      test(
        'reclassifying matched pair row to ${target.wireValue} clears stale match',
        () async {
          final s = await seedAccounts();
          final p = await stageMatchedPair(
            bankId: s.bankId,
            accA: s.accA,
            accB: s.accB,
          );
          await importService.updateRowClassification(
            rowId: p.debitRowId,
            classification: target,
          );

          final detail = await importService.getBatchDetail(p.batchId);
          final debit = detail.files
              .firstWhere((f) => f.file.id == p.fileA)
              .rows
              .single;
          final credit = detail.files
              .firstWhere((f) => f.file.id == p.fileB)
              .rows
              .single;
          expect(debit.userClassification, target.wireValue);
          expect(debit.transferMatchStatus, 'none');
          expect(debit.matchedCounterpartRowId, isNull);
          expect(credit.transferMatchStatus, isNot('matched_pair'));
          expect(credit.matchedCounterpartRowId, isNull);
        },
      );
    }

    test('reclassifying back to internalTransfer re-matches pair', () async {
      final s = await seedAccounts();
      final p = await stageMatchedPair(
        bankId: s.bankId,
        accA: s.accA,
        accB: s.accB,
      );
      await importService.updateRowClassification(
        rowId: p.debitRowId,
        classification: StatementClassification.expense,
      );
      await importService.updateRowClassification(
        rowId: p.debitRowId,
        classification: StatementClassification.internalTransfer,
      );

      final detail = await importService.getBatchDetail(p.batchId);
      final debit = detail.files
          .firstWhere((f) => f.file.id == p.fileA)
          .rows
          .single;
      final credit = detail.files
          .firstWhere((f) => f.file.id == p.fileB)
          .rows
          .single;
      expect(debit.transferMatchStatus, 'matched_pair');
      expect(debit.matchedCounterpartRowId, credit.id);
      expect(credit.transferMatchStatus, 'matched_pair');
      expect(credit.matchedCounterpartRowId, debit.id);
    });
  });

  group('P1 — Voided transactions excluded from active duplicate detection', () {
    test(
      'voided tx does not block legitimate re-import; active duplicate still detected',
      () async {
        final s = await seedAccounts();
        // 1. Import expense transaction.
        final b1 = await importService.createBatch();
        final f1 = (await importService.stageFileBytes(
          batchId: b1,
          fileName: 's1.csv',
          bytes: csvBytes(
            'Tarih;Fiş No;Açıklama;İşlem Tutarı\n'
            '20.05.2026;TX-77;MARKET ALISVERISI;-150.00\n',
          ),
          bankId: s.bankId,
          accountId: s.accA,
        )).single;
        await importService.approveAllSafeRows(f1);
        final c1 = await importService.commitBatch(b1);
        expect(c1.committedTransactions, 1);

        final firstTx = (await db.select(db.transactions).get()).single;

        // Verify active (non-voided) duplicate IS detected before voiding.
        final bDupActive = await importService.createBatch();
        final fDupActive = (await importService.stageFileBytes(
          batchId: bDupActive,
          fileName: 's_active.csv',
          bytes: csvBytes(
            'Tarih;Fiş No;Açıklama;İşlem Tutarı\n'
            '20.05.2026;TX-77;MARKET ALISVERISI;-150.00\n',
          ),
          bankId: s.bankId,
          accountId: s.accA,
        )).single;
        final activeRow = (await importService.getBatchDetail(
          bDupActive,
        )).files.firstWhere((f) => f.file.id == fDupActive).rows.single;
        expect(activeRow.duplicateStatus, 'exact_reference');

        // 2. Void original transaction.
        await txRepo.voidTransaction(firstTx.id, reason: 'Entered incorrectly');

        // 3. Verify StatementDuplicateDetector ignores voided tx.
        final detector = const StatementDuplicateDetector();
        final allTxs = await db.select(db.transactions).get();
        expect(allTxs.single.isVoided, isTrue);
        final dupsAfterVoid = detector.detectDuplicates(
          accountId: s.accA,
          stagedRows: [activeRow],
          existingTransactions: allTxs,
        );
        expect(dupsAfterVoid, isEmpty);

        // 4. Re-import matching statement movement -> NOT blocked.
        final b2 = await importService.createBatch();
        final f2 = (await importService.stageFileBytes(
          batchId: b2,
          fileName: 's2.csv',
          bytes: csvBytes(
            'Tarih;Fiş No;Açıklama;İşlem Tutarı\n'
            '20.05.2026;TX-77;MARKET ALISVERISI;-150.00\n',
          ),
          bankId: s.bankId,
          accountId: s.accA,
        )).single;
        final reRow = (await importService.getBatchDetail(
          b2,
        )).files.firstWhere((f) => f.file.id == f2).rows.single;
        expect(reRow.duplicateStatus, 'none');

        await importService.approveAllSafeRows(f2);
        final c2 = await importService.commitBatch(b2);
        expect(c2.committedTransactions, 1);

        // 5. Audit history of voided tx remains intact alongside new active tx.
        final finalTxs = await db.select(db.transactions).get();
        expect(finalTxs, hasLength(2));
        expect(finalTxs.where((t) => t.isVoided), hasLength(1));
        expect(finalTxs.where((t) => !t.isVoided), hasLength(1));
      },
    );
  });
}
