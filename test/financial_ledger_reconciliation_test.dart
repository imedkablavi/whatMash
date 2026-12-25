import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/balance_service.dart';
import 'package:whatmash/services/lan_diagnostic_service.dart';
import 'package:whatmash/services/statements/statement_import_service.dart';

Uint8List _csv(String text) => Uint8List.fromList(utf8.encode(text));

Future<Map<String, dynamic>> _callDiagTool(
  LanDiagnosticService service,
  String tool,
) async {
  final session = await service.startSession(bindAddress: '127.0.0.1');
  final client = HttpClient()..badCertificateCallback = (_, _, _) => true;
  try {
    final pairReq = await client.postUrl(
      Uri.parse('https://127.0.0.1:${session.port}/pair'),
    );
    pairReq.headers.contentType = ContentType.json;
    pairReq.write(
      jsonEncode({
        'sessionId': session.sessionId,
        'pairingSecret': session.pairingSecret,
        'clientName': 'reconciliation-test',
      }),
    );
    final pairRes = await pairReq.close();
    final pairBody =
        jsonDecode(await pairRes.transform(utf8.decoder).join())
            as Map<String, dynamic>;
    final token = pairBody['sessionToken'] as String;

    final req = await client.getUrl(
      Uri.parse('https://127.0.0.1:${session.port}/api/v1/tools/$tool'),
    );
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    final res = await req.close();
    return jsonDecode(await res.transform(utf8.decoder).join())
        as Map<String, dynamic>;
  } finally {
    client.close(force: true);
    await service.stopSession(reason: 'test_done');
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late BalanceService balanceService;
  late BankAccountRepository bankRepo;
  late TransactionRepository txRepo;
  late StatementImportService importService;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    balanceService = BalanceService(db);
    bankRepo = BankAccountRepository(db, balanceService: balanceService);
    txRepo = TransactionRepository(db);
    importService = StatementImportService(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('Canonical balance scope & bank/dashboard invariants', () {
    test(
      'bank active total == sum(activeAccounts), overall available excludes inactive/archived accounts and inactive banks, TRY & USD stay separate',
      () async {
        final activeBankId = await bankRepo.createBank(name: 'Ziraat');
        final inactiveBankId = await bankRepo.createBank(
          name: 'OldBank',
          isActive: false,
        );

        final a5001 = await bankRepo.createAccount(
          bankId: activeBankId,
          name: 'Ziraat 5001',
          maskedAccountNumber: '****5001',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 153700, // +1,537.00 TRY
        );
        await txRepo.addExpense(
          accountId: a5001,
          amountMinor: 6900, // -69.00 TRY -> +1,468.00 TRY
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 10),
        );
        final a5007 = await bankRepo.createAccount(
          bankId: activeBankId,
          name: 'Ziraat 5007',
          maskedAccountNumber: '****5007',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 0,
        );
        await txRepo.addExpense(
          accountId: a5007,
          amountMinor: 5000, // -50.00 TRY
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 10),
        );
        final a5008 = await bankRepo.createAccount(
          bankId: activeBankId,
          name: 'Ziraat 5008',
          maskedAccountNumber: '****5008',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 0,
        );
        await txRepo.addExpense(
          accountId: a5008,
          amountMinor: 139000, // -1,390.00 TRY
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 10),
        );
        await bankRepo.createAccount(
          bankId: activeBankId,
          name: 'Ziraat USD',
          currency: CurrencyCode.usd,
          openingBalanceMinor: 25000, // $250.00
        );
        final archivedAcc = await bankRepo.createAccount(
          bankId: activeBankId,
          name: 'Old Archived TRY',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 999900,
        );
        await bankRepo.archiveAccount(archivedAcc);

        await bankRepo.createAccount(
          bankId: activeBankId,
          name: 'Inactive TRY',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 55500,
          isActive: false,
        );
        await bankRepo.createAccount(
          bankId: inactiveBankId,
          name: 'Inactive Bank TRY',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 77700,
        );

        final banks = await bankRepo.watchBanksWithAccounts().first;
        final ziraat = banks.singleWhere((b) => b.bank.id == activeBankId);
        // Active Ziraat TRY = 1468.00 - 50.00 - 1390.00 = +28.00 TRY (2800 minor)
        expect(ziraat.activeAccounts, hasLength(4));
        expect(ziraat.inactiveOrArchivedAccounts, hasLength(2));
        expect(ziraat.totals.tryMinor, 2800);
        expect(ziraat.totals.usdMinor, 25000);
        expect(
          ziraat.totals.tryMinor,
          ziraat.activeAccounts
              .where((a) => a.currency == CurrencyCode.tryCurrency)
              .fold<int>(0, (sum, a) => sum + a.currentBalanceMinor),
        );
        expect(ziraat.allAccountsTotals.tryMinor, 2800 + 999900 + 55500);

        final overall = await balanceService.computeTotalsByCurrency(
          activeOnly: true,
        );
        expect(overall.tryMinor, 2800);
        expect(overall.usdMinor, 25000);
      },
    );

    test(
      'opening-balance anchor, voided exclusion, future separation, and historical asOf',
      () async {
        final bankId = await bankRepo.createBank(name: 'TestBank');
        final anchorLocal = DateTime(2026, 12, 10, 15, 0);
        final accId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'Anchored TRY',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 100000, // 1,000.00 TRY
          openingBalanceDate: anchorLocal,
          openingBalanceSource: 'bank_confirmed',
        );

        // Strictly before anchor day -> excluded from current & future.
        await txRepo.addIncome(
          accountId: accId,
          amountMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 9, 23, 59),
        );
        // Same day as anchor (earlier hour) -> included.
        await txRepo.addIncome(
          accountId: accId,
          amountMinor: 20000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 10, 8, 0),
        );
        // Voided tx -> excluded.
        final voidTxId = await txRepo.addExpense(
          accountId: accId,
          amountMinor: 15000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 11, 10, 0),
        );
        await txRepo.voidTransaction(voidTxId, reason: 'duplicate test');
        // Future movement (strictly after asOf) -> separated.
        await txRepo.addExpense(
          accountId: accId,
          amountMinor: 30000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 20, 9, 0),
        );

        final snapNow = await balanceService.computeAccountSnapshot(
          accId,
          asOf: DateTime(2026, 12, 15),
        );
        expect(snapNow.preAnchorMovementCount, 1);
        expect(snapNow.voidedMovementCount, 1);
        expect(snapNow.postedIncomeMinor, 20000);
        expect(snapNow.postedExpenseMinor, 0);
        expect(snapNow.currentBalanceMinor, 120000);
        expect(snapNow.futureScheduledDeltaMinor, -30000);
        expect(snapNow.projectedBalanceMinor, 90000);

        // Historical asOf covering Dec 20 includes the Dec 20 movement.
        final snapDec20 = await balanceService.computeAccountSnapshot(
          accId,
          asOf: DateTime(2026, 12, 20),
        );
        expect(snapDec20.currentBalanceMinor, 90000);
        expect(snapDec20.futureScheduledMovementCount, 0);
      },
    );

    test(
      'LanDiagnosticService uses canonical BalanceService and exposes non-PII import diagnostics',
      () async {
        final bankId = await bankRepo.createBank(name: 'PrivateBankName');
        final accId = await bankRepo.createAccount(
          bankId: bankId,
          name: 'SecretAccountLabel',
          maskedAccountNumber: '****5001',
          currency: CurrencyCode.tryCurrency,
          openingBalanceMinor: 100000,
          openingBalanceDate: DateTime(2026, 12, 10),
        );
        await txRepo.addIncome(
          accountId: accId,
          amountMinor: 50000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 9), // pre-anchor
        );
        final vId = await txRepo.addExpense(
          accountId: accId,
          amountMinor: 10000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 12, 11),
        );
        await txRepo.voidTransaction(vId, reason: 'voided');
        await txRepo.addIncome(
          accountId: accId,
          amountMinor: 25000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime.now().add(const Duration(days: 10)),
        );

        final diagService = LanDiagnosticService(
          db,
          balanceService: balanceService,
        );
        final expectedSnap = await balanceService.computeAccountSnapshot(accId);
        final resp = await _callDiagTool(
          diagService,
          'get_masked_account_summary',
        );
        final rawText = jsonEncode(resp);
        expect(rawText, isNot(contains('PrivateBankName')));
        expect(rawText, isNot(contains('SecretAccountLabel')));

        final data = resp['data'] as Map<String, dynamic>;
        final accEntry =
            (data['accounts'] as List).single as Map<String, dynamic>;
        expect(
          accEntry['currentBalanceMinor'],
          expectedSnap.currentBalanceMinor,
        );
        expect(accEntry['currentBalanceMinor'], 100000);
        expect(
          accEntry['futureScheduledDeltaMinor'],
          expectedSnap.futureScheduledDeltaMinor,
        );
        expect(accEntry['voidedMovementCount'], 1);
        expect(accEntry['preAnchorMovementCount'], 1);
        expect(
          (data['activeAvailableTotals'] as Map<String, dynamic>)['tryMinor'],
          100000,
        );

        await diagService.dispose();
      },
    );
  });

  group('Strict transfer commit gate & reconciliation', () {
    test(
      '6 unmatched internal transfer candidates cannot disappear into a committed batch',
      () async {
        final bankId = await bankRepo.createBank(name: 'Ziraat');
        final a5001 = await bankRepo.createAccount(
          bankId: bankId,
          name: 'Ziraat 5001',
          maskedAccountNumber: '****5001',
          currency: CurrencyCode.tryCurrency,
        );
        await bankRepo.createAccount(
          bankId: bankId,
          name: 'Ziraat 5002',
          maskedAccountNumber: '****5002',
          currency: CurrencyCode.tryCurrency,
        );

        final batchId = await importService.createBatch();
        final fileId = (await importService.stageFileBytes(
          batchId: batchId,
          fileName: 'six_unmatched.csv',
          bytes: _csv(
            'Tarih;Fiş No;Açıklama;İşlem Tutarı;Para Birimi\n'
            '10.12.2026;T1;VIRMAN ****5002;-100.00;TRY\n'
            '11.12.2026;T2;VIRMAN ****5002;-200.00;TRY\n'
            '12.12.2026;T3;VIRMAN ****5002;-300.00;TRY\n'
            '13.12.2026;T4;VIRMAN ****5002;-400.00;TRY\n'
            '14.12.2026;T5;VIRMAN ****5002;-500.00;TRY\n'
            '15.12.2026;T6;VIRMAN ****5002;-600.00;TRY\n',
          ),
          bankId: bankId,
          accountId: a5001,
        )).single;

        await importService.approveAllSafeRows(fileId);
        final detail = await importService.getBatchDetail(batchId);
        expect(detail.preview.unmatchedTransferCandidatesCount, 6);
        expect(detail.preview.unresolvedInternalTransfersCount, 6);
        expect(detail.preview.canCommitNormally, isFalse);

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
        expect(
          (await importService.getBatchDetail(batchId)).batch.status,
          'staging',
        );
        expect(await db.select(db.transactions).get(), isEmpty);
        expect(await db.select(db.transfers).get(), isEmpty);
      },
    );

    test('pending non-duplicate row prevents silent finalization', () async {
      final bankId = await bankRepo.createBank(name: 'Ziraat');
      final a5001 = await bankRepo.createAccount(
        bankId: bankId,
        name: 'Ziraat 5001',
        currency: CurrencyCode.tryCurrency,
      );
      final batchId = await importService.createBatch();
      await importService.stageFileBytes(
        batchId: batchId,
        fileName: 'pending.csv',
        bytes: _csv(
          'Tarih;Fiş No;Açıklama;İşlem Tutarı;Para Birimi\n'
          '10.12.2026;R1;MARKET ALISVERISI;-50.00;TRY\n',
        ),
        bankId: bankId,
        accountId: a5001,
      );

      final detail = await importService.getBatchDetail(batchId);
      expect(detail.preview.pendingReviewRowsCount, 1);

      await expectLater(
        () => importService.commitBatch(batchId),
        throwsA(
          isA<ValidationException>().having(
            (e) => e.code,
            'code',
            'unresolved_pending_rows',
          ),
        ),
      );
      expect(
        (await importService.getBatchDetail(batchId)).batch.status,
        'staging',
      );
    });
  });
}
