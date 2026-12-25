import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/errors/app_exception.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/category_repository.dart';
import 'package:whatmash/data/repositories/debt_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/services/backup_service.dart';
import 'package:whatmash/services/report_service.dart';

void main() {
  group('Financial Reports (Scenario 17)', () {
    late AppDatabase db;
    late BankAccountRepository bankRepo;
    late CategoryRepository catRepo;
    late TransactionRepository txRepo;
    late DebtRepository debtRepo;
    late ReportService reportService;

    late int ziraatId;
    late int ykbId;
    late int ziraatTryAcc;
    late int ykbUsdAcc;
    late int foodCatId;
    late int billCatId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      bankRepo = BankAccountRepository(db);
      catRepo = CategoryRepository(db);
      txRepo = TransactionRepository(db);
      debtRepo = DebtRepository(db);
      reportService = ReportService(db);

      ziraatId = await bankRepo.createBank(name: 'Ziraat Bankası');
      ykbId = await bankRepo.createBank(name: 'Yapı Kredi');
      ziraatTryAcc = await bankRepo.createAccount(
        bankId: ziraatId,
        name: 'Ziraat TL',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 100000,
      );
      ykbUsdAcc = await bankRepo.createAccount(
        bankId: ykbId,
        name: 'YKB USD',
        currency: CurrencyCode.usd,
        openingBalanceMinor: 20000,
      );

      final cats = await catRepo.getCategories(kind: 'expense');
      foodCatId = cats[0].id;
      billCatId = cats[1].id;

      // Seed transactions across multiple dates/months
      await txRepo.addIncome(
        accountId: ziraatTryAcc,
        amountMinor: 500000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 3, 18, 10, 0),
        description: 'March salary',
      );
      await txRepo.addExpense(
        accountId: ziraatTryAcc,
        amountMinor: 120000,
        currency: CurrencyCode.tryCurrency,
        categoryId: foodCatId,
        date: DateTime(2026, 3, 18, 14, 0),
        description: 'Groceries',
      );
      await txRepo.addExpense(
        accountId: ziraatTryAcc,
        amountMinor: 80000,
        currency: CurrencyCode.tryCurrency,
        categoryId: billCatId,
        date: DateTime(2026, 3, 17, 12, 0),
        description: 'Electricity',
      );
      await txRepo.addIncome(
        accountId: ykbUsdAcc,
        amountMinor: 100000,
        currency: CurrencyCode.usd,
        date: DateTime(2026, 3, 16, 9, 0),
        description: 'USD consulting',
      );
      await txRepo.addExpense(
        accountId: ykbUsdAcc,
        amountMinor: 25000,
        currency: CurrencyCode.usd,
        categoryId: foodCatId,
        date: DateTime(2026, 2, 10, 9, 0),
        description: 'Feb USD expense',
      );
      await txRepo.addIncome(
        accountId: ziraatTryAcc,
        amountMinor: 300000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 1, 5, 9, 0),
        description: 'Jan bonus',
      );
      await txRepo.addExpense(
        accountId: ziraatTryAcc,
        amountMinor: 50000,
        currency: CurrencyCode.tryCurrency,
        categoryId: foodCatId,
        date: DateTime(2025, 11, 20, 9, 0),
        description: 'Nov 2025 expense',
      );

      // Cross-currency transfer must be excluded from income/expense totals
      await txRepo.addTransfer(
        sourceAccountId: ziraatTryAcc,
        destinationAccountId: ykbUsdAcc,
        sourceAmountMinor: 70000,
        destinationAmountMinor: 2000,
        exchangeRate: 35.0,
        date: DateTime(2026, 3, 18, 16, 0),
        description: 'Internal FX transfer',
      );

      // Debts and payments
      final owedByMe = await debtRepo.createDebt(
        counterparty: 'Bank Loan',
        principalMinor: 100000,
        currency: CurrencyCode.tryCurrency,
        direction: 'owed_by_me',
        createdDate: DateTime(2026, 1, 1),
        dueDate: DateTime(2026, 2, 1),
      );
      final owedToMe = await debtRepo.createDebt(
        counterparty: 'Friend',
        principalMinor: 40000,
        currency: CurrencyCode.usd,
        direction: 'owed_to_me',
        createdDate: DateTime(2026, 3, 1),
        dueDate: DateTime.now().add(const Duration(days: 90)),
      );
      await debtRepo.refreshOverdueStatuses(DateTime(2026, 3, 18));
      await debtRepo.recordPayment(
        debtId: owedByMe,
        amountMinor: 30000,
        paymentDate: DateTime(2026, 3, 18),
        accountId: ziraatTryAcc,
      );
      await debtRepo.recordPayment(
        debtId: owedToMe,
        amountMinor: 15000,
        paymentDate: DateTime(2026, 3, 18),
        accountId: ykbUsdAcc,
      );
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'Daily, Weekly, Monthly, Yearly summaries exclude transfers & debt cash flows and separate TRY/USD',
      () async {
        final daily = await reportService.getDailySummary(
          DateTime(2026, 3, 18),
        );
        expect(daily.income.tryMinor, 500000);
        expect(daily.expense.tryMinor, 120000);
        expect(daily.net.tryMinor, 380000);
        expect(daily.income.usdMinor, 0);
        expect(daily.expense.usdMinor, 0);
        expect(daily.transactionCount, 2);
        expect(daily.transferCount, 1);

        // 2026-03-18 is Wednesday; ISO week is Mon 2026-03-16 .. Sun 2026-03-22
        final weekly = await reportService.getWeeklySummary(
          DateTime(2026, 3, 18),
        );
        expect(weekly.income.tryMinor, 500000);
        expect(weekly.expense.tryMinor, 200000);
        expect(weekly.income.usdMinor, 100000);
        expect(weekly.expense.usdMinor, 0);
        expect(weekly.transferCount, 1);

        final monthly = await reportService.getMonthlySummary(2026, 3);
        expect(monthly.income.tryMinor, 500000);
        expect(monthly.expense.tryMinor, 200000);
        expect(monthly.income.usdMinor, 100000);
        expect(monthly.expense.usdMinor, 0);

        final yearly = await reportService.getYearlySummary(2026);
        expect(yearly.income.tryMinor, 800000);
        expect(yearly.expense.tryMinor, 200000);
        expect(yearly.income.usdMinor, 100000);
        expect(yearly.expense.usdMinor, 25000);
        expect(yearly.net.tryMinor, 600000);
        expect(yearly.net.usdMinor, 75000);
      },
    );

    test(
      'Applies bank, account, currency, and category filters correctly',
      () async {
        final filteredBank = await reportService.getMonthlySummary(
          2026,
          3,
          filter: TransactionFilter(bankId: ykbId),
        );
        expect(filteredBank.income.tryMinor, 0);
        expect(filteredBank.income.usdMinor, 100000);

        final filteredAcc = await reportService.getMonthlySummary(
          2026,
          3,
          filter: TransactionFilter(accountId: ziraatTryAcc),
        );
        expect(filteredAcc.income.tryMinor, 500000);
        expect(filteredAcc.income.usdMinor, 0);

        final filteredCurr = await reportService.getYearlySummary(
          2026,
          filter: const TransactionFilter(currency: CurrencyCode.usd),
        );
        expect(filteredCurr.income.tryMinor, 0);
        expect(filteredCurr.income.usdMinor, 100000);
        expect(filteredCurr.expense.usdMinor, 25000);

        final filteredCat = await reportService.getMonthlySummary(
          2026,
          3,
          filter: TransactionFilter(categoryId: foodCatId),
        );
        expect(filteredCat.expense.tryMinor, 120000);
        expect(filteredCat.income.tryMinor, 0);
        expect(filteredCat.transferCount, 0);
      },
    );

    test(
      'Account breakdown, group breakdown, 6-month trend, and debt report',
      () async {
        final acctBreakdowns = await reportService.getAccountBreakdowns(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );
        final ziraatBd = acctBreakdowns.firstWhere(
          (b) => b.account.id == ziraatTryAcc,
        );
        expect(ziraatBd.incomeMinor, 500000);
        expect(ziraatBd.expenseMinor, 200000);
        expect(ziraatBd.netMinor, 300000);
        // Balance: 100000 + 500000 - 200000 + 300000 - 70000 - 50000 - 30000 = 550000
        expect(ziraatBd.currentBalanceMinor, 550000);

        final ykbBd = acctBreakdowns.firstWhere(
          (b) => b.account.id == ykbUsdAcc,
        );
        expect(ykbBd.incomeMinor, 100000);
        expect(ykbBd.expenseMinor, 0);
        // Balance: 20000 + 100000 - 25000 + 2000 + 15000 = 112000
        expect(ykbBd.currentBalanceMinor, 112000);

        final groups = await reportService.getGroupBreakdowns(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
          currency: CurrencyCode.tryCurrency,
        );
        expect(groups.length, 2);
        expect(groups[0].category!.id, foodCatId);
        expect(groups[0].totalMinor, 120000);
        expect(groups[0].share, closeTo(0.6, 1e-9));
        expect(groups[1].category!.id, billCatId);
        expect(groups[1].totalMinor, 80000);
        expect(groups[1].share, closeTo(0.4, 1e-9));

        final trend = await reportService.getMonthlyTrend(
          months: 6,
          currency: CurrencyCode.tryCurrency,
          anchor: DateTime(2026, 3, 18),
        );
        expect(trend.length, 6);
        expect(trend.first.year, 2025);
        expect(trend.first.month, 10);
        expect(trend[1].year, 2025);
        expect(trend[1].month, 11);
        expect(trend[1].expenseMinor, 50000);
        expect(trend[3].month, 1);
        expect(trend[3].incomeMinor, 300000);
        expect(trend.last.year, 2026);
        expect(trend.last.month, 3);
        expect(trend.last.incomeMinor, 500000);
        expect(trend.last.expenseMinor, 200000);

        final debtReport = await reportService.getDebtReport(
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31, 23, 59, 59),
        );
        expect(debtReport.totalPrincipalOwedByMe.tryMinor, 100000);
        expect(debtReport.outstandingOwedByMe.tryMinor, 70000);
        expect(debtReport.totalPrincipalOwedToMe.usdMinor, 40000);
        expect(debtReport.outstandingOwedToMe.usdMinor, 25000);
        expect(debtReport.periodRepayments.tryMinor, 30000);
        expect(debtReport.periodCollections.usdMinor, 15000);
        expect(debtReport.overdueDebtCount, 1);
        expect(debtReport.activeDebtCount, 1);
        expect(debtReport.paidDebtCount, 0);
      },
    );
  });

  group('Backup & Restore (Scenario 19)', () {
    Future<({int tryAcc, int usdAcc, int debtId})> seedRichDb(
      AppDatabase db,
    ) async {
      final bankRepo = BankAccountRepository(db);
      final catRepo = CategoryRepository(db);
      final txRepo = TransactionRepository(db);
      final debtRepo = DebtRepository(db);

      final bankId = await bankRepo.createBank(name: 'Ziraat Bankası');
      final tryAcc = await bankRepo.createAccount(
        bankId: bankId,
        name: 'TL Ana',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 150000,
      );
      final usdAcc = await bankRepo.createAccount(
        bankId: bankId,
        name: 'USD Birikim',
        currency: CurrencyCode.usd,
        openingBalanceMinor: 25000,
      );
      final catId = await catRepo.createCategory(
        nameAr: 'اختبار',
        nameTr: 'Test Grup',
        monthlyBudgetMinor: 100000,
      );
      await txRepo.addIncome(
        accountId: tryAcc,
        amountMinor: 200000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime.utc(2026, 3, 1),
        description: 'Salary',
      );
      await txRepo.addExpense(
        accountId: tryAcc,
        amountMinor: 40000,
        currency: CurrencyCode.tryCurrency,
        categoryId: catId,
        date: DateTime.utc(2026, 3, 2),
        description: 'Lunch',
      );
      await txRepo.addTransfer(
        sourceAccountId: tryAcc,
        destinationAccountId: usdAcc,
        sourceAmountMinor: 70000,
        destinationAmountMinor: 2000,
        exchangeRate: 35.0,
        date: DateTime.utc(2026, 3, 3),
        description: 'FX',
      );
      final debtId = await debtRepo.createDebt(
        counterparty: 'Test Lender',
        principalMinor: 60000,
        currency: CurrencyCode.tryCurrency,
        direction: 'owed_by_me',
        createdDate: DateTime.utc(2026, 3, 1),
        installmentCount: 2,
        firstInstallmentDate: DateTime.utc(2026, 4, 1),
      );
      await debtRepo.recordPayment(
        debtId: debtId,
        amountMinor: 10000,
        paymentDate: DateTime.utc(2026, 3, 5),
        accountId: tryAcc,
        idempotencyKey: 'bk-pay-1',
      );

      // Expected balances:
      // tryAcc: 150000 + 200000 - 40000 - 70000 - 10000 = 230000
      // usdAcc: 25000 + 2000 = 27000
      return (tryAcc: tryAcc, usdAcc: usdAcc, debtId: debtId);
    }

    test(
      'Plain JSON backup/restore reproduces exact entities & balances',
      () async {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final srcDb = AppDatabase.forTesting(NativeDatabase.memory());
        final dstDb = AppDatabase.forTesting(NativeDatabase.memory());
        final tempDir = await Directory.systemTemp.createTemp(
          'wm_backup_plain_',
        );
        try {
          final seeded = await seedRichDb(srcDb);
          final backupService = BackupService(srcDb);
          final plainJson = await backupService.exportToJsonString();

          final root = jsonDecode(plainJson) as Map<String, dynamic>;
          expect(root['format'], BackupService.plainFormat);
          expect(root['schemaVersion'], BackupService.currentSchemaVersion);

          final safetyFile = File(
            p.join(tempDir.path, BackupService.safetyBackupFileName),
          );
          final dstBackup = BackupService(dstDb);
          await dstBackup.restoreFromRawString(
            plainJson,
            safetyBackupFile: safetyFile,
            safetyPassword: 'TestSafetyPassword#2026',
          );
          expect(await safetyFile.exists(), isTrue);
          final safetyContent = await safetyFile.readAsString();
          final safetyEnvelope =
              jsonDecode(safetyContent) as Map<String, dynamic>;
          expect(safetyEnvelope['format'], BackupService.encryptedFormat);
          expect(safetyContent, isNot(contains('"banks"')));

          final dstBankRepo = BankAccountRepository(dstDb);
          final dstDebtRepo = DebtRepository(dstDb);
          expect(
            await dstBankRepo.computeAccountBalanceMinor(seeded.tryAcc),
            230000,
          );
          expect(
            await dstBankRepo.computeAccountBalanceMinor(seeded.usdAcc),
            27000,
          );
          final debtSummary = (await dstDebtRepo.getDebtSummary(
            seeded.debtId,
          ))!;
          expect(debtSummary.paidMinor, 10000);
          expect(debtSummary.remainingMinor, 50000);
        } finally {
          await srcDb.close();
          await dstDb.close();
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'Encrypted AES-256-GCM backup/restore works and rejects wrong password, tampered ciphertext/MAC, and corrupted checksum',
      () async {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final srcDb = AppDatabase.forTesting(NativeDatabase.memory());
        final dstDb = AppDatabase.forTesting(NativeDatabase.memory());
        try {
          final seeded = await seedRichDb(srcDb);
          final srcBackup = BackupService(srcDb);
          final dstBackup = BackupService(dstDb);

          final plainJson = await srcBackup.exportToJsonString();
          final encryptedJson = await srcBackup.exportToJsonString(
            password: 'StrongPass123!',
          );

          final envelope = jsonDecode(encryptedJson) as Map<String, dynamic>;
          expect(envelope['format'], BackupService.encryptedFormat);

          // Wrong password throws BackupException
          await expectLater(
            () => dstBackup.restoreFromRawString(
              encryptedJson,
              password: 'WrongPassword!',
            ),
            throwsA(isA<BackupException>()),
          );

          // Tampered ciphertext throws BackupException
          final tamperedCipher = Map<String, dynamic>.from(envelope);
          final ctBytes = base64Decode(
            tamperedCipher['ciphertextB64'] as String,
          );
          ctBytes[0] ^= 0xFF;
          tamperedCipher['ciphertextB64'] = base64Encode(ctBytes);
          await expectLater(
            () => dstBackup.restoreFromRawString(
              jsonEncode(tamperedCipher),
              password: 'StrongPass123!',
            ),
            throwsA(isA<BackupException>()),
          );

          // Tampered MAC throws BackupException
          final tamperedMac = Map<String, dynamic>.from(envelope);
          final macBytes = base64Decode(tamperedMac['macB64'] as String);
          macBytes[0] ^= 0xAA;
          tamperedMac['macB64'] = base64Encode(macBytes);
          await expectLater(
            () => dstBackup.restoreFromRawString(
              jsonEncode(tamperedMac),
              password: 'StrongPass123!',
            ),
            throwsA(isA<BackupException>()),
          );

          // Corrupted checksum in plain JSON throws BackupException
          final corruptedPlain = jsonDecode(plainJson) as Map<String, dynamic>;
          corruptedPlain['checksum'] = '0' * 64;
          await expectLater(
            () => dstBackup.restoreFromRawString(jsonEncode(corruptedPlain)),
            throwsA(isA<BackupException>()),
          );

          // Valid encrypted restore reproduces exact entities & balances
          await dstBackup.restoreFromRawString(
            encryptedJson,
            password: 'StrongPass123!',
          );
          final dstBankRepo = BankAccountRepository(dstDb);
          expect(
            await dstBankRepo.computeAccountBalanceMinor(seeded.tryAcc),
            230000,
          );
          expect(
            await dstBankRepo.computeAccountBalanceMinor(seeded.usdAcc),
            27000,
          );
        } finally {
          await srcDb.close();
          await dstDb.close();
        }
      },
    );
  });

  group('Database Migrations & File Persistence (Scenario 20)', () {
    test(
      'Records v1, v2, v3, and v4 migrations on create and runMigrations runs cleanly for higher versions',
      () async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        try {
          // Trigger creation
          final initialMigrations = await db
              .select(db.databaseMigrations)
              .get();
          expect(initialMigrations.map((m) => m.version).toList(), [
            1,
            2,
            3,
            4,
            5,
            6,
          ]);

          final migrator = db.createMigrator();
          await db.runMigrations(migrator, 6, 7);

          final updatedMigrations = await db
              .select(db.databaseMigrations)
              .get();
          expect(updatedMigrations.map((m) => m.version).toList(), [
            1,
            2,
            3,
            4,
            5,
            6,
            7,
          ]);
        } finally {
          await db.close();
        }
      },
    );

    test(
      'Persists full state across closing and reopening a temp-file SQLite DB',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('wm_persist_');
        final dbFile = File(p.join(tempDir.path, 'whatmash_test.db'));

        int tryAcc;
        int debtId;
        try {
          // Session 1: write data and close
          final db1 = AppDatabase.forTesting(NativeDatabase(dbFile));
          final bankRepo1 = BankAccountRepository(db1);
          final txRepo1 = TransactionRepository(db1);
          final debtRepo1 = DebtRepository(db1);

          final bankId = await bankRepo1.createBank(name: 'VakıfBank');
          tryAcc = await bankRepo1.createAccount(
            bankId: bankId,
            name: 'TL Persistent',
            currency: CurrencyCode.tryCurrency,
            openingBalanceMinor: 100000,
          );
          await txRepo1.addIncome(
            accountId: tryAcc,
            amountMinor: 50050,
            currency: CurrencyCode.tryCurrency,
            date: DateTime(2026, 3, 18),
            description: 'Persisted salary',
          );
          debtId = await debtRepo1.createDebt(
            counterparty: 'Persisted Debt',
            principalMinor: 30000,
            currency: CurrencyCode.tryCurrency,
            direction: 'owed_by_me',
            createdDate: DateTime(2026, 3, 18),
          );
          await db1.close();

          // Session 2: reopen same file and verify exact persistence
          final db2 = AppDatabase.forTesting(NativeDatabase(dbFile));
          final bankRepo2 = BankAccountRepository(db2);
          final txRepo2 = TransactionRepository(db2);
          final debtRepo2 = DebtRepository(db2);

          expect(await bankRepo2.computeAccountBalanceMinor(tryAcc), 150050);
          final txs = await txRepo2.getTransactions();
          expect(txs.length, 1);
          expect(txs.single.description, 'Persisted salary');
          final debtSummary = (await debtRepo2.getDebtSummary(debtId))!;
          expect(debtSummary.debt.counterparty, 'Persisted Debt');
          expect(debtSummary.remainingMinor, 30000);
          await db2.close();
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );
  });
}
