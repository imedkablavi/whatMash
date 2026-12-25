import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../ui/screens/accounts/account_detail_screen.dart';
import '../ui/screens/accounts/account_form_screen.dart';
import '../ui/screens/accounts/accounts_screen.dart';
import '../ui/screens/accounts/bank_form_screen.dart';
import '../ui/screens/budgets/budgets_screen.dart';
import '../ui/screens/calendar/calendar_screen.dart';
import '../ui/screens/categories/categories_screen.dart';
import '../ui/screens/dashboard/dashboard_screen.dart';
import '../ui/screens/debts/debt_detail_screen.dart';
import '../ui/screens/debts/debt_form_screen.dart';
import '../ui/screens/debts/debts_screen.dart';
import '../ui/screens/exchange/exchange_rate_screen.dart';
import '../ui/screens/insights/insights_screen.dart';
import '../ui/screens/monthly_review/monthly_review_screen.dart';
import '../ui/screens/receipts/receipts_screen.dart';
import '../ui/screens/recurring/expenses_overview_screen.dart';
import '../ui/screens/recurring/income_overview_screen.dart';
import '../ui/screens/recurring/recurring_expense_detail_screen.dart';
import '../ui/screens/recurring/recurring_expense_form_screen.dart';
import '../ui/screens/recurring/recurring_income_detail_screen.dart';
import '../ui/screens/recurring/recurring_income_form_screen.dart';
import '../ui/screens/reports/reports_screen.dart';
import '../ui/screens/savings/savings_detail_screen.dart';
import '../ui/screens/savings/savings_screen.dart';
import '../ui/screens/settings/backup_restore_screen.dart';
import '../ui/screens/settings/bank_monitoring_screen.dart';
import '../ui/screens/settings/developer_updates_screen.dart';
import '../ui/screens/settings/lan_diagnostics_screen.dart';
import '../ui/screens/settings/notification_settings_screen.dart';
import '../ui/screens/settings/pending_suggestions_screen.dart';
import '../ui/screens/settings/security_settings_screen.dart';
import '../ui/screens/settings/settings_screen.dart';
import '../ui/screens/splash/app_lock_screen.dart';
import '../ui/screens/splash/splash_screen.dart';
import '../ui/screens/statements/statement_batch_detail_screen.dart';
import '../ui/screens/statements/statement_import_hub_screen.dart';
import '../ui/screens/statements/statement_import_wizard_screen.dart';
import '../ui/screens/subscriptions/subscription_detail_screen.dart';
import '../ui/screens/subscriptions/subscription_form_screen.dart';
import '../ui/screens/subscriptions/subscription_history_screen.dart';
import '../ui/screens/subscriptions/subscriptions_screen.dart';
import '../ui/screens/todo/todo_categories_screen.dart';
import '../ui/screens/todo/todo_detail_screen.dart';
import '../ui/screens/todo/todo_form_screen.dart';
import '../ui/screens/todo/todo_home_screen.dart';
import '../ui/screens/todo/todo_notification_settings_screen.dart';
import '../ui/screens/transactions/transaction_form_screen.dart';
import '../ui/screens/transactions/transactions_screen.dart';
import '../ui/screens/transactions/transfer_form_screen.dart';

final rootNavigatorKey = GlobalKey<NavigatorState>();

final appRouterProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: '/',
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return _MainShellScaffold(navigationShell: navigationShell);
        },
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => const DashboardScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/accounts',
                builder: (context, state) => const AccountsScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/transactions',
                builder: (context, state) => const TransactionsScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/debts',
                builder: (context, state) => const DebtsScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/settings',
                builder: (context, state) => const SettingsScreen(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/splash',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SplashScreen(),
      ),
      GoRoute(
        path: '/lock',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const AppLockScreen(),
      ),
      GoRoute(
        path: '/accounts/bank/new',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const BankFormScreen(),
      ),
      GoRoute(
        path: '/accounts/bank/:id/edit',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '');
          return BankFormScreen(bankId: id);
        },
      ),
      GoRoute(
        path: '/accounts/new',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final bankIdQuery = int.tryParse(
            state.uri.queryParameters['bankId'] ?? '',
          );
          return AccountFormScreen(initialBankId: bankIdQuery);
        },
      ),
      GoRoute(
        path: '/accounts/:id/edit',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '');
          return AccountFormScreen(accountId: id);
        },
      ),
      GoRoute(
        path: '/accounts/:id',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
          return AccountDetailScreen(accountId: id);
        },
      ),
      GoRoute(
        path: '/transactions/new',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final query = state.uri.queryParameters;
          return TransactionFormScreen(
            initialType: query['type'] ?? 'expense',
            transactionId: int.tryParse(query['txId'] ?? ''),
            initialAccountId: int.tryParse(query['accountId'] ?? ''),
          );
        },
      ),
      GoRoute(
        path: '/transactions/transfer',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final query = state.uri.queryParameters;
          return TransferFormScreen(
            transferId: int.tryParse(query['transferId'] ?? ''),
            initialSourceAccountId: int.tryParse(
              query['sourceAccountId'] ?? '',
            ),
          );
        },
      ),
      GoRoute(
        path: '/debts/new',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final query = state.uri.queryParameters;
          return DebtFormScreen(
            debtId: int.tryParse(query['debtId'] ?? ''),
            initialDirection: query['direction'] ?? 'owed_by_me',
          );
        },
      ),
      GoRoute(
        path: '/debts/:id',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
          return DebtDetailScreen(debtId: id);
        },
      ),
      GoRoute(
        path: '/settings/categories',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const CategoriesScreen(),
      ),
      GoRoute(
        path: '/settings/reports',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const ReportsScreen(),
      ),
      GoRoute(
        path: '/settings/notifications',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const NotificationSettingsScreen(),
      ),
      GoRoute(
        path: '/settings/monitoring',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const BankMonitoringScreen(),
      ),
      GoRoute(
        path: '/settings/monitoring/pending',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const PendingSuggestionsScreen(),
      ),
      GoRoute(
        path: '/settings/backup',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const BackupRestoreScreen(),
      ),
      GoRoute(
        path: '/settings/security',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SecuritySettingsScreen(),
      ),
      GoRoute(
        path: '/settings/developer-updates',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const DeveloperUpdatesScreen(),
      ),
      GoRoute(
        path: '/statements',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const StatementImportHubScreen(),
      ),
      GoRoute(
        path: '/statements/import',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const StatementImportWizardScreen(),
      ),
      GoRoute(
        path: '/statements/batch/:id',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
          return StatementBatchDetailScreen(batchId: id);
        },
      ),
      GoRoute(
        path: '/income',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const IncomeOverviewScreen(),
      ),
      GoRoute(
        path: '/income/recurring/new',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const RecurringIncomeFormScreen(),
      ),
      GoRoute(
        path: '/income/recurring/:id/edit',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '');
          return RecurringIncomeFormScreen(ruleId: id);
        },
      ),
      GoRoute(
        path: '/income/recurring/:id',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
          return RecurringIncomeDetailScreen(ruleId: id);
        },
      ),
      GoRoute(
        path: '/expenses',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const ExpensesOverviewScreen(),
      ),
      GoRoute(
        path: '/expenses/recurring/new',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const RecurringExpenseFormScreen(),
      ),
      GoRoute(
        path: '/expenses/recurring/:id/edit',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '');
          return RecurringExpenseFormScreen(ruleId: id);
        },
      ),
      GoRoute(
        path: '/expenses/recurring/:id',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
          return RecurringExpenseDetailScreen(ruleId: id);
        },
      ),
      GoRoute(
        path: '/subscriptions',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SubscriptionsScreen(),
      ),
      GoRoute(
        path: '/subscriptions/new',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SubscriptionFormScreen(),
      ),
      GoRoute(
        path: '/subscriptions/history',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SubscriptionHistoryScreen(),
      ),
      GoRoute(
        path: '/subscriptions/:id/edit',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '');
          return SubscriptionFormScreen(subscriptionId: id);
        },
      ),
      GoRoute(
        path: '/subscriptions/:id',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
          return SubscriptionDetailScreen(subscriptionId: id);
        },
      ),
      GoRoute(
        path: '/todo',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const TodoHomeScreen(),
      ),
      GoRoute(
        path: '/todo/new',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const TodoFormScreen(),
      ),
      GoRoute(
        path: '/todo/categories',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const TodoCategoriesScreen(),
      ),
      GoRoute(
        path: '/todo/settings',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const TodoNotificationSettingsScreen(),
      ),
      GoRoute(
        path: '/todo/:id/edit',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '');
          return TodoFormScreen(taskId: id);
        },
      ),
      GoRoute(
        path: '/todo/:id',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
          return TodoDetailScreen(taskId: id);
        },
      ),
      GoRoute(
        path: '/budgets',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const BudgetsScreen(),
      ),
      GoRoute(
        path: '/calendar',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const CalendarScreen(),
      ),
      GoRoute(
        path: '/savings',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SavingsScreen(),
      ),
      GoRoute(
        path: '/savings/:id',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
          return SavingsDetailScreen(goalId: id);
        },
      ),
      GoRoute(
        path: '/insights',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const InsightsScreen(),
      ),
      GoRoute(
        path: '/receipts',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const ReceiptsScreen(),
      ),
      GoRoute(
        path: '/monthly-review',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const MonthlyReviewScreen(),
      ),
      GoRoute(
        path: '/settings/diagnostics',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const LanDiagnosticsScreen(),
      ),
      GoRoute(
        path: '/exchange-rates',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const ExchangeRateScreen(),
      ),
    ],
  );
});

class _MainShellScaffold extends ConsumerWidget {
  const _MainShellScaffold({required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final pendingCount =
        ref.watch(pendingSuggestionsProvider).valueOrNull?.length ?? 0;

    return Scaffold(
      body: navigationShell,
      bottomNavigationBar: NavigationBar(
        selectedIndex: navigationShell.currentIndex,
        onDestinationSelected: (index) {
          navigationShell.goBranch(
            index,
            initialLocation: index == navigationShell.currentIndex,
          );
        },
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.home_outlined),
            selectedIcon: const Icon(Icons.home_rounded),
            label: l10n.tr('navHome'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.account_balance_outlined),
            selectedIcon: const Icon(Icons.account_balance_rounded),
            label: l10n.tr('navAccounts'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.swap_vert_circle_outlined),
            selectedIcon: const Icon(Icons.swap_vert_circle_rounded),
            label: l10n.tr('navTransactions'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.handshake_outlined),
            selectedIcon: const Icon(Icons.handshake_rounded),
            label: l10n.tr('navDebts'),
          ),
          NavigationDestination(
            icon: pendingCount > 0
                ? Badge(
                    label: Text('$pendingCount'),
                    child: const Icon(Icons.settings_outlined),
                  )
                : const Icon(Icons.settings_outlined),
            selectedIcon: pendingCount > 0
                ? Badge(
                    label: Text('$pendingCount'),
                    child: const Icon(Icons.settings_rounded),
                  )
                : const Icon(Icons.settings_rounded),
            label: l10n.tr('navSettings'),
          ),
        ],
      ),
    );
  }
}
