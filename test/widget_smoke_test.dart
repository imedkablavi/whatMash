import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:whatmash/app.dart';
import 'package:whatmash/core/currency.dart';
import 'package:whatmash/data/database/app_database.dart';
import 'package:whatmash/data/repositories/savings_repository.dart';
import 'package:whatmash/providers/app_providers.dart';
import 'package:whatmash/router/app_router.dart';
import 'package:whatmash/services/receipt_service.dart';

void main() {
  testWidgets(
    'WhatMashApp boots RTL in Arabic, switches to LTR Turkish, and navigates all 5 tabs plus /income, /expenses, /subscriptions, /statements, /statements/import, /settings/developer-updates, /todo, /todo/new, /todo/categories, and /todo/settings',
    (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase.forTesting(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const WhatMashApp(enablePlatformIntegrations: false),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(tester.takeException(), isNull);

      // Default locale is Arabic (RTL)
      expect(container.read(localeProvider).languageCode, 'ar');
      final rtlDirection = Directionality.of(
        tester.element(find.byType(NavigationBar)),
      );
      expect(rtlDirection, TextDirection.rtl);

      // Navigate across all 5 NavigationBar tabs in Arabic
      for (var i = 0; i < 5; i++) {
        await tester.tap(find.byType(NavigationDestination).at(i));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
      }

      // Navigate directly to /income, /expenses, /subscriptions, /statements, /statements/import, /settings/developer-updates, /todo, /todo/new, /todo/categories, and /todo/settings in Arabic RTL
      final router = container.read(appRouterProvider);
      for (final route in [
        '/income',
        '/expenses',
        '/subscriptions',
        '/statements',
        '/statements/import',
        '/settings/developer-updates',
        '/todo',
        '/todo/new',
        '/todo/categories',
        '/todo/settings',
      ]) {
        router.push(route);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.takeException(),
          isNull,
          reason: 'Route $route threw in Arabic RTL',
        );
        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      // Switch locale to Turkish (LTR)
      await tester.runAsync(
        () => container.read(localeProvider.notifier).setLocale('tr'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(container.read(localeProvider).languageCode, 'tr');
      final ltrDirection = Directionality.of(
        tester.element(find.byType(NavigationBar)),
      );
      expect(ltrDirection, TextDirection.ltr);

      // Navigate across all 5 NavigationBar tabs in Turkish
      for (var i = 0; i < 5; i++) {
        await tester.tap(find.byType(NavigationDestination).at(i));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
      }

      // Navigate directly to /income, /expenses, /subscriptions, /statements, /statements/import, /settings/developer-updates, /todo, /todo/new, /todo/categories, and /todo/settings in Turkish LTR
      for (final route in [
        '/income',
        '/expenses',
        '/subscriptions',
        '/statements',
        '/statements/import',
        '/settings/developer-updates',
        '/todo',
        '/todo/new',
        '/todo/categories',
        '/todo/settings',
      ]) {
        router.push(route);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.takeException(),
          isNull,
          reason: 'Route $route threw in Turkish LTR',
        );
        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      // Unmount widget tree, dispose container, and close DB cleanly.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
      await tester.pump();
      await tester.runAsync(db.close);
    },
  );

  testWidgets(
    'All 7 new v5 routes (/budgets, /calendar, /savings, /savings/:id, /insights, /receipts, /monthly-review) render cleanly in Arabic RTL and Turkish LTR',
    (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase.forTesting(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wm_smoke_'),
      );
      final goalId = await tester.runAsync(
        () => SavingsRepository(db).createGoal(
          name: 'Emergency Fund',
          targetAmountMinor: 500000,
          currency: CurrencyCode.tryCurrency,
        ),
      );

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          receiptServiceProvider.overrideWithValue(
            ReceiptService(db, baseDirProvider: () async => tempDir!),
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const WhatMashApp(enablePlatformIntegrations: false),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);

      final newRoutes = [
        '/budgets',
        '/calendar',
        '/savings',
        '/savings/$goalId',
        '/insights',
        '/receipts',
        '/monthly-review',
      ];

      final router = container.read(appRouterProvider);

      // Arabic RTL
      expect(container.read(localeProvider).languageCode, 'ar');
      for (final route in newRoutes) {
        router.push(route);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          tester.takeException(),
          isNull,
          reason: 'Route $route threw in Arabic RTL',
        );
        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      // Switch to Turkish LTR
      await tester.runAsync(
        () => container.read(localeProvider.notifier).setLocale('tr'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(container.read(localeProvider).languageCode, 'tr');

      for (final route in newRoutes) {
        router.push(route);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          tester.takeException(),
          isNull,
          reason: 'Route $route threw in Turkish LTR',
        );
        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      // Clean teardown.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
      await tester.pump();
      await tester.runAsync(db.close);
      if (tempDir != null) {
        await tester.runAsync(() => tempDir.delete(recursive: true));
      }
    },
  );

  testWidgets(
    'v6 routes (/settings/diagnostics, /exchange-rates) render cleanly in Arabic RTL and Turkish LTR without errors or duplicate Hero tags',
    (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase.forTesting(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const WhatMashApp(enablePlatformIntegrations: false),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);

      final v6Routes = ['/settings/diagnostics', '/exchange-rates'];
      final router = container.read(appRouterProvider);

      void expectNoDuplicateHeroTags(String routeLabel) {
        final tags = tester
            .widgetList<Hero>(find.byType(Hero))
            .map((h) => h.tag)
            .toList();
        expect(
          tags.toSet().length,
          tags.length,
          reason: 'Duplicate Hero tag detected on $routeLabel: $tags',
        );
      }

      // Arabic RTL
      expect(container.read(localeProvider).languageCode, 'ar');
      for (final route in v6Routes) {
        router.push(route);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          tester.takeException(),
          isNull,
          reason: 'Route $route threw in Arabic RTL',
        );
        expect(
          Directionality.of(tester.element(find.byType(Scaffold).last)),
          TextDirection.rtl,
        );
        expectNoDuplicateHeroTags('$route (ar)');
        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      // Switch to Turkish LTR
      await tester.runAsync(
        () => container.read(localeProvider.notifier).setLocale('tr'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(container.read(localeProvider).languageCode, 'tr');

      for (final route in v6Routes) {
        router.push(route);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          tester.takeException(),
          isNull,
          reason: 'Route $route threw in Turkish LTR',
        );
        expect(
          Directionality.of(tester.element(find.byType(Scaffold).last)),
          TextDirection.ltr,
        );
        expectNoDuplicateHeroTags('$route (tr)');
        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      // Clean teardown.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
      await tester.pump();
      await tester.runAsync(db.close);
    },
  );
}
