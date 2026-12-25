import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/core/statements/statement_parser_registry.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/statements/statement_import_service.dart';

AppDatabase _openMemoryDb() => AppDatabase.forTesting(
  DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true),
);

AppDatabase _openFileDb(File file) => AppDatabase.forTesting(
  DatabaseConnection(NativeDatabase(file), closeStreamsSynchronously: true),
);

void main() {
  // ---------------------------------------------------------------------------
  // 1. Database fault injection
  // ---------------------------------------------------------------------------
  group('Database fault injection', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('whatmash_db_fault_qa_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('invalid FK insert directly into transactions is rejected', () async {
      final db = _openMemoryDb();
      addTearDown(() async => db.close());

      await expectLater(
        db
            .into(db.transactions)
            .insert(
              TransactionsCompanion.insert(
                type: 'expense',
                accountId: 99999,
                amountMinor: 1000,
                currency: 'TRY',
                date: DateTime(2026, 6, 1),
              ),
            ),
        throwsA(isA<SqliteException>()),
      );
      expect(await db.select(db.transactions).get(), isEmpty);
    });

    test('missing account and missing category are rejected', () async {
      final db = _openMemoryDb();
      addTearDown(() async => db.close());

      final bankRepo = BankAccountRepository(db);
      final txRepo = TransactionRepository(db);

      final bankId = await bankRepo.createBank(name: 'Test Bank');
      final accId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'TRY Main',
        currency: CurrencyCode.tryCurrency,
      );

      await expectLater(
        txRepo.addExpense(
          accountId: 88888,
          amountMinor: 500,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 1),
        ),
        throwsA(isA<ValidationException>()),
      );

      await expectLater(
        txRepo.addExpense(
          accountId: accId,
          amountMinor: 500,
          currency: CurrencyCode.tryCurrency,
          categoryId: 77777,
          date: DateTime(2026, 6, 1),
        ),
        throwsA(isA<ValidationException>()),
      );

      expect(await db.select(db.transactions).get(), isEmpty);
    });

    test('duplicate dedupeKey is rejected', () async {
      final db = _openMemoryDb();
      addTearDown(() async => db.close());

      final bankRepo = BankAccountRepository(db);
      final txRepo = TransactionRepository(db);
      final bankId = await bankRepo.createBank(name: 'Test Bank');
      final accId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'TRY Main',
        currency: CurrencyCode.tryCurrency,
      );

      await txRepo.addIncome(
        accountId: accId,
        amountMinor: 1000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 6, 1),
        dedupeKey: 'qa-dedupe-001',
      );

      await expectLater(
        txRepo.addIncome(
          accountId: accId,
          amountMinor: 1000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 6, 1),
          dedupeKey: 'qa-dedupe-001',
        ),
        throwsA(isA<DuplicateOperationException>()),
      );

      expect(await db.select(db.transactions).get(), hasLength(1));
    });

    test('rolled-back transaction leaves zero partial state', () async {
      final db = _openMemoryDb();
      addTearDown(() async => db.close());

      final bankRepo = BankAccountRepository(db);
      final bankId = await bankRepo.createBank(name: 'Rollback Bank');
      final accId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'TRY Main',
        currency: CurrencyCode.tryCurrency,
      );

      await expectLater(
        db.transaction(() async {
          await db
              .into(db.transactions)
              .insert(
                TransactionsCompanion.insert(
                  type: 'income',
                  accountId: accId,
                  amountMinor: 50000,
                  currency: 'TRY',
                  description: const Value('Should Roll Back'),
                  date: DateTime(2026, 6, 1),
                ),
              );
          throw StateError('Simulated mid-transaction crash');
        }),
        throwsA(isA<StateError>()),
      );

      expect(await db.select(db.transactions).get(), isEmpty);
    });

    test('corrupted temporary SQLite file fails cleanly on query', () async {
      final corruptFile = File(p.join(tempDir.path, 'corrupt.sqlite'));
      await corruptFile.writeAsBytes(
        utf8.encode('NOT A VALID SQLITE DATABASE HEADER - CORRUPT BYTES'),
        flush: true,
      );

      final db = _openFileDb(corruptFile);
      addTearDown(() async {
        try {
          await db.close();
        } catch (_) {}
      });

      await expectLater(
        db.select(db.banks).get(),
        throwsA(isA<SqliteException>()),
      );
    });
  });

  // ---------------------------------------------------------------------------
  // 2. Statement import fault injection
  // ---------------------------------------------------------------------------
  group('Statement import fault injection (zero live DB writes)', () {
    late AppDatabase db;
    late BankAccountRepository bankRepo;
    late StatementImportService importSvc;
    late StatementParserRegistry registry;
    late int bankId;
    late int tryAccId;

    setUp(() async {
      db = _openMemoryDb();
      bankRepo = BankAccountRepository(db);
      registry = StatementParserRegistry();
      importSvc = StatementImportService(db, parserRegistry: registry);
      bankId = await bankRepo.createBank(name: 'Ziraat Bankası');
      tryAccId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'Ziraat TRY',
        currency: CurrencyCode.tryCurrency,
        maskedAccountNumber: '****5001',
      );
    });

    tearDown(() async => db.close());

    Future<void> expectNoLiveWrites() async {
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(await db.select(db.transfers).get(), isEmpty);
    }

    test(
      'empty file returns empty_file warning with zero live writes',
      () async {
        final parsed = registry.parseFile(
          fileName: 'empty.csv',
          bytes: Uint8List(0),
        );
        expect(parsed.sections, isEmpty);
        expect(parsed.warnings, contains('empty_file'));

        final batchId = await importSvc.createBatch();
        await importSvc.stageFileBytes(
          batchId: batchId,
          fileName: 'empty.csv',
          bytes: Uint8List(0),
          bankId: bankId,
          accountId: tryAccId,
        );
        await expectNoLiveWrites();
      },
    );

    test('corrupt XLSX bytes fail safely with zero live writes', () async {
      final corruptXlsx = Uint8List.fromList([
        0x50,
        0x4B,
        0x03,
        0x04,
        0xFF,
        0xFE,
        0x00,
        0x01,
        0xDE,
        0xAD,
        0xBE,
        0xEF,
      ]);
      final parsed = registry.parseFile(
        fileName: 'corrupt.xlsx',
        bytes: corruptXlsx,
        bankNameHint: 'Ziraat Bankası',
      );
      expect(parsed.sections.fold<int>(0, (sum, s) => sum + s.rows.length), 0);
      expect(parsed.warnings, isNotEmpty);

      final batchId = await importSvc.createBatch();
      await importSvc.stageFileBytes(
        batchId: batchId,
        fileName: 'corrupt.xlsx',
        bytes: corruptXlsx,
        bankId: bankId,
        accountId: tryAccId,
      );
      await expectNoLiveWrites();
    });

    test('invalid ZIP bytes pretending to be XLSX fail safely', () async {
      final invalidZip = Uint8List.fromList(utf8.encode('garbage-zip-data!!'));
      final parsed = registry.parseFile(
        fileName: 'fake.xlsx',
        bytes: invalidZip,
      );
      expect(parsed.sections.fold<int>(0, (sum, s) => sum + s.rows.length), 0);
      expect(parsed.warnings, isNotEmpty);
      await expectNoLiveWrites();
    });

    test(
      'oversized CSV (> 20 MB) throws statement_file_too_large before staging',
      () async {
        final batchId = await importSvc.createBatch();
        final oversized = Uint8List(
          StatementImportService.maxStatementFileBytes + 1,
        );

        await expectLater(
          importSvc.stageFileBytes(
            batchId: batchId,
            fileName: 'huge.csv',
            bytes: oversized,
            bankId: bankId,
            accountId: tryAccId,
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'statement_file_too_large',
            ),
          ),
        );
        expect(await db.select(db.statementImportFiles).get(), isEmpty);
        await expectNoLiveWrites();
      },
    );

    test(
      'missing required columns produce no valid transaction rows & require mapping',
      () async {
        const csv = 'Note;Tag;Memo\nHello;World;Foo\nBar;Baz;Qux\n';
        final parsed = registry.parseFile(
          fileName: 'missing_cols.csv',
          bytes: Uint8List.fromList(utf8.encode(csv)),
        );
        expect(parsed.requiresManualMapping, isTrue);
        for (final section in parsed.sections) {
          final validRows = section.rows.where(
            (r) =>
                !r.isUncertain &&
                r.transactionDate != null &&
                (r.creditMinor != null || r.debitMinor != null),
          );
          expect(validRows, isEmpty);
        }
        await expectNoLiveWrites();
      },
    );

    test('repeated headers do not crash or write live transactions', () async {
      const csv =
          'Tarih;Tarih;Açıklama;Tutar;Tutar\n'
          '01.06.2026;01.06.2026;Test;-100,00;-100,00\n';
      final batchId = await importSvc.createBatch();
      final fileIds = await importSvc.stageFileBytes(
        batchId: batchId,
        fileName: 'repeated_headers.csv',
        bytes: Uint8List.fromList(utf8.encode(csv)),
        bankId: bankId,
        accountId: tryAccId,
      );
      expect(fileIds, isNotEmpty);
      await expectNoLiveWrites();
    });

    test('malformed date row is not valid and writes zero live rows', () async {
      const csv =
          'Tarih;Açıklama;Tutar\n'
          '99/99/2026;Bad Date Entry;-50,00\n'
          'not-a-date;Second Bad;-25,00\n';
      final parsed = registry.parseFile(
        fileName: 'bad_dates.csv',
        bytes: Uint8List.fromList(utf8.encode(csv)),
      );
      final allRows = parsed.sections.expand((s) => s.rows).toList();
      expect(
        allRows.where((r) => !r.isUncertain && r.transactionDate != null),
        isEmpty,
      );

      final batchId = await importSvc.createBatch();
      await importSvc.stageFileBytes(
        batchId: batchId,
        fileName: 'bad_dates.csv',
        bytes: Uint8List.fromList(utf8.encode(csv)),
        bankId: bankId,
        accountId: tryAccId,
      );
      await expectNoLiveWrites();
    });

    test(
      'currency mismatch against selected TRY account returns conflict',
      () async {
        final bank = (await bankRepo.getBankById(bankId))!;
        final account = (await bankRepo.getAccountById(tryAccId))!;

        final status = importSvc.validateAccountIdentity(
          selectedAccount: account,
          selectedBank: bank,
          detectedAccountIdentifier: '****5001',
          detectedCurrency: CurrencyCode.usd,
        );
        expect(status, 'conflict');

        const usdCsv =
            'Tarih;Açıklama;Tutar;Döviz\n'
            '01.06.2026;USD Statement Row;-100,00;USD\n';
        final batchId = await importSvc.createBatch();
        await importSvc.stageFileBytes(
          batchId: batchId,
          fileName: 'usd_into_try.csv',
          bytes: Uint8List.fromList(utf8.encode(usdCsv)),
          bankId: bankId,
          accountId: tryAccId,
        );
        final detail = await importSvc.getBatchDetail(batchId);
        expect(detail.files, isNotEmpty);
        await expectNoLiveWrites();
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 3. Backup / Restore fault injection
  // ---------------------------------------------------------------------------
  group('Backup & Restore fault injection (live DB stays untouched)', () {
    late Directory tempDir;
    late AppDatabase db;
    late BackupService backupSvc;
    late int bankId;
    late int accId;
    late int originalTxId;

    setUp(() async {
      tempDir = Directory.systemTemp.createTempSync('whatmash_backup_fault_');
      db = _openMemoryDb();
      backupSvc = BackupService(db);

      final bankRepo = BankAccountRepository(db);
      final txRepo = TransactionRepository(db);
      bankId = await bankRepo.createBank(name: 'Live Safety Bank');
      accId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'Live Account',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 12345,
      );
      originalTxId = await txRepo.addIncome(
        accountId: accId,
        amountMinor: 50000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 6, 1),
        description: 'DO NOT LOSE ME',
      );
    });

    tearDown(() async {
      await db.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    Future<void> expectLiveDbUntouched() async {
      final banks = await db.select(db.banks).get();
      final accounts = await db.select(db.accounts).get();
      final txs = await db.select(db.transactions).get();
      expect(banks.map((b) => b.id), [bankId]);
      expect(accounts.map((a) => a.id), [accId]);
      expect(txs.map((t) => t.id), [originalTxId]);
      expect(txs.single.description, 'DO NOT LOSE ME');
      expect(txs.single.amountMinor, 50000);
    }

    test(
      'wrong password fails with decryption_failed and leaves live DB intact',
      () async {
        final encrypted = await backupSvc.exportToJsonString(
          password: 'correct-password-123',
        );
        await expectLater(
          backupSvc.restoreFromRawString(
            encrypted,
            password: 'wrong-password-999',
          ),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              'decryption_failed',
            ),
          ),
        );
        await expectLiveDbUntouched();
      },
    );

    test('corrupt ciphertext and corrupt envelope fail cleanly', () async {
      final encrypted = await backupSvc.exportToJsonString(
        password: 'strong-password-123',
      );
      final envelope = jsonDecode(encrypted) as Map<String, dynamic>;
      final tampered = Map<String, dynamic>.from(envelope)
        ..['ciphertextB64'] = base64Encode(
          utf8.encode('corrupted-cipher-bytes'),
        );

      await expectLater(
        backupSvc.restoreFromRawString(
          jsonEncode(tampered),
          password: 'strong-password-123',
        ),
        throwsA(
          isA<BackupException>().having(
            (e) => e.code,
            'code',
            'decryption_failed',
          ),
        ),
      );

      final missingFields = jsonEncode({
        'format': BackupService.encryptedFormat,
        'kdf': 'PBKDF2-HMAC-SHA256',
      });
      await expectLater(
        backupSvc.restoreFromRawString(
          missingFields,
          password: 'strong-password-123',
        ),
        throwsA(isA<BackupException>()),
      );

      await expectLiveDbUntouched();
    });

    test(
      'unsupported future schema version is rejected before DB mutation',
      () async {
        final plain = await backupSvc.exportToJsonString();
        final decoded = jsonDecode(plain) as Map<String, dynamic>;
        decoded['schemaVersion'] = BackupService.currentSchemaVersion + 10;

        await expectLater(
          backupSvc.restoreFromRawString(jsonEncode(decoded)),
          throwsA(isA<BackupException>()),
        );
        await expectLiveDbUntouched();
      },
    );

    test(
      'missing or tampered attachment binary fails cleanly or degrades safely',
      () async {
        final attachmentsDir = Directory(p.join(tempDir.path, 'receipts'));
        await attachmentsDir.create(recursive: true);

        // Register a receipt row whose underlying file is missing on disk.
        await db
            .into(db.receiptAttachments)
            .insert(
              ReceiptAttachmentsCompanion.insert(
                transactionId: Value(originalTxId),
                fileName: 'missing.jpg',
                relativePath: 'receipts/missing_stored.jpg',
                mimeType: 'image/jpeg',
                fileSizeBytes: 1234,
                sha256: 'a' * 64,
              ),
            );

        // Export should skip missing file gracefully rather than crash.
        final exportedPlain = await backupSvc.exportToJsonString(
          attachmentsBaseDir: attachmentsDir,
        );
        final root = jsonDecode(exportedPlain) as Map<String, dynamic>;
        expect(root.containsKey('attachments'), isFalse);

        // Now inject a tampered attachment payload whose sha256 mismatches bytes.
        final tampered = Map<String, dynamic>.from(root)
          ..['attachments'] = {
            'receipts/missing_stored.jpg': {
              'sha256': 'b' * 64,
              'fileSizeBytes': 5,
              'bytesB64': base64Encode(utf8.encode('hello')),
            },
          };

        await expectLater(
          backupSvc.restoreFromRawString(
            jsonEncode(tampered),
            attachmentsBaseDir: attachmentsDir,
          ),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              'attachment_checksum_mismatch',
            ),
          ),
        );
        await expectLiveDbUntouched();
      },
    );

    test(
      'interrupted/corrupted restore referencing broken FK leaves live DB completely untouched',
      () async {
        final plain = await backupSvc.exportToJsonString();
        final root = jsonDecode(plain) as Map<String, dynamic>;
        final data = root['data'] as Map<String, dynamic>;
        // Inject a broken transaction pointing to a non-existent accountId.
        final txList = List<Map<String, dynamic>>.from(
          data['transactions'] as List,
        );
        txList.add({
          ...txList.first,
          'id': 999,
          'accountId': 424242,
          'description': 'BROKEN FK TX',
        });
        data['transactions'] = txList;

        final safetyFile = File(
          p.join(tempDir.path, BackupService.safetyBackupFileName),
        );
        await expectLater(
          backupSvc.restoreFromRawString(
            jsonEncode(root),
            safetyBackupFile: safetyFile,
            safetyPassword: 'safety-password-123',
          ),
          throwsA(isA<BackupException>()),
        );

        // Live DB untouched and no partial backup wipe happened.
        await expectLiveDbUntouched();
      },
    );
  });
}
