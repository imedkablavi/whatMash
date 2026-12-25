import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart'
    show OpeningDetails, QueryExecutorUser, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/budget_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/recurring_repository.dart';
import 'package:whatmash/data/repositories/savings_repository.dart';
import 'package:whatmash/data/repositories/split_transaction_repository.dart';
import 'package:whatmash/data/repositories/subscription_repository.dart';
import 'package:whatmash/data/repositories/todo_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/calendar_service.dart';
import 'package:whatmash/services/monthly_review_service.dart';
import 'package:whatmash/services/receipt_service.dart';

class _V4RawUser implements QueryExecutorUser {
  const _V4RawUser();

  @override
  int get schemaVersion => 4;

  @override
  Future<void> beforeOpen(dynamic executor, OpeningDetails details) async {}
}

dynamic _canonicalize(dynamic value) {
  if (value is Map) {
    final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
    return {for (final k in sortedKeys) k: _canonicalize(value[k])};
  }
  if (value is List) return value.map(_canonicalize).toList();
  return value;
}

String _sha256Checksum(Map<String, List<Map<String, dynamic>>> data) {
  return crypto.sha256
      .convert(utf8.encode(jsonEncode(_canonicalize(data))))
      .toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ---------------------------------------------------------------------------
  // 1. Receipts Service
  // ---------------------------------------------------------------------------
  group('ReceiptService — Storage, Validation, Integrity & Orphan Safety', () {
    late AppDatabase db;
    late Directory tempDir;
    late ReceiptService receiptService;
    late BankAccountRepository bankRepo;
    late TransactionRepository txRepo;

    late int tryAccId;
    late int catFoodId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      tempDir = await Directory.systemTemp.createTemp('wm_receipts_test_');
      receiptService = ReceiptService(db, baseDirProvider: () async => tempDir);
      bankRepo = BankAccountRepository(db);
      txRepo = TransactionRepository(db);

      final bankId = await bankRepo.createBank(name: 'Ziraat Bankası');
      tryAccId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'TL Ana',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 100000,
      );
      final cats = await db.select(db.categories).get();
      catFoodId = cats.firstWhere((c) => c.nameTr == 'Yemek').id;
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('Honest disclosure constant filesEncryptedAtRest is false', () {
      expect(ReceiptService.filesEncryptedAtRest, isFalse);
    });

    test(
      'Attach image bytes and PDF file into <tempDir>/receipts/ with matching SHA-256',
      () async {
        final pngBytes = Uint8List.fromList([
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
          0x00,
          0x01,
          0x02,
          0x03,
          0x04,
          0x05,
          0x06,
          0x07,
        ]);
        final expectedPngHash = crypto.sha256.convert(pngBytes).toString();

        final imgReceipt = await receiptService.attachFromBytes(
          bytes: pngBytes,
          originalFileName: 'market_fis.png',
          categoryId: catFoodId,
          receiptDate: DateTime(2026, 5, 10),
          notes: 'Market fişi',
        );

        expect(imgReceipt.mimeType, 'image/png');
        expect(imgReceipt.fileName, 'market_fis.png');
        expect(imgReceipt.fileSizeBytes, pngBytes.length);
        expect(imgReceipt.sha256, expectedPngHash);

        final storedImg = await receiptService.resolveFile(imgReceipt);
        final receiptsRoot = p.join(tempDir.path, 'receipts');
        expect(p.isWithin(receiptsRoot, storedImg.path), isTrue);
        expect(await storedImg.exists(), isTrue);
        expect(await storedImg.readAsBytes(), equals(pngBytes));

        // Attach PDF via attachFromFile.
        final sourcePdfDir = await Directory.systemTemp.createTemp(
          'wm_pdf_src_',
        );
        try {
          final pdfContent = utf8.encode(
            '%PDF-1.4\n%WhatMash test receipt\n%%EOF\n',
          );
          final srcPdf = File(p.join(sourcePdfDir.path, 'fatura.pdf'));
          await srcPdf.writeAsBytes(pdfContent, flush: true);

          final pdfReceipt = await receiptService.attachFromFile(
            sourceFile: srcPdf,
            categoryId: catFoodId,
            receiptDate: DateTime(2026, 5, 11),
          );

          expect(pdfReceipt.mimeType, 'application/pdf');
          expect(pdfReceipt.fileSizeBytes, pdfContent.length);
          expect(
            pdfReceipt.sha256,
            crypto.sha256.convert(pdfContent).toString(),
          );
          final storedPdf = await receiptService.resolveFile(pdfReceipt);
          expect(p.isWithin(receiptsRoot, storedPdf.path), isTrue);
          expect(await storedPdf.readAsBytes(), equals(pdfContent));
        } finally {
          await sourcePdfDir.delete(recursive: true);
        }
      },
    );

    test(
      'Rejects empty file, > 15 MB file, and unsupported extension (.exe)',
      () async {
        // Empty bytes.
        await expectLater(
          () => receiptService.attachFromBytes(
            bytes: const [],
            originalFileName: 'empty.jpg',
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'receipt_empty',
            ),
          ),
        );

        // > 15 MB bytes.
        final oversized = Uint8List(ReceiptService.maxFileSizeBytes + 1);
        await expectLater(
          () => receiptService.attachFromBytes(
            bytes: oversized,
            originalFileName: 'huge.png',
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'receipt_too_large',
            ),
          ),
        );

        // Unsupported extension (.exe).
        await expectLater(
          () => receiptService.attachFromBytes(
            bytes: const [0x4D, 0x5A, 0x90, 0x00],
            originalFileName: 'payload.exe',
          ),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'invalid_file_type',
            ),
          ),
        );
      },
    );

    test('verifyIntegrity transitions valid -> corrupted -> missing', () async {
      final content = utf8.encode('authentic-receipt-bytes-2026');
      final rcpt = await receiptService.attachFromBytes(
        bytes: content,
        originalFileName: 'receipt.webp',
      );

      expect(
        await receiptService.verifyIntegrity(rcpt.id),
        ReceiptIntegrityStatus.valid,
      );

      // Tamper bytes on disk.
      final file = await receiptService.resolveFile(rcpt);
      await file.writeAsBytes(utf8.encode('tampered-bytes!'), flush: true);
      expect(
        await receiptService.verifyIntegrity(rcpt.id),
        ReceiptIntegrityStatus.corrupted,
      );

      // Remove file from disk.
      await file.delete();
      expect(
        await receiptService.verifyIntegrity(rcpt.id),
        ReceiptIntegrityStatus.missing,
      );
    });

    test(
      'Linked-receipt deletion protection requires confirmLinkedDeletion=true',
      () async {
        final txId = await txRepo.addExpense(
          accountId: tryAccId,
          amountMinor: 25000,
          currency: CurrencyCode.tryCurrency,
          date: DateTime(2026, 5, 10),
          categoryId: catFoodId,
          description: 'Restaurant',
        );
        final rcpt = await receiptService.attachFromBytes(
          bytes: utf8.encode('linked-image-data'),
          originalFileName: 'dinner.jpg',
          transactionId: txId,
        );
        final storedFile = await receiptService.resolveFile(rcpt);

        // Without confirmation -> throws receipt_linked, keeps DB row & file.
        await expectLater(
          () => receiptService.deleteReceipt(rcpt.id),
          throwsA(
            isA<ValidationException>().having(
              (e) => e.code,
              'code',
              'receipt_linked',
            ),
          ),
        );
        expect(await receiptService.getReceiptById(rcpt.id), isNotNull);
        expect(await storedFile.exists(), isTrue);

        // With confirmation -> deletes DB row & file cleanly.
        await receiptService.deleteReceipt(
          rcpt.id,
          confirmLinkedDeletion: true,
        );
        expect(await receiptService.getReceiptById(rcpt.id), isNull);
        expect(await storedFile.exists(), isFalse);
      },
    );

    test(
      'findOrphanFiles & cleanOrphanFiles delete unreferenced files and keep referenced receipt',
      () async {
        final rcpt = await receiptService.attachFromBytes(
          bytes: utf8.encode('keep-me'),
          originalFileName: 'keep.png',
        );
        final keptFile = await receiptService.resolveFile(rcpt);

        final orphanFile = File(
          p.join(tempDir.path, 'receipts', 'orphan_old.jpg'),
        );
        await orphanFile.writeAsBytes(utf8.encode('stale-orphan'), flush: true);

        final orphansBefore = await receiptService.findOrphanFiles();
        expect(orphansBefore.map((f) => p.basename(f.path)), [
          'orphan_old.jpg',
        ]);

        final deletedCount = await receiptService.cleanOrphanFiles();
        expect(deletedCount, 1);
        expect(await orphanFile.exists(), isFalse);
        expect(await keptFile.exists(), isTrue);
        expect(await receiptService.findOrphanFiles(), isEmpty);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 2. Real Temp-File SQLite v4 -> v5 Migration
  // ---------------------------------------------------------------------------
  group('Real Temp-File SQLite v4 -> v5 Migration', () {
    test(
      'Migrates populated 26-table v4 DB to 34-table v5 with 100% data preservation',
      () async {
        final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final tempDir = await Directory.systemTemp.createTemp('wm_mig_v4_v5_');
        final dbFile = File(p.join(tempDir.path, 'whatmash_v4.db'));

        try {
          final epoch =
              DateTime(2026, 4, 15, 10, 0).millisecondsSinceEpoch ~/ 1000;
          final rawExecutor = NativeDatabase(
            dbFile,
            setup: (rawDb) {
              rawDb.execute('PRAGMA foreign_keys = ON;');
              rawDb.execute('''
              CREATE TABLE banks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                type TEXT NOT NULL DEFAULT 'bank',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                icon_name TEXT NOT NULL DEFAULT 'account_balance',
                notes TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE accounts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                bank_id INTEGER NOT NULL REFERENCES banks(id),
                name TEXT NOT NULL,
                account_type TEXT NOT NULL DEFAULT 'current',
                currency TEXT NOT NULL,
                opening_balance_minor INTEGER NOT NULL DEFAULT 0,
                masked_account_number TEXT,
                account_identifier TEXT,
                description TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name_ar TEXT NOT NULL,
                name_tr TEXT NOT NULL,
                custom_name TEXT,
                kind TEXT NOT NULL DEFAULT 'expense',
                icon_name TEXT NOT NULL DEFAULT 'category',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                description TEXT,
                monthly_budget_minor INTEGER,
                budget_currency TEXT NOT NULL DEFAULT 'TRY',
                sort_order INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                is_system INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE transactions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                type TEXT NOT NULL,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                date INTEGER NOT NULL,
                notes TEXT,
                reference TEXT,
                source TEXT NOT NULL DEFAULT 'manual',
                dedupe_key TEXT UNIQUE,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE transfers (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_account_id INTEGER NOT NULL REFERENCES accounts(id),
                destination_account_id INTEGER NOT NULL REFERENCES accounts(id),
                source_amount_minor INTEGER NOT NULL,
                source_currency TEXT NOT NULL,
                destination_amount_minor INTEGER NOT NULL,
                destination_currency TEXT NOT NULL,
                exchange_rate REAL,
                description TEXT NOT NULL DEFAULT '',
                date INTEGER NOT NULL,
                notes TEXT,
                reference TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                counterparty TEXT NOT NULL,
                principal_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                direction TEXT NOT NULL,
                created_date INTEGER NOT NULL,
                due_date INTEGER,
                description TEXT NOT NULL DEFAULT '',
                linked_account_id INTEGER REFERENCES accounts(id),
                status TEXT NOT NULL DEFAULT 'active',
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debt_installments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,
                installment_number INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                paid_minor INTEGER NOT NULL DEFAULT 0,
                due_date INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                paid_at INTEGER,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE debt_payments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,
                installment_id INTEGER REFERENCES debt_installments(id),
                account_id INTEGER REFERENCES accounts(id),
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                payment_date INTEGER NOT NULL,
                payment_kind TEXT NOT NULL DEFAULT 'cash_payment',
                cash_transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT UNIQUE,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE notification_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rule_type TEXT NOT NULL,
                title TEXT NOT NULL,
                hour INTEGER NOT NULL DEFAULT 21,
                minute INTEGER NOT NULL DEFAULT 0,
                day_of_month INTEGER,
                days_before_due INTEGER,
                is_enabled INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE monitored_bank_senders (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_type TEXT NOT NULL,
                sender_name TEXT NOT NULL,
                sender_identifier TEXT NOT NULL,
                bank_id INTEGER REFERENCES banks(id),
                account_id INTEGER REFERENCES accounts(id),
                is_enabled INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE pending_bank_suggestions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_type TEXT NOT NULL,
                sender_identifier TEXT NOT NULL,
                sender_rule_id INTEGER REFERENCES monitored_bank_senders(id),
                bank_id INTEGER REFERENCES banks(id),
                account_id INTEGER REFERENCES accounts(id),
                suggested_direction TEXT NOT NULL DEFAULT 'unknown',
                amount_minor INTEGER,
                currency TEXT,
                snippet TEXT NOT NULL,
                content_hash TEXT NOT NULL UNIQUE,
                received_at INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                resolved_transaction_id INTEGER REFERENCES transactions(id),
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE app_settings (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL,
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE database_migrations (
                version INTEGER PRIMARY KEY NOT NULL,
                description TEXT NOT NULL,
                applied_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_income_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_expense_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                day_of_month INTEGER,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                status TEXT NOT NULL DEFAULT 'active',
                start_date INTEGER NOT NULL,
                next_scheduled_date INTEGER NOT NULL,
                last_generated_date INTEGER,
                reminder_days_before INTEGER NOT NULL DEFAULT 1,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE recurring_occurrences (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rule_kind TEXT NOT NULL,
                rule_id INTEGER NOT NULL,
                scheduled_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                account_id INTEGER NOT NULL REFERENCES accounts(id),
                status TEXT NOT NULL DEFAULT 'pending',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                resolved_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscriptions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                billing_frequency TEXT NOT NULL,
                custom_interval_days INTEGER,
                start_date INTEGER NOT NULL,
                next_billing_date INTEGER NOT NULL,
                cancellation_date INTEGER,
                account_id INTEGER REFERENCES accounts(id),
                category_id INTEGER REFERENCES categories(id),
                status TEXT NOT NULL DEFAULT 'active',
                recording_mode TEXT NOT NULL DEFAULT 'confirmation',
                reminder_enabled INTEGER NOT NULL DEFAULT 1,
                reminder_days_before INTEGER NOT NULL DEFAULT 2,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE subscription_billing_periods (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                subscription_id INTEGER NOT NULL REFERENCES subscriptions(id) ON DELETE CASCADE,
                period_start INTEGER NOT NULL,
                period_end INTEGER NOT NULL,
                due_date INTEGER NOT NULL,
                amount_minor INTEGER NOT NULL,
                currency TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'upcoming',
                transaction_id INTEGER REFERENCES transactions(id),
                idempotency_key TEXT NOT NULL UNIQUE,
                is_auto_entry INTEGER NOT NULL DEFAULT 0,
                paid_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_batches (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                status TEXT NOT NULL DEFAULT 'staging',
                total_files INTEGER NOT NULL DEFAULT 0,
                total_rows INTEGER NOT NULL DEFAULT 0,
                committed_rows INTEGER NOT NULL DEFAULT 0,
                skipped_rows INTEGER NOT NULL DEFAULT 0,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_files (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id INTEGER NOT NULL REFERENCES statement_import_batches(id) ON DELETE CASCADE,
                file_name TEXT NOT NULL,
                file_format TEXT NOT NULL,
                file_sha256 TEXT NOT NULL,
                selected_bank_id INTEGER REFERENCES banks(id),
                selected_account_id INTEGER REFERENCES accounts(id),
                selected_currency TEXT,
                parser_name TEXT NOT NULL,
                parser_confidence REAL NOT NULL DEFAULT 0.0,
                unsupported_fields_json TEXT NOT NULL DEFAULT '[]',
                detected_account_identifier TEXT,
                account_identity_status TEXT NOT NULL DEFAULT 'unmapped',
                detected_currency TEXT,
                period_start INTEGER,
                period_end INTEGER,
                reported_opening_balance_minor INTEGER,
                reported_closing_balance_minor INTEGER,
                raw_headers_json TEXT NOT NULL DEFAULT '[]',
                column_mapping_json TEXT,
                section_label TEXT,
                status TEXT NOT NULL DEFAULT 'pending_mapping',
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_rows (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                file_id INTEGER NOT NULL REFERENCES statement_import_files(id) ON DELETE CASCADE,
                row_index INTEGER NOT NULL,
                transaction_date INTEGER,
                posting_date INTEGER,
                raw_description TEXT NOT NULL DEFAULT '',
                normalized_description TEXT NOT NULL DEFAULT '',
                reference_id TEXT,
                counterparty TEXT,
                credit_minor INTEGER,
                debit_minor INTEGER,
                currency TEXT,
                running_balance_minor INTEGER,
                raw_row_json TEXT NOT NULL DEFAULT '{}',
                suggested_classification TEXT NOT NULL DEFAULT 'unclassified',
                user_classification TEXT,
                category_id INTEGER REFERENCES categories(id),
                duplicate_status TEXT NOT NULL DEFAULT 'none',
                duplicate_existing_tx_id INTEGER REFERENCES transactions(id),
                duplicate_decision TEXT NOT NULL DEFAULT 'pending',
                transfer_match_status TEXT NOT NULL DEFAULT 'none',
                matched_counterpart_row_id INTEGER,
                transfer_destination_account_id INTEGER REFERENCES accounts(id),
                is_reversal_or_cancelled INTEGER NOT NULL DEFAULT 0,
                is_uncertain INTEGER NOT NULL DEFAULT 0,
                uncertainty_reason TEXT,
                approval_status TEXT NOT NULL DEFAULT 'pending',
                committed_transaction_id INTEGER REFERENCES transactions(id),
                committed_transfer_id INTEGER REFERENCES transfers(id),
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_reconciliation_results (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                file_id INTEGER NOT NULL REFERENCES statement_import_files(id) ON DELETE CASCADE,
                reported_opening_minor INTEGER,
                reported_closing_minor INTEGER,
                total_credits_minor INTEGER NOT NULL DEFAULT 0,
                total_debits_minor INTEGER NOT NULL DEFAULT 0,
                expected_closing_minor INTEGER,
                difference_minor INTEGER,
                account_period_expected_minor INTEGER,
                status TEXT NOT NULL DEFAULT 'unavailable',
                suspicious_row_indices_json TEXT NOT NULL DEFAULT '[]',
                diagnostic_notes TEXT NOT NULL DEFAULT '',
                exceptional_override_confirmed INTEGER NOT NULL DEFAULT 0,
                exceptional_override_reason TEXT,
                computed_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE statement_import_audit_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id INTEGER NOT NULL REFERENCES statement_import_batches(id) ON DELETE CASCADE,
                file_id INTEGER REFERENCES statement_import_files(id),
                row_id INTEGER REFERENCES statement_import_rows(id),
                event_type TEXT NOT NULL,
                details_json TEXT NOT NULL DEFAULT '{}',
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE todo_categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name_ar TEXT NOT NULL,
                name_tr TEXT NOT NULL,
                custom_name TEXT,
                icon_name TEXT NOT NULL DEFAULT 'checklist',
                color_hex TEXT NOT NULL DEFAULT '#0F766E',
                sort_order INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                is_system INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE todo_tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                description TEXT,
                category_id INTEGER REFERENCES todo_categories(id) ON DELETE SET NULL,
                custom_category TEXT,
                priority TEXT NOT NULL DEFAULT 'medium',
                status TEXT NOT NULL DEFAULT 'pending',
                due_date INTEGER,
                reminder_at INTEGER,
                completed_at INTEGER,
                notes TEXT,
                created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE TABLE todo_notification_settings (
                id INTEGER PRIMARY KEY NOT NULL,
                reminders_enabled INTEGER NOT NULL DEFAULT 1,
                upcoming_enabled INTEGER NOT NULL DEFAULT 1,
                upcoming_minutes_before INTEGER NOT NULL DEFAULT 60,
                overdue_enabled INTEGER NOT NULL DEFAULT 1,
                overdue_notify_hour INTEGER NOT NULL DEFAULT 9,
                overdue_notify_minute INTEGER NOT NULL DEFAULT 0,
                custom_templates_json TEXT NOT NULL DEFAULT '[]',
                updated_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER))
              );
              CREATE INDEX idx_todo_tasks_status_due ON todo_tasks (status, due_date);
              CREATE INDEX idx_todo_tasks_category ON todo_tasks (category_id);
            ''');

              // Record v1..v4 migrations.
              for (var v = 1; v <= 4; v++) {
                rawDb.execute(
                  "INSERT INTO database_migrations (version, description, applied_at) VALUES ($v, 'v$v', $epoch);",
                );
              }

              // Banks: Ziraat & Yapı Kredi.
              rawDb.execute(
                "INSERT INTO banks (id, name, created_at, updated_at) VALUES (1, 'Ziraat Bankası', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO banks (id, name, created_at, updated_at) VALUES (2, 'Yapı Kredi', $epoch, $epoch);",
              );

              // Accounts: TRY (Ziraat & Yapı Kredi) + USD (Ziraat) with masked numbers.
              rawDb.execute(
                "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, masked_account_number, account_identifier, created_at, updated_at) VALUES (1, 1, 'Ziraat TL', 'TRY', 1000000, '****1111', 'TR000000000000000000001111', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, masked_account_number, account_identifier, created_at, updated_at) VALUES (2, 1, 'Ziraat USD', 'USD', 50000, '****2222', 'TR000000000000000000002222', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO accounts (id, bank_id, name, currency, opening_balance_minor, masked_account_number, account_identifier, created_at, updated_at) VALUES (3, 2, 'YKB TL', 'TRY', 200000, '****3333', 'TR000000000000000000003333', $epoch, $epoch);",
              );

              // Categories.
              rawDb.execute(
                "INSERT INTO categories (id, name_ar, name_tr, kind, is_system, created_at, updated_at) VALUES (1, 'الطعام', 'Yemek', 'expense', 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO categories (id, name_ar, name_tr, kind, is_system, created_at, updated_at) VALUES (2, 'الراتب', 'Maaş', 'income', 1, $epoch, $epoch);",
              );

              // Transactions: income, expense, debt_repayment.
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, category_id, amount_minor, currency, description, date, created_at, updated_at) VALUES (1, 'income', 1, 2, 500000, 'TRY', 'V4 Salary', $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, category_id, amount_minor, currency, description, date, created_at, updated_at) VALUES (2, 'expense', 2, 1, 10000, 'USD', 'V4 Cloud USD', $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO transactions (id, type, account_id, amount_minor, currency, description, date, created_at, updated_at) VALUES (3, 'debt_repayment', 1, 50000, 'TRY', 'Debt installment payment', $epoch, $epoch, $epoch);",
              );

              // Internal transfer: 1000 TRY from Ziraat TL (1) -> YKB TL (3).
              rawDb.execute(
                "INSERT INTO transfers (id, source_account_id, destination_account_id, source_amount_minor, source_currency, destination_amount_minor, destination_currency, description, date, created_at, updated_at) VALUES (1, 1, 3, 100000, 'TRY', 100000, 'TRY', 'Internal Transfer', $epoch, $epoch, $epoch);",
              );

              // Debt + installment + payment.
              rawDb.execute(
                "INSERT INTO debts (id, counterparty, principal_minor, currency, direction, created_date, linked_account_id, created_at, updated_at) VALUES (1, 'Mehmet', 200000, 'TRY', 'owed_by_me', $epoch, 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO debt_installments (id, debt_id, installment_number, amount_minor, paid_minor, due_date, status, created_at, updated_at) VALUES (1, 1, 1, 100000, 50000, $epoch, 'partial', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO debt_payments (id, debt_id, installment_id, account_id, amount_minor, currency, payment_date, payment_kind, cash_transaction_id, created_at) VALUES (1, 1, 1, 1, 50000, 'TRY', $epoch, 'cash_payment', 3, $epoch);",
              );

              // Notification rules, senders, suggestions, settings.
              rawDb.execute(
                "INSERT INTO notification_rules (id, rule_type, title, created_at, updated_at) VALUES (1, 'daily', 'Daily Check-in', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO monitored_bank_senders (id, source_type, sender_name, sender_identifier, bank_id, account_id, is_enabled, created_at, updated_at) VALUES (1, 'sms', 'Ziraat', 'ZIRAAT', 1, 1, 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO pending_bank_suggestions (id, source_type, sender_identifier, sender_rule_id, bank_id, account_id, snippet, content_hash, received_at, status, created_at) VALUES (1, 'sms', 'ZIRAAT', 1, 1, 1, '100 TL harcama', 'hash_v4_1', $epoch, 'pending', $epoch);",
              );
              rawDb.execute(
                "INSERT INTO app_settings (key, value, updated_at) VALUES ('locale', 'ar', $epoch);",
              );

              // Recurring income & expense rules + occurrence.
              rawDb.execute(
                "INSERT INTO recurring_income_rules (id, name, amount_minor, currency, frequency, account_id, category_id, start_date, next_scheduled_date, created_at, updated_at) VALUES (1, 'Monthly Salary', 500000, 'TRY', 'monthly', 1, 2, $epoch, $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO recurring_expense_rules (id, name, amount_minor, currency, frequency, account_id, category_id, start_date, next_scheduled_date, created_at, updated_at) VALUES (1, 'Internet', 45000, 'TRY', 'monthly', 1, 1, $epoch, $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO recurring_occurrences (id, rule_kind, rule_id, scheduled_date, amount_minor, currency, account_id, status, idempotency_key, created_at) VALUES (1, 'expense', 1, $epoch, 45000, 'TRY', 1, 'pending', 'occ_v4_1', $epoch);",
              );

              // Subscription & billing period.
              rawDb.execute(
                "INSERT INTO subscriptions (id, name, amount_minor, currency, billing_frequency, start_date, next_billing_date, account_id, category_id, created_at, updated_at) VALUES (1, 'Streaming', 22999, 'TRY', 'monthly', $epoch, $epoch, 1, 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO subscription_billing_periods (id, subscription_id, period_start, period_end, due_date, amount_minor, currency, status, idempotency_key, created_at) VALUES (1, 1, $epoch, $epoch, $epoch, 22999, 'TRY', 'upcoming', 'subp_v4_1', $epoch);",
              );

              // Statement import batch/file/row/reconciliation/audit log.
              rawDb.execute(
                "INSERT INTO statement_import_batches (id, status, total_files, total_rows, committed_rows, skipped_rows, notes, created_at, updated_at) VALUES (1, 'committed', 1, 1, 1, 0, 'April Ziraat batch', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO statement_import_files (id, batch_id, file_name, file_format, file_sha256, selected_bank_id, selected_account_id, selected_currency, parser_name, status, created_at, updated_at) VALUES (1, 1, 'ziraat_apr.csv', 'csv', 'sha_apr_csv', 1, 1, 'TRY', 'ziraat_csv', 'committed', $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO statement_import_rows (id, file_id, row_index, raw_description, normalized_description, credit_minor, currency, approval_status, committed_transaction_id, created_at) VALUES (1, 1, 0, 'MAAŞ', 'maas', 500000, 'TRY', 'approved', 1, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO statement_reconciliation_results (id, file_id, status, computed_at) VALUES (1, 1, 'reconciled', $epoch);",
              );
              rawDb.execute(
                "INSERT INTO statement_import_audit_logs (id, batch_id, file_id, row_id, event_type, created_at) VALUES (1, 1, 1, 1, 'committed', $epoch);",
              );

              // Todo category, task & settings.
              rawDb.execute(
                "INSERT INTO todo_categories (id, name_ar, name_tr, is_system, created_at, updated_at) VALUES (1, 'عمل', 'İş', 1, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO todo_tasks (id, title, category_id, priority, status, due_date, created_at, updated_at) VALUES (1, 'Finish Q2 Report', 1, 'high', 'pending', $epoch, $epoch, $epoch);",
              );
              rawDb.execute(
                "INSERT INTO todo_notification_settings (id, reminders_enabled, updated_at) VALUES (1, 1, $epoch);",
              );

              rawDb.execute('PRAGMA user_version = 4;');
            },
          );
          await rawExecutor.ensureOpen(const _V4RawUser());
          await rawExecutor.close();

          // Reopen with v5 AppDatabase -> triggers v4 -> v5 migration.
          final migratedDb = AppDatabase.forTesting(NativeDatabase(dbFile));
          try {
            final uv = await migratedDb
                .customSelect('PRAGMA user_version')
                .get();
            expect(uv.single.read<int>('user_version'), 6);

            final migs = await migratedDb
                .select(migratedDb.databaseMigrations)
                .get();
            expect(migs.map((m) => m.version).toSet(), {1, 2, 3, 4, 5, 6});

            final fk = await migratedDb
                .customSelect('PRAGMA foreign_key_check')
                .get();
            expect(fk, isEmpty);

            final integrity = await migratedDb
                .customSelect('PRAGMA integrity_check')
                .get();
            expect(integrity.single.read<String>('integrity_check'), 'ok');

            // Verify 100% of existing balances & records preserved.
            final bankRepo = BankAccountRepository(migratedDb);
            // Account 1 (Ziraat TL): 1000000 opening + 500000 income - 50000 debt_repayment - 100000 transfer out = 1350000.
            expect(await bankRepo.computeAccountBalanceMinor(1), 1350000);
            // Account 2 (Ziraat USD): 50000 opening - 10000 expense = 40000.
            expect(await bankRepo.computeAccountBalanceMinor(2), 40000);
            // Account 3 (YKB TL): 200000 opening + 100000 transfer in = 300000.
            expect(await bankRepo.computeAccountBalanceMinor(3), 300000);

            final acc1 = (await bankRepo.getAccountById(1))!;
            final acc2 = (await bankRepo.getAccountById(2))!;
            expect(acc1.maskedAccountNumber, '****1111');
            expect(acc2.maskedAccountNumber, '****2222');

            expect(
              await migratedDb.select(migratedDb.transactions).get(),
              hasLength(3),
            );
            expect(
              await migratedDb.select(migratedDb.transfers).get(),
              hasLength(1),
            );
            final debt = (await DebtRepository(migratedDb).getDebtSummary(1))!;
            expect(debt.debt.counterparty, 'Mehmet');
            expect(debt.installments, hasLength(1));
            expect(debt.payments, hasLength(1));

            expect(
              await RecurringRepository(migratedDb).getIncomeRules(),
              hasLength(1),
            );
            expect(
              await RecurringRepository(migratedDb).getExpenseRules(),
              hasLength(1),
            );
            expect(
              await SubscriptionRepository(migratedDb).getSubscriptions(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.statementImportBatches).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.statementImportFiles).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.statementImportRows).get(),
              hasLength(1),
            );
            final todoTasks = await TodoRepository(migratedDb).getTasks();
            expect(todoTasks, hasLength(1));
            expect(todoTasks.single.task.title, 'Finish Q2 Report');

            // Verify ALL 8 new v5 tables & indexes exist.
            final tableRows = await migratedDb
                .customSelect(
                  "SELECT name FROM sqlite_master WHERE type = 'table'",
                )
                .get();
            final tableNames = tableRows
                .map((r) => r.read<String>('name'))
                .toSet();
            expect(
              tableNames,
              containsAll([
                'budgets',
                'budget_periods',
                'calendar_events',
                'savings_goals',
                'savings_contributions',
                'receipt_attachments',
                'transaction_allocations',
                'monthly_review_snapshots',
              ]),
            );

            final idxRows = await migratedDb
                .customSelect(
                  "SELECT name FROM sqlite_master WHERE type = 'index'",
                )
                .get();
            final idxNames = idxRows.map((r) => r.read<String>('name')).toSet();
            expect(
              idxNames,
              containsAll([
                'idx_budgets_active_curr',
                'idx_budget_periods_ym',
                'idx_calendar_events_start',
                'idx_savings_goals_status_curr',
                'idx_savings_contrib_goal_date',
                'idx_receipts_tx',
                'idx_receipts_cat_date',
                'idx_allocations_tx',
                'idx_allocations_cat',
                'idx_transactions_date_type',
                'idx_transactions_account_date',
              ]),
            );

            // Verify all 8 new v5 tables accept inserts & queries cleanly.
            final bId = await BudgetRepository(migratedDb).createBudget(
              name: 'Yemek Bütçesi',
              categoryId: 1,
              currency: CurrencyCode.tryCurrency,
              limitMinor: 200000,
            );
            await migratedDb
                .into(migratedDb.budgetPeriods)
                .insert(
                  BudgetPeriodsCompanion.insert(
                    budgetId: bId,
                    year: 2026,
                    month: 5,
                    baseLimitMinor: 200000,
                    effectiveLimitMinor: 200000,
                  ),
                );
            await CalendarService(migratedDb).createEvent(
              title: 'Vergi Tarihi',
              startAt: DateTime(2026, 5, 25),
            );
            final gId = await SavingsRepository(migratedDb).createGoal(
              name: 'Acil Fon',
              targetAmountMinor: 500000,
              currency: CurrencyCode.tryCurrency,
            );
            await SavingsRepository(migratedDb).addContribution(
              goalId: gId,
              amountMinor: 50000,
              date: DateTime(2026, 5, 1),
            );
            final tempReceiptsDir = await Directory.systemTemp.createTemp(
              'wm_mig_rcpt_',
            );
            try {
              await ReceiptService(
                migratedDb,
                baseDirProvider: () async => tempReceiptsDir,
              ).attachFromBytes(
                bytes: utf8.encode('migrated-receipt'),
                originalFileName: 'mig.png',
                transactionId: 1,
              );
            } finally {
              await tempReceiptsDir.delete(recursive: true);
            }
            await SplitTransactionRepository(migratedDb).saveAllocations(
              transactionId: 1,
              allocations: [
                SplitAllocationInput(categoryId: 2, amountMinor: 500000),
              ],
            );
            await MonthlyReviewService(migratedDb).generateReview(2026, 4);

            expect(
              await migratedDb.select(migratedDb.budgets).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.budgetPeriods).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.calendarEvents).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.savingsGoals).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.savingsContributions).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.receiptAttachments).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.transactionAllocations).get(),
              hasLength(1),
            );
            expect(
              await migratedDb.select(migratedDb.monthlyReviewSnapshots).get(),
              hasLength(1),
            );
          } finally {
            await migratedDb.close();
          }
        } finally {
          driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
          await tempDir.delete(recursive: true);
        }
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 3. Backup v5 (Plain, Encrypted + Attachments + Legacy v4 Compatibility)
  // ---------------------------------------------------------------------------
  group('BackupService v5 — Attachments, Encryption, Path Safety & Legacy v4', () {
    test(
      'Plain & AES-256-GCM encrypted backup restore all 34 tables and receipt binaries with SHA-256 check',
      () async {
        final prevWarn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

        final srcDb = AppDatabase.forTesting(NativeDatabase.memory());
        final dstPlain = AppDatabase.forTesting(NativeDatabase.memory());
        final dstEnc = AppDatabase.forTesting(NativeDatabase.memory());

        final srcDir = await Directory.systemTemp.createTemp('wm_bak_src_');
        final dstPlainDir = await Directory.systemTemp.createTemp(
          'wm_bak_plain_',
        );
        final dstEncDir = await Directory.systemTemp.createTemp('wm_bak_enc_');

        try {
          final bankRepo = BankAccountRepository(srcDb);
          final txRepo = TransactionRepository(srcDb);
          final splitRepo = SplitTransactionRepository(srcDb);
          final budgetRepo = BudgetRepository(srcDb);
          final calendarService = CalendarService(srcDb);
          final savingsRepo = SavingsRepository(srcDb);
          final todoRepo = TodoRepository(srcDb);
          final receiptService = ReceiptService(
            srcDb,
            baseDirProvider: () async => srcDir,
          );
          final reviewService = MonthlyReviewService(srcDb);

          final bankId = await bankRepo.createBank(name: 'VakıfBank');
          final accId = await bankRepo.createAccount(
            bankId: bankId,
            name: 'Vadesiz TL',
            currency: CurrencyCode.tryCurrency,
            openingBalanceMinor: 500000,
            maskedAccountNumber: '****9999',
          );
          final cats = await srcDb.select(srcDb.categories).get();
          final catFoodId = cats.firstWhere((c) => c.nameTr == 'Yemek').id;
          final catHomeId = cats.firstWhere((c) => c.nameTr == 'Ev / Hane').id;

          final txId = await txRepo.addExpense(
            accountId: accId,
            amountMinor: 100000,
            currency: CurrencyCode.tryCurrency,
            date: DateTime(2026, 5, 10),
            categoryId: catFoodId,
            description: 'Split Grocery',
          );
          await splitRepo.saveAllocations(
            transactionId: txId,
            allocations: [
              SplitAllocationInput(categoryId: catFoodId, amountMinor: 60000),
              SplitAllocationInput(categoryId: catHomeId, amountMinor: 40000),
            ],
          );

          final budgetId = await budgetRepo.createBudget(
            name: 'Aylık Yemek',
            categoryId: catFoodId,
            currency: CurrencyCode.tryCurrency,
            limitMinor: 150000,
          );
          await budgetRepo.getBudgetStatusesForMonth(2026, 5);
          await calendarService.createEvent(
            title: 'Doktor Randevusu',
            startAt: DateTime(2026, 5, 22, 14, 0),
          );
          final goalId = await savingsRepo.createGoal(
            name: 'Seyahat',
            targetAmountMinor: 300000,
            currency: CurrencyCode.tryCurrency,
          );
          await savingsRepo.addContribution(
            goalId: goalId,
            amountMinor: 50000,
            date: DateTime(2026, 5, 11),
          );
          await todoRepo.createTask(title: 'Yedek kontrolü');

          final receiptBytes = utf8.encode(
            'real-binary-receipt-payload-2026-v5',
          );
          final expectedSha = crypto.sha256.convert(receiptBytes).toString();
          final rcpt = await receiptService.attachFromBytes(
            bytes: receiptBytes,
            originalFileName: 'fis_mayis.png',
            transactionId: txId,
            categoryId: catFoodId,
          );
          await reviewService.generateReview(2026, 5);

          final srcBackup = BackupService(srcDb);
          final plainJson = await srcBackup.exportToJsonString(
            attachmentsBaseDir: srcDir,
          );
          final encJson = await srcBackup.exportToJsonString(
            password: 'strong-password-123',
            attachmentsBaseDir: srcDir,
          );

          // 1. Plain restore.
          await BackupService(
            dstPlain,
          ).restoreFromRawString(plainJson, attachmentsBaseDir: dstPlainDir);
          // 2. Encrypted restore.
          await BackupService(dstEnc).restoreFromRawString(
            encJson,
            password: 'strong-password-123',
            attachmentsBaseDir: dstEncDir,
          );

          for (final pair in [(dstPlain, dstPlainDir), (dstEnc, dstEncDir)]) {
            final dstDb = pair.$1;
            final dstDir = pair.$2;

            expect(await dstDb.select(dstDb.banks).get(), hasLength(1));
            expect(await dstDb.select(dstDb.accounts).get(), hasLength(1));
            expect(await dstDb.select(dstDb.transactions).get(), hasLength(1));
            expect(
              await dstDb.select(dstDb.transactionAllocations).get(),
              hasLength(2),
            );
            final budgets = await dstDb.select(dstDb.budgets).get();
            expect(budgets, hasLength(1));
            expect(budgets.single.id, budgetId);
            expect(await dstDb.select(dstDb.budgetPeriods).get(), hasLength(1));
            expect(
              await dstDb.select(dstDb.calendarEvents).get(),
              hasLength(1),
            );
            expect(await dstDb.select(dstDb.savingsGoals).get(), hasLength(1));
            expect(
              await dstDb.select(dstDb.savingsContributions).get(),
              hasLength(1),
            );
            expect(await dstDb.select(dstDb.todoTasks).get(), hasLength(1));
            expect(
              await dstDb.select(dstDb.monthlyReviewSnapshots).get(),
              hasLength(1),
            );

            final restoredReceipts = await dstDb
                .select(dstDb.receiptAttachments)
                .get();
            expect(restoredReceipts, hasLength(1));
            expect(restoredReceipts.single.relativePath, rcpt.relativePath);
            expect(restoredReceipts.single.sha256, expectedSha);

            final restoredFile = File(
              p.join(dstDir.path, 'receipts', rcpt.relativePath),
            );
            expect(await restoredFile.exists(), isTrue);
            expect(await restoredFile.readAsBytes(), equals(receiptBytes));

            final dstReceiptService = ReceiptService(
              dstDb,
              baseDirProvider: () async => dstDir,
            );
            expect(
              await dstReceiptService.verifyIntegrity(
                restoredReceipts.single.id,
              ),
              ReceiptIntegrityStatus.valid,
            );

            final fk = await dstDb
                .customSelect('PRAGMA foreign_key_check')
                .get();
            expect(fk, isEmpty);
          }
        } finally {
          await srcDb.close();
          await dstPlain.close();
          await dstEnc.close();
          driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevWarn;
          await srcDir.delete(recursive: true);
          await dstPlainDir.delete(recursive: true);
          await dstEncDir.delete(recursive: true);
        }
      },
    );

    test(
      'Rejects path-traversal attachment key (../evil.txt) with BackupException(code: unsafe_path)',
      () async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        try {
          final data = <String, List<Map<String, dynamic>>>{
            'banks': [],
            'accounts': [],
            'categories': [],
            'transactions': [],
            'transfers': [],
            'debts': [],
            'debt_installments': [],
            'debt_payments': [],
            'notification_rules': [],
            'monitored_bank_senders': [],
            'pending_bank_suggestions': [],
            'app_settings': [],
            'recurring_income_rules': [],
            'recurring_expense_rules': [],
            'recurring_occurrences': [],
            'subscriptions': [],
            'subscription_billing_periods': [],
            'statement_import_batches': [],
            'statement_import_files': [],
            'statement_import_rows': [],
            'statement_reconciliation_results': [],
            'statement_import_audit_logs': [],
            'todo_categories': [],
            'todo_tasks': [],
            'todo_notification_settings': [],
            'budgets': [],
            'budget_periods': [],
            'calendar_events': [],
            'savings_goals': [],
            'savings_contributions': [],
            'receipt_attachments': [],
            'transaction_allocations': [],
            'monthly_review_snapshots': [],
          };
          final evilBytes = utf8.encode('pwned');
          final maliciousJson = jsonEncode({
            'format': BackupService.plainFormat,
            'schemaVersion': 6,
            'exportedAt': DateTime.now().toUtc().toIso8601String(),
            'checksum': _sha256Checksum(data),
            'data': data,
            'attachments': {
              '../evil.txt': {
                'sha256': crypto.sha256.convert(evilBytes).toString(),
                'fileSizeBytes': evilBytes.length,
                'bytesB64': base64Encode(evilBytes),
              },
            },
          });

          await expectLater(
            () => BackupService(db).validateAndDecodeBackup(maliciousJson),
            throwsA(
              isA<BackupException>().having(
                (e) => e.code,
                'code',
                'unsafe_path',
              ),
            ),
          );
        } finally {
          await db.close();
        }
      },
    );

    test(
      'Legacy schemaVersion=4 backup JSON (missing v5 tables & attachments) restores cleanly into v5 DB',
      () async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        try {
          final nowIso = DateTime(2026, 4, 1, 12, 0).toUtc().toIso8601String();
          final v4Data = <String, List<Map<String, dynamic>>>{
            'banks': [
              {
                'id': 1,
                'name': 'Ziraat Bankası',
                'type': 'bank',
                'colorHex': '#0F766E',
                'iconName': 'account_balance',
                'notes': null,
                'isActive': true,
                'createdAt': nowIso,
                'updatedAt': nowIso,
              },
            ],
            'accounts': [
              {
                'id': 1,
                'bankId': 1,
                'name': 'Legacy TL',
                'accountType': 'current',
                'currency': 'TRY',
                'openingBalanceMinor': 300000,
                'maskedAccountNumber': '****4444',
                'accountIdentifier': null,
                'description': null,
                'isActive': true,
                'createdAt': nowIso,
                'updatedAt': nowIso,
              },
            ],
            'categories': [],
            'transactions': [],
            'transfers': [],
            'debts': [],
            'debt_installments': [],
            'debt_payments': [],
            'notification_rules': [],
            'monitored_bank_senders': [],
            'pending_bank_suggestions': [],
            'app_settings': [
              {'key': 'locale', 'value': 'tr', 'updatedAt': nowIso},
            ],
            'recurring_income_rules': [],
            'recurring_expense_rules': [],
            'recurring_occurrences': [],
            'subscriptions': [],
            'subscription_billing_periods': [],
            'statement_import_batches': [],
            'statement_import_files': [],
            'statement_import_rows': [],
            'statement_reconciliation_results': [],
            'statement_import_audit_logs': [],
            'todo_categories': [],
            'todo_tasks': [
              {
                'id': 1,
                'title': 'Legacy v4 task',
                'description': null,
                'categoryId': null,
                'customCategory': null,
                'priority': 'medium',
                'status': 'pending',
                'dueDate': null,
                'reminderAt': null,
                'completedAt': null,
                'notes': null,
                'createdAt': nowIso,
                'updatedAt': nowIso,
              },
            ],
            'todo_notification_settings': [],
          };

          final legacyV4Json = jsonEncode({
            'format': BackupService.plainFormat,
            'schemaVersion': 4,
            'exportedAt': nowIso,
            'checksum': _sha256Checksum(v4Data),
            'data': v4Data,
          });

          await BackupService(db).restoreFromRawString(legacyV4Json);

          final accounts = await db.select(db.accounts).get();
          expect(accounts, hasLength(1));
          expect(accounts.single.name, 'Legacy TL');
          expect(accounts.single.maskedAccountNumber, '****4444');
          final tasks = await db.select(db.todoTasks).get();
          expect(tasks, hasLength(1));
          expect(tasks.single.title, 'Legacy v4 task');
          // v5 tables exist and are cleanly empty.
          expect(await db.select(db.budgets).get(), isEmpty);
          expect(await db.select(db.calendarEvents).get(), isEmpty);
          expect(await db.select(db.savingsGoals).get(), isEmpty);
          expect(await db.select(db.receiptAttachments).get(), isEmpty);
          expect(await db.select(db.transactionAllocations).get(), isEmpty);
          expect(await db.select(db.monthlyReviewSnapshots).get(), isEmpty);
        } finally {
          await db.close();
        }
      },
    );
  });
}
