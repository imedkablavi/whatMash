import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/l10n/app_localizations.dart';
import 'package:whatmash/core/theme/app_theme.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/data/repositories/transaction_repository.dart';
import 'package:whatmash/providers/app_providers.dart';
import 'package:whatmash/ui/screens/dashboard/dashboard_screen.dart';

void main() {
  testWidgets(
    'Dashboard date filter change labels balance "current" and does not alter current balance',
    (tester) async {
      final db = AppDatabase.forTesting(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
      addTearDown(db.close);

      final bankRepo = BankAccountRepository(db);
      final txRepo = TransactionRepository(db);
      final bankId = await bankRepo.createBank(name: 'Ziraat');
      final accId = await bankRepo.createAccount(
        bankId: bankId,
        name: 'Main TRY',
        currency: CurrencyCode.tryCurrency,
        openingBalanceMinor: 100000,
      );
      await txRepo.addIncome(
        accountId: accId,
        amountMinor: 50000,
        currency: CurrencyCode.tryCurrency,
        date: DateTime(2026, 12, 12),
      );

      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('tr'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: AppTheme.light(),
            home: const DashboardScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Şu an'), findsOneWidget);
      expect(find.text('₺1,500.00'), findsWidgets);

      container.read(dashboardFilterProvider.notifier).state =
          const DashboardFilterState(period: DashboardPeriod.previousMonth);
      await tester.pumpAndSettle();

      // Current balance remains ₺1,500.00 while historical period-end balance is shown separately.
      expect(find.text('Şu an'), findsOneWidget);
      expect(find.text('₺1,500.00'), findsWidgets);
      expect(find.textContaining('Dönem Sonu Bakiyesi'), findsOneWidget);
    },
  );
}
