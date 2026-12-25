import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/core/l10n/app_localizations.dart';
import 'package:whatmash/core/theme/app_theme.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/bank_account_repository.dart';
import 'package:whatmash/providers/app_providers.dart';
import 'package:whatmash/ui/screens/dashboard/dashboard_screen.dart';
import 'package:whatmash/ui/screens/transactions/transaction_form_screen.dart';

AppDatabase _openTestDb() => AppDatabase.forTesting(
  DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true),
);

Widget _buildLocalizedApp({
  required ProviderContainer container,
  required Widget home,
  Locale locale = const Locale('tr'),
}) {
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.light(),
      home: home,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ---------------------------------------------------------------------------
  // 1. MoneyFormatter.parseDetailed() & parseToMinor() full matrix
  // ---------------------------------------------------------------------------
  group('MoneyFormatter strict locale-aware parsing matrix', () {
    final validCases = <String, int>{
      '1250': 125000,
      '1250.50': 125050,
      '1250,50': 125050,
      '1.250,50': 125050,
      '1,250.50': 125050,
      '1,234,567': 123456700,
      '1.234.567': 123456700,
      '1,234,567.89': 123456789,
      '1.234.567,89': 123456789,
      '0': 0,
      '0.00': 0,
      '0,05': 5,
      '28.5': 2850,
      '28,5': 2850,
      '.50': 50,
      ',5': 50,
      '+125.25': 12525,
      // Arabic-Indic & Persian digits + Arabic decimal/thousands separators
      '١٢٥٠٫٥٠': 125050,
      '۱۲۵۰٫۵۰': 125050,
      '١٬٢٥٠٫٥٠': 125050,
      '۱۲٬۳۴۵٫۶۷': 1234567,
      // Currency symbols & codes + whitespace
      '₺1.250,50': 125050,
      '1,250.50 \$': 125050,
      '\$ 1,250.50 USD': 125050,
      'TRY 1.250,50': 125050,
      '1.250,50 TL': 125050,
      '  tl   1250,50  ': 125050,
      'usd 99.99': 9999,
      '  ₺  1 250,50 ': 125050,
    };

    for (final entry in validCases.entries) {
      test('parses "${entry.key}" -> ${entry.value} minor units', () {
        final detailed = MoneyFormatter.parseDetailed(entry.key);
        expect(detailed.isValid, isTrue, reason: 'error=${detailed.error}');
        expect(detailed.error, isNull);
        expect(detailed.amountMinor, entry.value);
        expect(MoneyFormatter.parseToMinor(entry.key), entry.value);
      });
    }

    test('negative handling respects allowNegative flag', () {
      for (final raw in ['-100', '-1.250,50', '-₺25.25', r'-$10.00']) {
        final denied = MoneyFormatter.parseDetailed(raw);
        expect(denied.isValid, isFalse);
        expect(denied.amountMinor, isNull);
        expect(denied.error, MoneyParseError.negativeNotAllowed);
        expect(MoneyFormatter.parseToMinor(raw), isNull);
      }

      expect(MoneyFormatter.parseToMinor('-100', allowNegative: true), -10000);
      expect(
        MoneyFormatter.parseToMinor('-1.250,50', allowNegative: true),
        -125050,
      );
      expect(
        MoneyFormatter.parseToMinor('-₺25.25', allowNegative: true),
        -2525,
      );
      expect(MoneyFormatter.parseToMinor('-0.00', allowNegative: true), 0);
    });

    test('empty and whitespace/symbol-only inputs fail with empty', () {
      for (final raw in [
        '',
        '   ',
        '\t\n',
        '₺',
        r'$',
        'TRY',
        'TL',
        'USD',
        '+',
      ]) {
        final res = MoneyFormatter.parseDetailed(raw);
        expect(res.isValid, isFalse, reason: 'input="$raw"');
        expect(res.error, MoneyParseError.empty, reason: 'input="$raw"');
        expect(MoneyFormatter.parseToMinor(raw), isNull);
      }
    });

    test('invalid characters fail with invalidCharacters', () {
      for (final raw in [
        '12abc',
        '€100',
        '100_000',
        '1-2',
        '--100',
        '+-100',
        '100-50',
        'NaN',
        '1e5',
      ]) {
        final res = MoneyFormatter.parseDetailed(raw, allowNegative: true);
        expect(res.isValid, isFalse, reason: 'input="$raw"');
        expect(
          res.error,
          MoneyParseError.invalidCharacters,
          reason: 'input="$raw"',
        );
        expect(MoneyFormatter.parseToMinor(raw, allowNegative: true), isNull);
      }
    });

    test('invalid grouping fails with invalidGrouping', () {
      for (final raw in [
        '1.25,50',
        '12.34.56',
        '12,34,56',
        '1,23.45',
        '1.234,56,78',
        '1,234.56.78',
        '100.',
        '100,',
        '1.234,',
        '1,234.',
        '1234,567.89',
        '1234.567,89',
      ]) {
        final res = MoneyFormatter.parseDetailed(raw);
        expect(res.isValid, isFalse, reason: 'input="$raw"');
        expect(
          res.error,
          MoneyParseError.invalidGrouping,
          reason: 'input="$raw"',
        );
      }
    });

    test('overflow inputs fail with overflow', () {
      for (final raw in [
        '90000000000001',
        '999999999999999999999999999',
        '100000000000000.00',
      ]) {
        final res = MoneyFormatter.parseDetailed(raw);
        expect(res.isValid, isFalse, reason: 'input="$raw"');
        expect(res.error, MoneyParseError.overflow, reason: 'input="$raw"');
      }
    });

    test('excess precision rejected by default and rounded when opted in', () {
      for (final raw in ['12.3456', '12,3456', '.123', '1234.567']) {
        final strict = MoneyFormatter.parseDetailed(raw);
        expect(strict.isValid, isFalse, reason: 'input="$raw"');
        expect(
          strict.error,
          MoneyParseError.excessPrecision,
          reason: 'input="$raw"',
        );
      }

      // Half-up integer rounding when allowRounding: true
      expect(MoneyFormatter.parseToMinor('12.3456', allowRounding: true), 1235);
      expect(MoneyFormatter.parseToMinor('12.3449', allowRounding: true), 1234);
      expect(
        MoneyFormatter.parseToMinor('1234.567', allowRounding: true),
        123457,
      );
    });

    test('ambiguous single-separator inputs rejected by default', () {
      for (final raw in ['1,250', '1.250', '12,345', '999.000']) {
        final strict = MoneyFormatter.parseDetailed(raw);
        expect(strict.isValid, isFalse, reason: 'input="$raw"');
        expect(
          strict.error,
          MoneyParseError.ambiguousSeparator,
          reason: 'input="$raw"',
        );
        expect(MoneyFormatter.parseToMinor(raw), isNull);
      }

      // Opt-in ambiguous thousands treats them as whole major units
      expect(
        MoneyFormatter.parseToMinor('1,250', allowAmbiguousThousands: true),
        125000,
      );
      expect(
        MoneyFormatter.parseToMinor('1.250', allowAmbiguousThousands: true),
        125000,
      );
      expect(
        MoneyFormatter.parseToMinor('12,345', allowAmbiguousThousands: true),
        1234500,
      );
    });
  });

  // ---------------------------------------------------------------------------
  // 2. TransactionFormScreen explicit account safety
  // ---------------------------------------------------------------------------
  group('TransactionFormScreen explicit account selection UX', () {
    late AppDatabase db;
    late BankAccountRepository bankRepo;
    late ProviderContainer container;
    late int ziraatBankId;
    late int acc5001Id;
    late int acc5002Id;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      db = _openTestDb();
      bankRepo = BankAccountRepository(db);
      ziraatBankId = await bankRepo.createBank(name: 'Ziraat Bankası');
      acc5001Id = await bankRepo.createAccount(
        bankId: ziraatBankId,
        name: 'Vadesiz TRY 5001',
        currency: CurrencyCode.tryCurrency,
        maskedAccountNumber: '****5001',
        openingBalanceMinor: 100000,
      );
      acc5002Id = await bankRepo.createAccount(
        bankId: ziraatBankId,
        name: 'Vadesiz TRY 5002',
        currency: CurrencyCode.tryCurrency,
        maskedAccountNumber: '****5002',
        openingBalanceMinor: 50000,
      );
      container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    testWidgets(
      'initialAccountId == null starts unselected and refuses to save',
      (tester) async {
        await tester.pumpWidget(
          _buildLocalizedApp(
            container: container,
            home: const TransactionFormScreen(initialType: 'expense'),
          ),
        );
        await tester.pumpAndSettle();

        final dropdown = tester.widget<DropdownButtonFormField<int>>(
          find.byType(DropdownButtonFormField<int>),
        );
        expect(dropdown.initialValue, isNull);

        // Enter a valid amount, leave account unselected, and tap Save.
        await tester.enterText(find.byType(TextFormField).first, '25.25');
        final saveBtn = find.text('Kaydet');
        await tester.scrollUntilVisible(
          saveBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        // Scroll back up to verify the inline validation error and zero persisted rows.
        await tester.scrollUntilVisible(
          find.byType(DropdownButtonFormField<int>),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Hesap Seçin'), findsNWidgets(2));
        final rows = await db.select(db.transactions).get();
        expect(rows, isEmpty);
      },
    );

    testWidgets(
      'initialAccountId pointing to Ziraat 5001 preselects 5001, shows full confirmation summary, and saves strictly to 5001',
      (tester) async {
        var popped = false;
        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {},
                    child: const Text('HOME'),
                  ),
                ),
              ),
            ),
            GoRoute(
              path: '/tx/new',
              builder: (_, _) => TransactionFormScreen(
                initialType: 'expense',
                initialAccountId: acc5001Id,
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              locale: const Locale('tr'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              theme: AppTheme.light(),
              routerConfig: router,
            ),
          ),
        );
        router.push('/tx/new').then((_) => popped = true);
        await tester.pumpAndSettle();

        final dropdown = tester.widget<DropdownButtonFormField<int>>(
          find.byType(DropdownButtonFormField<int>),
        );
        expect(dropdown.initialValue, acc5001Id);

        // Confirmation summary displays bank name, account name, masked number, and currency.
        expect(find.text('Ziraat Bankası'), findsOneWidget);
        expect(find.textContaining('Vadesiz TRY 5001'), findsWidgets);
        expect(find.text('****5001'), findsOneWidget);
        expect(find.text('TRY'), findsWidgets);

        await tester.enterText(find.byType(TextFormField).first, '100,00');
        final saveBtn = find.text('Kaydet');
        await tester.scrollUntilVisible(
          saveBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(popped, isTrue);
        final rows = await db.select(db.transactions).get();
        expect(rows, hasLength(1));
        expect(rows.single.accountId, acc5001Id);
        expect(rows.single.accountId, isNot(acc5002Id));
        expect(rows.single.amountMinor, 10000);
        expect(rows.single.currency, 'TRY');
      },
    );

    testWidgets(
      'stale/invalid initialAccountId (99999) shows warning banner, does not fall back, and blocks save',
      (tester) async {
        await tester.pumpWidget(
          _buildLocalizedApp(
            container: container,
            home: const TransactionFormScreen(
              initialType: 'expense',
              initialAccountId: 99999,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final dropdown = tester.widget<DropdownButtonFormField<int>>(
          find.byType(DropdownButtonFormField<int>),
        );
        expect(dropdown.initialValue, isNull);
        expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
        expect(
          find.text(
            'Önceden seçilen hesap bulunamadı veya arşivlenmiş. Lütfen kaydetmeden önce aktif bir hesap seçin.',
          ),
          findsOneWidget,
        );

        await tester.enterText(find.byType(TextFormField).first, '50.00');
        final saveBtn = find.text('Kaydet');
        await tester.scrollUntilVisible(
          saveBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        final rows = await db.select(db.transactions).get();
        expect(rows, isEmpty);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 3. Dashboard quick actions forward filtered accountId
  // ---------------------------------------------------------------------------
  group('Dashboard quick actions accountId propagation', () {
    testWidgets(
      'forwards Ziraat 5001 accountId on Add Income, Add Expense, and Transfer quick actions',
      (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final db = _openTestDb();
        final bankRepo = BankAccountRepository(db);
        final bankId = await bankRepo.createBank(name: 'Ziraat Bankası');
        final acc5001Id = await bankRepo.createAccount(
          bankId: bankId,
          name: 'Vadesiz TRY 5001',
          currency: CurrencyCode.tryCurrency,
          maskedAccountNumber: '****5001',
          openingBalanceMinor: 250000,
        );
        await bankRepo.createAccount(
          bankId: bankId,
          name: 'Vadesiz TRY 5002',
          currency: CurrencyCode.tryCurrency,
          maskedAccountNumber: '****5002',
          openingBalanceMinor: 100000,
        );

        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        container.read(dashboardFilterProvider.notifier).state =
            DashboardFilterState(accountId: acc5001Id);

        final capturedRoutes = <String>[];
        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(path: '/', builder: (_, _) => const DashboardScreen()),
            GoRoute(
              path: '/transactions/new',
              builder: (_, state) {
                capturedRoutes.add(state.uri.toString());
                return const Scaffold(body: Text('TX_ROUTE'));
              },
            ),
            GoRoute(
              path: '/transactions/transfer',
              builder: (_, state) {
                capturedRoutes.add(state.uri.toString());
                return const Scaffold(body: Text('TRANSFER_ROUTE'));
              },
            ),
          ],
        );

        addTearDown(() async {
          router.dispose();
          container.dispose();
          await db.close();
        });

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              locale: const Locale('tr'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              theme: AppTheme.light(),
              routerConfig: router,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // 1. Add Income quick action
        final incomeBtn = find.text('Gelir Ekle');
        await tester.scrollUntilVisible(
          incomeBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(incomeBtn);
        await tester.pumpAndSettle();
        expect(
          capturedRoutes.last,
          '/transactions/new?type=income&accountId=$acc5001Id',
        );
        router.pop();
        await tester.pumpAndSettle();

        // 2. Add Expense quick action
        final expenseBtn = find.text('Gider Ekle');
        await tester.ensureVisible(expenseBtn);
        await tester.tap(expenseBtn);
        await tester.pumpAndSettle();
        expect(
          capturedRoutes.last,
          '/transactions/new?type=expense&accountId=$acc5001Id',
        );
        router.pop();
        await tester.pumpAndSettle();

        // 3. Transfer quick action
        final transferBtn = find.text('Para Transferi');
        await tester.ensureVisible(transferBtn);
        await tester.tap(transferBtn);
        await tester.pumpAndSettle();
        expect(
          capturedRoutes.last,
          '/transactions/transfer?sourceAccountId=$acc5001Id',
        );
      },
    );
  });
}
