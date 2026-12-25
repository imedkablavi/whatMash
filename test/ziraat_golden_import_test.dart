import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/core/statements/csv_tokenizer.dart';
import 'package:whatmash/core/statements/statement_models.dart';
import 'package:whatmash/core/statements/statement_parser_registry.dart';
import 'package:whatmash/core/statements/ziraat_statement_parser.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/balance_service.dart';
import 'package:whatmash/services/receipt_service.dart';
import 'package:whatmash/services/report_service.dart';
import 'package:whatmash/services/statements/statement_import_service.dart';
import 'package:drift/native.dart';

class _ZiraatGoldenSpec {
  const _ZiraatGoldenSpec({
    required this.suffix,
    required this.fileName,
    required this.expectedRows,
    required this.expectedLatestBalanceMinor,
    required this.expectedInferredOpeningMinor,
  });

  final String suffix;
  final String fileName;
  final int expectedRows;
  final int expectedLatestBalanceMinor;
  final int expectedInferredOpeningMinor;
}

const List<_ZiraatGoldenSpec> _goldenSpecs = [
  _ZiraatGoldenSpec(
    suffix: '5001',
    fileName: 'ziraat_5001.xlsx',
    expectedRows: 216,
    expectedLatestBalanceMinor: 153778, // 1,537.78 TRY
    expectedInferredOpeningMinor: 5898, // 58.98 TRY
  ),
  _ZiraatGoldenSpec(
    suffix: '5007',
    fileName: 'ziraat_5007.xlsx',
    expectedRows: 58,
    expectedLatestBalanceMinor: 0,
    expectedInferredOpeningMinor: 57161, // 571.61 TRY
  ),
  _ZiraatGoldenSpec(
    suffix: '5002',
    fileName: 'ziraat_5002.xlsx',
    expectedRows: 46,
    expectedLatestBalanceMinor: 0,
    expectedInferredOpeningMinor: 30581, // 305.81 TRY
  ),
  _ZiraatGoldenSpec(
    suffix: '5005',
    fileName: 'ziraat_5005.xlsx',
    expectedRows: 63,
    expectedLatestBalanceMinor: 0,
    expectedInferredOpeningMinor: 0,
  ),
  _ZiraatGoldenSpec(
    suffix: '5008',
    fileName: 'ziraat_5008.xlsx',
    expectedRows: 21,
    expectedLatestBalanceMinor: 0,
    expectedInferredOpeningMinor: 610020, // 6,100.20 TRY
  ),
];

const int _expectedTotalRows = 404;
const int _expectedCombinedCreditsMinor = 23309258; // 233,092.58 TRY
const int _expectedCombinedDebitsMinor = 23859140; // -238,591.40 TRY
const int _expectedCombinedNetMinor = -549882; // -5,498.82 TRY
const int _expectedCombinedOpeningMinor = 703660; // 7,036.60 TRY
const int _expectedCombinedLatestMinor = 153778; // 1,537.78 TRY
const int _expectedVirmanRowCount = 98;
const int _expectedVirmanPairs = 49;
const int _expectedCommittedTransactions = 306;
const int _expectedMultiRowFisNoGroups = 37;

const String _localZiraatDirEnv = 'WHATMASH_LOCAL_ZIRAAT_DIR';

String _fixturePath(String fileName) {
  return p.join(
    Directory.current.path,
    'test',
    'fixtures',
    'ziraat_sanitized',
    fileName,
  );
}

Uint8List _loadFixtureBytes(String fileName) {
  final file = File(_fixturePath(fileName));
  if (!file.existsSync()) {
    fail('Missing golden fixture: ${file.path}');
  }
  return file.readAsBytesSync();
}

Future<Map<String, int>> _createZiraatAccounts(
  BankAccountRepository bankAccountRepo,
  int bankId,
) async {
  final map = <String, int>{};
  for (final spec in _goldenSpecs) {
    final accountId = await bankAccountRepo.createAccount(
      bankId: bankId,
      name: 'Ziraat ${spec.suffix}',
      currency: CurrencyCode.tryCurrency,
      maskedAccountNumber: '****${spec.suffix}',
      accountIdentifier: 'TR00000100000000000000${spec.suffix}',
      openingBalanceMinor: 0,
    );
    map[spec.suffix] = accountId;
  }
  return map;
}

Future<({int batchId, Map<String, int> fileIdsBySuffix})> _stageAllFiveFiles({
  required StatementImportService importService,
  required int bankId,
  required Map<String, int> accountIdsBySuffix,
  bool mapAccountsDuringStage = true,
}) async {
  final batchId = await importService.createBatch(
    notes: 'Golden Ziraat 5-file batch',
  );
  final fileIds = <String, int>{};
  for (final spec in _goldenSpecs) {
    final bytes = _loadFixtureBytes(spec.fileName);
    final ids = await importService.stageFileBytes(
      batchId: batchId,
      fileName: spec.fileName,
      bytes: bytes,
      bankId: mapAccountsDuringStage ? bankId : null,
      accountId: mapAccountsDuringStage
          ? accountIdsBySuffix[spec.suffix]
          : null,
    );
    expect(ids, hasLength(1), reason: '${spec.fileName} must yield 1 section');
    fileIds[spec.suffix] = ids.single;
  }
  return (batchId: batchId, fileIdsBySuffix: fileIds);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late BankAccountRepository bankAccountRepo;
  late TransactionRepository txRepo;
  late DebtRepository debtRepo;
  late BalanceService balanceService;
  late ReportService reportService;
  late StatementImportService importService;
  late StatementParserRegistry registry;
  late int ziraatBankId;
  late Map<String, int> accountIds;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bankAccountRepo = BankAccountRepository(db);
    txRepo = TransactionRepository(db);
    debtRepo = DebtRepository(db);
    balanceService = BalanceService(db);
    reportService = ReportService(db, balanceService: balanceService);
    importService = StatementImportService(db);
    registry = StatementParserRegistry();

    ziraatBankId = await bankAccountRepo.createBank(name: 'Ziraat Bankası');
    accountIds = await _createZiraatAccounts(bankAccountRepo, ziraatBankId);
  });

  tearDown(() async {
    await db.close();
  });

  group('Ziraat Golden Fixtures — Parsing & Invariants', () {
    test('all 5 sanitized workbooks parse cleanly via ZiraatStatementParser', () {
      var totalRows = 0;
      var totalCredits = 0;
      var totalDebits = 0;
      var totalOpening = 0;
      var totalLatest = 0;
      var multiRowFisGroups = 0;

      for (final spec in _goldenSpecs) {
        final bytes = _loadFixtureBytes(spec.fileName);
        final parsed = registry.parseFile(
          fileName: spec.fileName,
          bytes: bytes,
        );

        expect(
          parsed.parserName,
          'generic_excel_statement_parser',
          reason:
              '${spec.fileName} XLSX container handled by GenericExcelStatementParser',
        );
        expect(
          parsed.detectedBankName,
          'Ziraat Bankası',
          reason: '${spec.fileName} must delegate to ZiraatStatementParser',
        );
        expect(
          parsed.confidence,
          greaterThanOrEqualTo(0.90),
          reason: '${spec.fileName} high-confidence Ziraat layout',
        );
        expect(parsed.fileFormat, 'xlsx');
        expect(parsed.requiresManualMapping, isFalse);
        expect(parsed.sections, hasLength(1));

        final section = parsed.sections.single;
        expect(
          ZiraatStatementParser.scoreTextSignature(
            'Hesap hareketleri ${section.headers.join(' ')}',
          ),
          greaterThanOrEqualTo(0.85),
          reason: '${spec.fileName} headers match Ziraat signature',
        );
        expect(
          section.sectionLabel,
          equals('Hesap hareketleri'),
          reason: '${spec.fileName} worksheet name',
        );
        // Real Ziraat 5-column XLSX exports carry no explicit currency column/symbol;
        // currency stays null until mapped to the user's selected TRY account.
        expect(
          section.detectedCurrency,
          isNull,
          reason:
              '${spec.fileName} must not fabricate currency before account mapping',
        );
        expect(
          section.detectedAccountIdentifier,
          isNotNull,
          reason: '${spec.fileName} must expose account identifier',
        );
        expect(
          section.detectedAccountIdentifier!.endsWith(spec.suffix),
          isTrue,
          reason: '${spec.fileName} identifier must end with ${spec.suffix}',
        );
        expect(
          section.rows,
          hasLength(spec.expectedRows),
          reason: '${spec.fileName} exact row count',
        );
        expect(
          section.chainMismatchCount,
          0,
          reason:
              '${spec.fileName} must have 0 running-balance chain mismatches',
        );
        expect(
          section.reportedClosingBalanceMinor,
          spec.expectedLatestBalanceMinor,
          reason: '${spec.fileName} latest statement balance (kuruş)',
        );
        expect(
          section.reportedOpeningBalanceMinor,
          spec.expectedInferredOpeningMinor,
          reason: '${spec.fileName} inferred opening balance (kuruş)',
        );
        expect(section.openingBalanceProvenance, 'inferred_from_oldest_row');

        var fileCredits = 0;
        var fileDebits = 0;
        final fisCounts = <String, int>{};

        for (final row in section.rows) {
          final onlyMissingCurrency =
              row.isUncertain && row.uncertaintyReason == 'missing_currency';
          expect(
            !row.isUncertain || onlyMissingCurrency,
            isTrue,
            reason:
                '${spec.fileName} row ${row.rowIndex} unexpected uncertainty: ${row.uncertaintyReason}',
          );
          final c = row.creditMinor ?? 0;
          final d = row.debitMinor ?? 0;
          expect(
            (c > 0) ^ (d > 0),
            isTrue,
            reason:
                '${spec.fileName} row ${row.rowIndex} strictly credit XOR debit',
          );
          fileCredits += c;
          fileDebits += d;

          final ref = row.referenceId?.trim();
          if (ref != null && ref.isNotEmpty) {
            fisCounts.update(ref, (v) => v + 1, ifAbsent: () => 1);
          }
        }

        expect(
          section.reportedOpeningBalanceMinor! + fileCredits - fileDebits,
          section.reportedClosingBalanceMinor,
          reason: '${spec.fileName} opening + credits - debits == closing',
        );

        totalRows += section.rows.length;
        totalCredits += fileCredits;
        totalDebits += fileDebits;
        totalOpening += section.reportedOpeningBalanceMinor!;
        totalLatest += section.reportedClosingBalanceMinor!;
        multiRowFisGroups += fisCounts.values.where((cnt) => cnt > 1).length;
      }

      expect(totalRows, _expectedTotalRows);
      expect(totalCredits, _expectedCombinedCreditsMinor);
      expect(totalDebits, _expectedCombinedDebitsMinor);
      expect(totalCredits - totalDebits, _expectedCombinedNetMinor);
      expect(totalOpening, _expectedCombinedOpeningMinor);
      expect(totalLatest, _expectedCombinedLatestMinor);
      expect(totalOpening + (totalCredits - totalDebits), totalLatest);
      expect(multiRowFisGroups, _expectedMultiRowFisNoGroups);
    });

    test(
      'mapping 5001 statement to account 5002 flags conflict and blocks commit',
      () async {
        final batchId = await importService.createBatch();
        final fileIds = await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'ziraat_5001.xlsx',
          bytes: _loadFixtureBytes('ziraat_5001.xlsx'),
          bankId: ziraatBankId,
          accountId: accountIds['5002'],
        );
        final fileId = fileIds.single;

        final detail = await importService.getBatchDetail(batchId);
        final fileDetail = detail.files.single;
        expect(fileDetail.file.accountIdentityStatus, 'conflict');
        expect(fileDetail.file.status, 'blocked_conflict');
        expect(detail.preview.conflictFilesCount, 1);
        expect(detail.preview.canCommitNormally, isFalse);

        await importService.approveAllSafeRows(fileId);

        await expectLater(
          importService.commitBatch(batchId),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'account_conflict',
            ),
          ),
        );

        // Zero live mutations occurred.
        expect(await db.select(db.transactions).get(), isEmpty);
        expect(await db.select(db.transfers).get(), isEmpty);
      },
    );

    test(
      'staging all 5 files yields 0 uncertain, 0 conflict, 0 discrepancy, 49 Virman pairs, and 37 multi-row Fiş No groups preserved',
      () async {
        final staged = await _stageAllFiveFiles(
          importService: importService,
          bankId: ziraatBankId,
          accountIdsBySuffix: accountIds,
        );

        final detail = await importService.getBatchDetail(staged.batchId);
        final preview = detail.preview;

        expect(preview.totalFiles, 5);
        expect(preview.totalRows, _expectedTotalRows);
        expect(preview.uncertainRowsCount, 0);
        expect(preview.conflictFilesCount, 0);
        expect(preview.discrepancyFilesCount, 0);
        expect(preview.canCommitNormally, isTrue);
        expect(preview.blockingReasons, isEmpty);
        expect(preview.matchedTransferPairsCount, _expectedVirmanPairs);
        expect(preview.unmatchedTransferCandidatesCount, 0);
        expect(detail.matchedTransferPairs, hasLength(_expectedVirmanPairs));

        // Verify per-file reconciliation & zero chain mismatches.
        for (final spec in _goldenSpecs) {
          final fd = detail.files.singleWhere(
            (f) => f.file.fileName == spec.fileName,
          );
          expect(fd.file.accountIdentityStatus, 'verified');
          expect(fd.file.chainMismatchCount, 0);
          expect(fd.rows, hasLength(spec.expectedRows));
          expect(fd.reconciliation, isNotNull);
          expect(fd.reconciliation!.status, 'reconciled');
          expect(fd.reconciliation!.differenceMinor, 0);
          expect(
            fd.reconciliation!.reportedOpeningMinor,
            spec.expectedInferredOpeningMinor,
          );
          expect(
            fd.reconciliation!.reportedClosingMinor,
            spec.expectedLatestBalanceMinor,
          );
        }

        // Count Virman rows & multi-row Fiş No groups in staged rows.
        final allRows = detail.files.expand((f) => f.rows).toList();
        final virmanRows = allRows.where((r) {
          final lower = r.rawDescription.toLowerCase();
          return lower.contains('virman');
        }).toList();
        expect(virmanRows, hasLength(_expectedVirmanRowCount));
        for (final vr in virmanRows) {
          expect(vr.transferMatchStatus, 'matched_pair');
          expect(vr.matchedCounterpartRowId, isNotNull);
        }

        // Verify 37 multi-row shared Fiş No groups across the 5 files (fee/BSMV/SMS).
        var multiRowGroups = 0;
        var bankFeeRowCount = 0;
        for (final fd in detail.files) {
          final byRef = <String, List<StatementImportRow>>{};
          for (final r in fd.rows) {
            final ref = r.referenceId?.trim();
            if (ref != null && ref.isNotEmpty) {
              byRef.putIfAbsent(ref, () => []).add(r);
            }
            if (r.suggestedClassification ==
                StatementClassification.bankFee.wireValue) {
              bankFeeRowCount++;
            }
          }
          multiRowGroups += byRef.values
              .where((list) => list.length > 1)
              .length;
        }
        expect(multiRowGroups, _expectedMultiRowFisNoGroups);
        expect(bankFeeRowCount, greaterThan(0));

        // Verify combined reconciliation credits/debits/net across the 5 files.
        var recCredits = 0;
        var recDebits = 0;
        var recOpening = 0;
        var recLatest = 0;
        for (final fd in detail.files) {
          final rec = fd.reconciliation!;
          recCredits += rec.totalCreditsMinor;
          recDebits += rec.totalDebitsMinor;
          recOpening += rec.reportedOpeningMinor ?? 0;
          recLatest += rec.reportedClosingMinor ?? 0;
        }
        expect(recCredits, _expectedCombinedCreditsMinor);
        expect(recDebits, _expectedCombinedDebitsMinor);
        expect(recCredits - recDebits, _expectedCombinedNetMinor);
        expect(recOpening, _expectedCombinedOpeningMinor);
        expect(recLatest, _expectedCombinedLatestMinor);
      },
    );

    test(
      'oldest-first vs newest-first chain validation produces identical balances and 0 mismatches for all 5 files',
      () {
        for (final spec in _goldenSpecs) {
          final parsed = registry.parseFile(
            fileName: spec.fileName,
            bytes: _loadFixtureBytes(spec.fileName),
          );
          final original = parsed.sections.single;
          expect(original.chainMismatchCount, 0);

          // Construct the opposite row order (oldest-first <-> newest-first).
          final reversedRows = original.rawDataRows.reversed.toList();
          final block = <List<String>>[
            ['Hesap hareketleri'],
            ['Hesap Numarası: ${original.detectedAccountIdentifier}'],
            original.headers,
            ...reversedRows,
          ];
          final reparsedReversed = buildSectionFromBlock(
            blockRows: block,
            sectionLabel: original.sectionLabel,
          );

          expect(
            reparsedReversed.rows,
            hasLength(spec.expectedRows),
            reason: '${spec.fileName} reversed row count',
          );
          expect(
            reparsedReversed.chainMismatchCount,
            0,
            reason:
                '${spec.fileName} reversed order must still have 0 chain mismatches',
          );
          expect(
            reparsedReversed.reportedOpeningBalanceMinor,
            spec.expectedInferredOpeningMinor,
            reason: '${spec.fileName} reversed inferred opening balance',
          );
          expect(
            reparsedReversed.reportedClosingBalanceMinor,
            spec.expectedLatestBalanceMinor,
            reason: '${spec.fileName} reversed latest statement balance',
          );
          expect(
            reparsedReversed.openingBalanceProvenance,
            'inferred_from_oldest_row',
          );

          // Confirm credits/debits totals are strictly invariant to ordering.
          final origCredits = original.rows.fold<int>(
            0,
            (s, r) => s + (r.creditMinor ?? 0),
          );
          final origDebits = original.rows.fold<int>(
            0,
            (s, r) => s + (r.debitMinor ?? 0),
          );
          final revCredits = reparsedReversed.rows.fold<int>(
            0,
            (s, r) => s + (r.creditMinor ?? 0),
          );
          final revDebits = reparsedReversed.rows.fold<int>(
            0,
            (s, r) => s + (r.debitMinor ?? 0),
          );
          expect(revCredits, origCredits);
          expect(revDebits, origDebits);
        }
      },
    );

    test(
      'wrong currency mapping flags conflict and blocks commit and cross-currency transfer linking',
      () async {
        final usdAccountId = await bankAccountRepo.createAccount(
          bankId: ziraatBankId,
          name: 'Ziraat 9001 USD',
          currency: CurrencyCode.usd,
          maskedAccountNumber: '****9001',
          accountIdentifier: 'TR000001000000000000009001',
          openingBalanceMinor: 0,
        );

        // 1. USD statement mapped to TRY account 5001 -> conflict & blocked commit.
        final usdBatchId = await importService.createBatch();
        final usdFileId = (await importService.stageFileBytes(
          batchId: usdBatchId,
          fileName: 'ziraat_usd.csv',
          bytes: Uint8List.fromList(
            utf8.encode(
              'Hesap Numarası: ****5001\n'
              'Tarih;Fiş No;Açıklama;İşlem Tutarı;Bakiye\n'
              '10.05.2026;F-1;Incoming Wire;+100,00 USD;100,00 USD\n',
            ),
          ),
          bankId: ziraatBankId,
          accountId: accountIds['5001'],
        )).single;

        final detail = await importService.getBatchDetail(usdBatchId);
        expect(detail.files.single.file.accountIdentityStatus, 'conflict');
        expect(detail.files.single.file.status, 'blocked_conflict');
        expect(detail.preview.conflictFilesCount, 1);
        expect(detail.preview.canCommitNormally, isFalse);

        await importService.approveAllSafeRows(usdFileId);
        await expectLater(
          importService.commitBatch(usdBatchId),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'account_conflict',
            ),
          ),
        );
        expect(await db.select(db.transactions).get(), isEmpty);

        // 2. Linking an unmatched transfer candidate to a USD account is rejected.
        final xferBatchId = await importService.createBatch();
        await importService.stageFileBytes(
          batchId: xferBatchId,
          fileName: 'unmatched_try.csv',
          bytes: Uint8List.fromList(
            utf8.encode(
              'Hesap Numarası: ****5001\n'
              'Tarih;Fiş No;Açıklama;İşlem Tutarı;Bakiye\n'
              '12.05.2026;V-1;VIRMAN KENDI HESAP ****9001;-50,00 TRY;950,00 TRY\n',
            ),
          ),
          bankId: ziraatBankId,
          accountId: accountIds['5001'],
        );
        final xferRow = (await importService.getBatchDetail(
          xferBatchId,
        )).files.single.rows.single;
        await expectLater(
          importService.linkUnmatchedTransfer(
            rowId: xferRow.id,
            destinationAccountId: usdAccountId,
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'currency_mismatch',
            ),
          ),
        );
        expect(await db.select(db.transfers).get(), isEmpty);
      },
    );
  });

  group(
    'Ziraat Golden Fixtures — Atomic Commit, Idempotency, Opening Balance & Rollback',
    () {
      test(
        'atomic commit inserts 306 txs + 49 transfers, leaves openingBalance untouched, and updates lastStatementBalance',
        () async {
          final staged = await _stageAllFiveFiles(
            importService: importService,
            bankId: ziraatBankId,
            accountIdsBySuffix: accountIds,
          );

          for (final fileId in staged.fileIdsBySuffix.values) {
            await importService.approveAllSafeRows(fileId);
          }

          final commitSummary = await importService.commitBatch(staged.batchId);
          expect(
            commitSummary.committedTransactions,
            _expectedCommittedTransactions,
          );
          expect(commitSummary.committedTransfers, _expectedVirmanPairs);
          expect(commitSummary.excludedDuplicates, 0);
          expect(commitSummary.skippedRows, 0);
          expect(commitSummary.reconciledFiles, 5);
          expect(commitSummary.unreconciledOverrideFiles, 0);

          final allTxs = await db.select(db.transactions).get();
          final allTransfers = await db.select(db.transfers).get();
          expect(allTxs, hasLength(_expectedCommittedTransactions));
          expect(allTransfers, hasLength(_expectedVirmanPairs));

          // Verify zero net inflation from internal Virman transfers:
          // sum(income) - sum(expense) MUST equal combined net movement (-549882).
          var sumIncome = 0;
          var sumExpense = 0;
          var bankFeeExpenseCount = 0;
          for (final tx in allTxs) {
            if (tx.type == 'income') {
              sumIncome += tx.amountMinor;
            } else if (tx.type == 'expense') {
              sumExpense += tx.amountMinor;
              if ((tx.notes ?? '').contains('[bank_fee]')) {
                bankFeeExpenseCount++;
              }
            }
          }
          expect(sumIncome - sumExpense, _expectedCombinedNetMinor);
          expect(bankFeeExpenseCount, greaterThan(0));

          // Every transfer is balanced 1-to-1 same-currency TRY -> TRY.
          var transferDebitSum = 0;
          var transferCreditSum = 0;
          for (final tr in allTransfers) {
            expect(tr.sourceCurrency, 'TRY');
            expect(tr.destinationCurrency, 'TRY');
            expect(tr.sourceAmountMinor, tr.destinationAmountMinor);
            expect(tr.sourceAccountId, isNot(tr.destinationAccountId));
            transferDebitSum += tr.sourceAmountMinor;
            transferCreditSum += tr.destinationAmountMinor;
          }
          expect(transferDebitSum - transferCreditSum, 0);

          // Account openingBalanceMinor remains strictly 0 until explicitly adopted,
          // while lastStatementBalanceMinor matches each statement's latest balance.
          for (final spec in _goldenSpecs) {
            final account = await bankAccountRepo.getAccountById(
              accountIds[spec.suffix]!,
            );
            expect(account, isNotNull);
            expect(account!.openingBalanceMinor, 0);
            expect(account.openingBalanceSource, 'manual');
            expect(
              account.lastStatementBalanceMinor,
              spec.expectedLatestBalanceMinor,
            );
          }

          // Combined balance across all 5 accounts equals combined net movement
          // when opening balances are all 0.
          final totals = await balanceService.computeTotalsByCurrency(
            activeOnly: true,
          );
          expect(totals.tryMinor, _expectedCombinedNetMinor);
          expect(totals.usdMinor, 0);

          // ReportService agrees with zero Virman inflation.
          final period = await reportService.getPeriodSummary(
            start: DateTime(2000, 1, 1),
            end: DateTime(2030, 12, 31),
          );
          expect(
            period.income.tryMinor - period.expense.tryMinor,
            _expectedCombinedNetMinor,
          );
          expect(period.transactionCount, _expectedCommittedTransactions);
          expect(period.transferCount, _expectedVirmanPairs);

          // Verify multi-row Fiş No fee rows remain distinct in committed ledger.
          final committedByAcctRef = <(int, String), int>{};
          for (final tx in allTxs) {
            final ref = tx.reference?.trim();
            if (ref != null && ref.isNotEmpty) {
              final key = (tx.accountId, ref);
              committedByAcctRef.update(key, (v) => v + 1, ifAbsent: () => 1);
            }
          }
          final committedMultiRowGroups = committedByAcctRef.values
              .where((cnt) => cnt > 1)
              .length;
          expect(committedMultiRowGroups, greaterThan(0));
          // Every non-virman multi-row Fiş No group is preserved intact.
          final detail1 = await importService.getBatchDetail(staged.batchId);
          var expectedCommittedMultiRefGroups = 0;
          for (final fd in detail1.files) {
            final nonVirmanByRef = <String, int>{};
            for (final r in fd.rows) {
              if (r.committedTransactionId == null) continue;
              final ref = r.referenceId?.trim();
              if (ref != null && ref.isNotEmpty) {
                nonVirmanByRef.update(ref, (v) => v + 1, ifAbsent: () => 1);
              }
            }
            expectedCommittedMultiRefGroups += nonVirmanByRef.values
                .where((c) => c > 1)
                .length;
          }
          expect(committedMultiRowGroups, expectedCommittedMultiRefGroups);
        },
      );

      test(
        're-importing all 5 files flags 404/404 as exact_reference duplicates and adds 0 rows',
        () async {
          // First batch commit.
          final first = await _stageAllFiveFiles(
            importService: importService,
            bankId: ziraatBankId,
            accountIdsBySuffix: accountIds,
          );
          for (final fileId in first.fileIdsBySuffix.values) {
            await importService.approveAllSafeRows(fileId);
          }
          await importService.commitBatch(first.batchId);

          // Second batch re-import.
          final second = await _stageAllFiveFiles(
            importService: importService,
            bankId: ziraatBankId,
            accountIdsBySuffix: accountIds,
          );
          final secondDetail = await importService.getBatchDetail(
            second.batchId,
          );
          final allSecondRows = secondDetail.files
              .expand((f) => f.rows)
              .toList();

          expect(allSecondRows, hasLength(_expectedTotalRows));
          expect(
            secondDetail.preview.duplicateCandidatesCount,
            _expectedTotalRows,
          );

          final exactCount = allSecondRows
              .where((r) => r.duplicateStatus == 'exact_reference')
              .length;
          expect(exactCount, _expectedTotalRows);

          // Mark all 404 rows as exclude_verified_duplicate (and approve none).
          for (final row in allSecondRows) {
            await importService.updateRowDuplicateDecision(
              rowId: row.id,
              decision: 'exclude_verified_duplicate',
            );
          }

          final secondCommit = await importService.commitBatch(second.batchId);
          expect(secondCommit.committedTransactions, 0);
          expect(secondCommit.committedTransfers, 0);
          expect(
            await db.select(db.transactions).get(),
            hasLength(_expectedCommittedTransactions),
          );
          expect(
            await db.select(db.transfers).get(),
            hasLength(_expectedVirmanPairs),
          );
        },
      );

      test(
        'applyInferredOpeningBalanceIfConfirmed sets 5001 opening balance to 5898 and reconciles exactly to 153778',
        () async {
          final staged = await _stageAllFiveFiles(
            importService: importService,
            bankId: ziraatBankId,
            accountIdsBySuffix: accountIds,
          );
          for (final fileId in staged.fileIdsBySuffix.values) {
            await importService.approveAllSafeRows(fileId);
          }
          await importService.commitBatch(staged.batchId);

          // Before adopting inferred opening balance, 5001 is out of reconciliation.
          final before5001 = await balanceService.computeAccountSnapshot(
            accountIds['5001']!,
          );
          expect(before5001.openingBalanceMinor, 0);
          expect(before5001.currentBalanceMinor, 153778 - 5898);
          expect(before5001.isReconciled, isFalse);
          expect(before5001.reconciliationDifferenceMinor, -5898);

          await importService.applyInferredOpeningBalanceIfConfirmed(
            fileId: staged.fileIdsBySuffix['5001']!,
          );

          final after5001 = await balanceService.computeAccountSnapshot(
            accountIds['5001']!,
          );
          expect(after5001.openingBalanceMinor, 5898);
          expect(after5001.openingBalanceSource, 'inferred_statement');
          expect(after5001.currentBalanceMinor, 153778);
          expect(after5001.lastStatementBalanceMinor, 153778);
          expect(after5001.reconciliationDifferenceMinor, 0);
          expect(after5001.isReconciled, isTrue);

          // Adopt the remaining 4 accounts' inferred opening balances and verify exact combined reconciliation.
          for (final spec in _goldenSpecs.where((s) => s.suffix != '5001')) {
            await importService.applyInferredOpeningBalanceIfConfirmed(
              fileId: staged.fileIdsBySuffix[spec.suffix]!,
            );
            final snap = await balanceService.computeAccountSnapshot(
              accountIds[spec.suffix]!,
            );
            expect(snap.openingBalanceMinor, spec.expectedInferredOpeningMinor);
            expect(snap.currentBalanceMinor, spec.expectedLatestBalanceMinor);
            expect(snap.reconciliationDifferenceMinor, 0);
            expect(snap.isReconciled, isTrue);
          }

          final combined = await balanceService.computeTotalsByCurrency(
            activeOnly: true,
          );
          expect(combined.tryMinor, _expectedCombinedLatestMinor);
          expect(combined.usdMinor, 0);

          // Explicitly verify openingBalanceDate anchors and per-account closing balances.
          for (final spec in _goldenSpecs) {
            final snap = await balanceService.computeAccountSnapshot(
              accountIds[spec.suffix]!,
            );
            expect(snap.openingBalanceDate, isNotNull);
            expect(snap.openingBalanceSource, 'inferred_statement');
            expect(
              snap.lastStatementBalanceMinor,
              spec.expectedLatestBalanceMinor,
            );
            expect(snap.currentBalanceMinor, spec.expectedLatestBalanceMinor);
            expect(snap.reconciliationDifferenceMinor, 0);
            expect(snap.isReconciled, isTrue);
          }
        },
      );

      test(
        're-importing after voiding an imported Ziraat transaction restores exact balance with intact audit trail',
        () async {
          // 1. Initial commit of all 5 fixtures + anchor all inferred opening balances.
          final first = await _stageAllFiveFiles(
            importService: importService,
            bankId: ziraatBankId,
            accountIdsBySuffix: accountIds,
          );
          for (final fileId in first.fileIdsBySuffix.values) {
            await importService.approveAllSafeRows(fileId);
          }
          final firstCommit = await importService.commitBatch(first.batchId);
          expect(
            firstCommit.committedTransactions,
            _expectedCommittedTransactions,
          );
          expect(firstCommit.committedTransfers, _expectedVirmanPairs);

          for (final spec in _goldenSpecs) {
            await importService.applyInferredOpeningBalanceIfConfirmed(
              fileId: first.fileIdsBySuffix[spec.suffix]!,
            );
          }
          expect(
            (await balanceService.computeAccountSnapshot(
              accountIds['5001']!,
            )).currentBalanceMinor,
            153778,
          );

          // Committed batch rows must reject edits with batch_not_editable.
          final firstDetail = await importService.getBatchDetail(first.batchId);
          final firstRow5001 = firstDetail.files
              .singleWhere((f) => f.file.fileName == 'ziraat_5001.xlsx')
              .rows
              .first;
          await expectLater(
            importService.updateRowApproval(
              rowId: firstRow5001.id,
              approvalStatus: 'excluded',
            ),
            throwsA(
              isA<ValidationException>().having(
                (e) => e.code,
                'code',
                'batch_not_editable',
              ),
            ),
          );

          // 2. Void one imported transaction on account 5001 (prefer one in a shared Fiş No group).
          final txs5001 = await (db.select(
            db.transactions,
          )..where((t) => t.accountId.equals(accountIds['5001']!))).get();
          final refCounts = <String, int>{};
          for (final tx in txs5001) {
            final ref = tx.reference?.trim() ?? '';
            if (ref.isNotEmpty) {
              refCounts.update(ref, (v) => v + 1, ifAbsent: () => 1);
            }
          }
          final targetTx = txs5001.firstWhere(
            (tx) => (refCounts[tx.reference?.trim() ?? ''] ?? 0) > 1,
            orElse: () => txs5001.first,
          );
          final origDedupeKey = targetTx.dedupeKey;
          expect(origDedupeKey, isNotNull);
          final expectedDelta = targetTx.type == 'income'
              ? targetTx.amountMinor
              : -targetTx.amountMinor;

          await txRepo.voidTransaction(
            targetTx.id,
            reason: 'QA void before re-import',
          );

          // Balance on 5001 drops out of reconciliation by exactly targetTx amount.
          final voidedSnap = await balanceService.computeAccountSnapshot(
            accountIds['5001']!,
          );
          expect(voidedSnap.currentBalanceMinor, 153778 - expectedDelta);
          expect(voidedSnap.isReconciled, isFalse);
          expect(voidedSnap.reconciliationDifferenceMinor, -expectedDelta);

          // 3. Re-import all 5 files -> exactly 1 row is non-duplicate, 403/404 are exact_reference.
          final second = await _stageAllFiveFiles(
            importService: importService,
            bankId: ziraatBankId,
            accountIdsBySuffix: accountIds,
          );
          final secondDetail = await importService.getBatchDetail(
            second.batchId,
          );
          final allSecondRows = secondDetail.files
              .expand((f) => f.rows)
              .toList();
          expect(allSecondRows, hasLength(_expectedTotalRows));
          expect(
            allSecondRows.where((r) => r.duplicateStatus == 'none'),
            hasLength(1),
          );
          expect(
            allSecondRows.where((r) => r.duplicateStatus == 'exact_reference'),
            hasLength(_expectedTotalRows - 1),
          );

          // approveAllSafeRows approves ONLY the 1 voided row on 5001 and 0 on the others.
          var totalApproved = 0;
          for (final spec in _goldenSpecs) {
            final approved = await importService.approveAllSafeRows(
              second.fileIdsBySuffix[spec.suffix]!,
            );
            if (spec.suffix == '5001') {
              expect(approved, 1);
            } else {
              expect(approved, 0);
            }
            totalApproved += approved;
          }
          expect(totalApproved, 1);

          final secondCommit = await importService.commitBatch(second.batchId);
          expect(secondCommit.committedTransactions, 1);
          expect(secondCommit.committedTransfers, 0);

          // 4. Audit trail intact: original voided tx preserved, new active tx matches original dedupeKey.
          final finalTxs = await db.select(db.transactions).get();
          expect(finalTxs, hasLength(_expectedCommittedTransactions + 1));

          final preservedVoided = finalTxs.singleWhere(
            (t) => t.id == targetTx.id,
          );
          expect(preservedVoided.isVoided, isTrue);
          expect(preservedVoided.voidedAt, isNotNull);
          expect(preservedVoided.voidReason, 'QA void before re-import');
          expect(
            preservedVoided.dedupeKey,
            '${origDedupeKey}__voided_${targetTx.id}',
          );

          final reimportedTx = finalTxs.singleWhere(
            (t) => !t.isVoided && t.dedupeKey == origDedupeKey,
          );
          expect(reimportedTx.id, isNot(targetTx.id));
          expect(reimportedTx.accountId, targetTx.accountId);
          expect(reimportedTx.amountMinor, targetTx.amountMinor);
          expect(reimportedTx.type, targetTx.type);

          final secondLogs = await importService.getAuditLogs(second.batchId);
          expect(
            secondLogs.any(
              (l) =>
                  l.eventType == 'batch_committed' &&
                  l.detailsJson.contains('"committedTransactions":1'),
            ),
            isTrue,
          );

          // 5. BalanceService matches exact latest statement balances across all 5 accounts again.
          for (final spec in _goldenSpecs) {
            final snap = await balanceService.computeAccountSnapshot(
              accountIds[spec.suffix]!,
            );
            expect(snap.currentBalanceMinor, spec.expectedLatestBalanceMinor);
            expect(snap.reconciliationDifferenceMinor, 0);
            expect(snap.isReconciled, isTrue);
          }
          final totalsAfter = await balanceService.computeTotalsByCurrency(
            activeOnly: true,
          );
          expect(totalsAfter.tryMinor, _expectedCombinedLatestMinor);
          expect(totalsAfter.usdMinor, 0);
        },
      );

      test(
        'rollbackCommittedBatch refuses when linked to receipt or debt payment, succeeds cleanly otherwise',
        () async {
          // Seed a manual pre-existing transaction to verify pre-import balance restoration.
          await txRepo.addIncome(
            accountId: accountIds['5001']!,
            amountMinor: 10000, // 100.00 TRY
            currency: CurrencyCode.tryCurrency,
            date: DateTime(2025, 1, 1),
            description: 'Pre-import balance seed',
          );
          final preImport5001 = await balanceService.computeAccountSnapshot(
            accountIds['5001']!,
          );
          expect(preImport5001.currentBalanceMinor, 10000);

          final staged = await _stageAllFiveFiles(
            importService: importService,
            bankId: ziraatBankId,
            accountIdsBySuffix: accountIds,
          );
          for (final fileId in staged.fileIdsBySuffix.values) {
            await importService.approveAllSafeRows(fileId);
          }
          await importService.commitBatch(staged.batchId);

          final committedTxs = await (db.select(
            db.transactions,
          )..where((t) => t.source.equals('statement_import'))).get();
          expect(committedTxs, hasLength(_expectedCommittedTransactions));
          final sampleTx = committedTxs.first;

          // 1. Refuse rollback when linked to a receipt attachment.
          final tempDir = await Directory.systemTemp.createTemp(
            'whatmash_qa_rcpt_',
          );
          addTearDown(() async {
            if (await tempDir.exists()) {
              await tempDir.delete(recursive: true);
            }
          });
          final receiptSource = File(p.join(tempDir.path, 'receipt.jpg'));
          await receiptSource.writeAsBytes(
            Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
          );
          final receiptService = ReceiptService(
            db,
            baseDirProvider: () async => tempDir,
          );
          final receipt = await receiptService.attachFromFile(
            sourceFile: receiptSource,
            transactionId: sampleTx.id,
          );

          await expectLater(
            importService.rollbackCommittedBatch(
              staged.batchId,
              reason: 'Should fail due to receipt',
            ),
            throwsA(
              isA<ProtectedEntityException>().having(
                (e) => e.code,
                'code',
                'linked_receipt_attachment',
              ),
            ),
          );

          // Detach/delete receipt (explicit confirmation for linked receipt) so we can test debt payment protection.
          await receiptService.deleteReceipt(
            receipt.id,
            confirmLinkedDeletion: true,
          );

          // 2. Refuse rollback when linked to a debt payment.
          final debtId = await debtRepo.createDebt(
            counterparty: 'QA Lender',
            principalMinor: 50000,
            currency: CurrencyCode.tryCurrency,
            direction: 'owed_by_me',
            createdDate: DateTime(2026, 1, 1),
          );
          final dpId = await db
              .into(db.debtPayments)
              .insert(
                DebtPaymentsCompanion.insert(
                  debtId: debtId,
                  accountId: Value(sampleTx.accountId),
                  amountMinor: sampleTx.amountMinor,
                  currency: sampleTx.currency,
                  paymentDate: sampleTx.date,
                  paymentKind: const Value('cash_payment'),
                  cashTransactionId: Value(sampleTx.id),
                ),
              );

          await expectLater(
            importService.rollbackCommittedBatch(
              staged.batchId,
              reason: 'Should fail due to debt payment',
            ),
            throwsA(
              isA<ProtectedEntityException>().having(
                (e) => e.code,
                'code',
                'linked_debt_payment',
              ),
            ),
          );

          // Clean up the synthetic link, then rollback must succeed atomically.
          await (db.delete(
            db.debtPayments,
          )..where((p) => p.id.equals(dpId))).go();

          await importService.rollbackCommittedBatch(
            staged.batchId,
            reason: 'QA clean rollback check',
          );

          final postRollbackBatch = await importService.getBatchDetail(
            staged.batchId,
          );
          expect(postRollbackBatch.batch.status, 'rolled_back');
          expect(
            postRollbackBatch.auditLogs.any(
              (l) => l.eventType == 'batch_rolled_back',
            ),
            isTrue,
          );

          // Only the pre-import manual seed transaction remains; zero transfers.
          final remainingTxs = await db.select(db.transactions).get();
          expect(remainingTxs, hasLength(1));
          expect(remainingTxs.single.description, 'Pre-import balance seed');
          expect(await db.select(db.transfers).get(), isEmpty);

          // Exact pre-import balances restored across all 5 accounts.
          final restored5001 = await balanceService.computeAccountSnapshot(
            accountIds['5001']!,
          );
          expect(restored5001.currentBalanceMinor, 10000);
          for (final suffix in ['5007', '5002', '5005', '5008']) {
            final snap = await balanceService.computeAccountSnapshot(
              accountIds[suffix]!,
            );
            expect(snap.currentBalanceMinor, 0);
          }
        },
      );
    },
  );

  group('Ziraat Local Original Workbooks (optional, PII-free assertions)', () {
    test('matches golden invariants if original local workbooks exist', () async {
      final localDirPath = Platform.environment[_localZiraatDirEnv];
      if (localDirPath == null || localDirPath.trim().isEmpty) {
        markTestSkipped(
          'Set $_localZiraatDirEnv to a local directory with 5 private Ziraat XLSX exports to run optional local verification; skipping cleanly.',
        );
        return;
      }
      final localDir = Directory(localDirPath.trim());
      if (!localDir.existsSync()) {
        markTestSkipped(
          '$_localZiraatDirEnv directory does not exist; skipping cleanly.',
        );
        return;
      }
      final existing =
          localDir
              .listSync()
              .whereType<File>()
              .where((f) => p.extension(f.path).toLowerCase() == '.xlsx')
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));

      if (existing.length != _goldenSpecs.length) {
        markTestSkipped(
          'Local original workbooks absent (${existing.length}/${_goldenSpecs.length} in $_localZiraatDirEnv); skipping cleanly.',
        );
        return;
      }

      final localDb = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(() async => localDb.close());
      final localBankRepo = BankAccountRepository(localDb);
      final localImportService = StatementImportService(localDb);
      final localBankId = await localBankRepo.createBank(name: 'Ziraat Local');
      final localAccountIds = await _createZiraatAccounts(
        localBankRepo,
        localBankId,
      );

      final localRegistry = StatementParserRegistry();
      var totalRows = 0;
      var totalChainMismatches = 0;
      var totalOpening = 0;
      var totalLatest = 0;

      final batchId = await localImportService.createBatch();
      for (final file in existing) {
        final bytes = await file.readAsBytes();
        final parsed = localRegistry.parseFile(
          fileName: p.basename(file.path),
          bytes: bytes,
        );
        expect(parsed.parserName, 'generic_excel_statement_parser');
        expect(parsed.detectedBankName, 'Ziraat Bankası');
        expect(parsed.sections, hasLength(1));

        final section = parsed.sections.single;
        totalRows += section.rows.length;
        totalChainMismatches += section.chainMismatchCount;
        totalOpening += section.reportedOpeningBalanceMinor ?? 0;
        totalLatest += section.reportedClosingBalanceMinor ?? 0;

        final detectedId = section.detectedAccountIdentifier ?? '';
        final matchingSuffix = _goldenSpecs
            .map((s) => s.suffix)
            .firstWhere(
              (suf) => detectedId.endsWith(suf),
              orElse: () => fail('Unmatched local workbook suffix'),
            );

        await localImportService.stageFileBytes(
          batchId: batchId,
          fileName: 'local_$matchingSuffix.xlsx',
          bytes: bytes,
          bankId: localBankId,
          accountId: localAccountIds[matchingSuffix],
        );
      }

      // Strictly numeric invariants only — NEVER print names, IBANs, or descriptions!
      expect(totalRows, _expectedTotalRows);
      expect(totalChainMismatches, 0);
      expect(totalLatest, _expectedCombinedLatestMinor);
      expect(totalOpening, _expectedCombinedOpeningMinor);

      final detail = await localImportService.getBatchDetail(batchId);
      expect(detail.preview.conflictFilesCount, 0);
      expect(detail.preview.discrepancyFilesCount, 0);
      expect(detail.preview.uncertainRowsCount, 0);
      expect(detail.preview.matchedTransferPairsCount, _expectedVirmanPairs);
    });
  });
}
