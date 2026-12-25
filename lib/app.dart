import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/l10n/app_localizations.dart';
import 'core/theme/app_theme.dart';
import 'core/updates/update_models.dart';
import 'providers/app_providers.dart';
import 'router/app_router.dart';
import 'services/native_bridge_service.dart';
import 'ui/screens/splash/app_lock_screen.dart';

class WhatMashApp extends ConsumerStatefulWidget {
  const WhatMashApp({super.key, this.enablePlatformIntegrations = true});

  /// Can be disabled in headless widget tests to avoid platform channel calls.
  final bool enablePlatformIntegrations;

  @override
  ConsumerState<WhatMashApp> createState() => _WhatMashAppState();
}

class _WhatMashAppState extends ConsumerState<WhatMashApp>
    with WidgetsBindingObserver {
  StreamSubscription<RawBankEvent>? _bankEventSub;
  StreamSubscription<String>? _navRouteSub;
  StreamSubscription<Map<dynamic, dynamic>>? _updateEventSub;
  bool _initialized = false;
  String? _deferredRoute;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.enablePlatformIntegrations) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _initIntegrations());
    }
  }

  Future<void> _initIntegrations() async {
    if (_initialized || !mounted) return;
    _initialized = true;

    try {
      final lockService = ref.read(appLockServiceProvider);
      final pinEnabled = await lockService.isPinEnabled();
      if (mounted && pinEnabled) {
        ref.read(appUnlockedProvider.notifier).state = false;
      }
    } catch (_) {
      // Ignore in test/unsupported environments.
    }

    // Process overdue debts, missed recurring rules, and due subscriptions.
    await _runScheduledMaintenance();

    try {
      final notifService = ref.read(notificationServiceProvider);
      await notifService.initialize(onNotificationTap: _handleDeepLinkRoute);
      final isAr = ref.read(localeProvider).languageCode == 'ar';
      await notifService.rescheduleAllRules(isArabic: isAr);
    } catch (_) {}

    // Handle Android home-screen widget navigation (cold launch + warm resume).
    try {
      final bridge = ref.read(nativeBridgeProvider);
      final initialRoute = await bridge.consumeInitialRoute();
      if (initialRoute != null && initialRoute.isNotEmpty) {
        _handleDeepLinkRoute(initialRoute);
      }
      _navRouteSub = bridge.navigationRouteStream.listen(_handleDeepLinkRoute);
    } catch (_) {}

    try {
      final monitoring = ref.read(bankMonitoringServiceProvider);
      await monitoring.syncConfigToNative();
      await monitoring.drainNativeEvents();

      final bridge = ref.read(nativeBridgeProvider);
      _bankEventSub = bridge.bankEventsStream.listen((event) async {
        try {
          await monitoring.ingestRawEvent(
            sourceType: event.sourceType,
            senderIdentifier: event.senderIdentifier,
            text: event.text,
            receivedAt: event.receivedAt,
          );
        } catch (_) {}
      });
    } catch (_) {}

    _scheduleWidgetSync();

    // Secure LAN Auto-Update startup verification & optional non-blocking check.
    try {
      final updateService = ref.read(lanUpdateServiceProvider);
      await updateService.verifyPostUpdateDatabaseIntegrity();
      await updateService.refreshEnvironmentStatus();
      final bridge = ref.read(nativeBridgeProvider);
      _updateEventSub = bridge.updateEventsStream.listen((event) {
        updateService.handleUpdateEvent(event).catchError((_) {});
      });
      unawaited(_maybeAutoCheckUpdates());
    } catch (_) {}
  }

  Future<void> _maybeAutoCheckUpdates() async {
    if (!widget.enablePlatformIntegrations || !mounted) return;
    try {
      final updateService = ref.read(lanUpdateServiceProvider);
      final settings = await updateService.loadSettings();
      if (settings.channel != UpdateChannel.lanDev ||
          !settings.autoCheckOnOpen) {
        return;
      }
      final manifest = await updateService.checkForUpdate(isManual: false);
      if (manifest != null &&
          settings.autoDownloadOnWifi &&
          updateService.state.isOnWifi) {
        await updateService.downloadAndVerifyUpdate(manifest);
      }
    } catch (_) {}
  }

  Future<void> _runScheduledMaintenance() async {
    try {
      await ref.read(debtRepoProvider).refreshOverdueStatuses();
    } catch (_) {}
    try {
      await ref.read(recurringRepoProvider).processDueOccurrences();
    } catch (_) {}
    try {
      await ref.read(subscriptionRepoProvider).processDueBillingPeriods();
    } catch (_) {}
  }

  void _scheduleWidgetSync() {
    if (!widget.enablePlatformIntegrations || !mounted) return;
    final filter = ref.read(dashboardFilterProvider);
    final range = filter.resolveRange();
    final localeCode = ref.read(localeProvider).languageCode;
    final periodLabel = formatWidgetPeriodLabel(filter, localeCode);
    ref
        .read(widgetSyncServiceProvider)
        .scheduleSync(
          start: range.start,
          end: range.end,
          periodLabel: periodLabel,
          localeCode: localeCode,
        );
  }

  void _handleDeepLinkRoute(String route) {
    if (!mounted || route.isEmpty || !route.startsWith('/')) return;
    final isUnlocked = ref.read(appUnlockedProvider);
    if (!isUnlocked) {
      _deferredRoute = route;
      return;
    }
    try {
      final router = ref.read(appRouterProvider);
      if (route == '/') {
        router.go('/');
      } else {
        router.push(route);
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.enablePlatformIntegrations) return;
    if (state == AppLifecycleState.resumed) {
      ref
          .read(bankMonitoringServiceProvider)
          .drainNativeEvents()
          .catchError((_) => 0);
      _runScheduledMaintenance().then((_) => _scheduleWidgetSync());
      ref
          .read(lanUpdateServiceProvider)
          .refreshInstallPermission()
          .catchError((_) {});
      unawaited(_maybeAutoCheckUpdates());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _bankEventSub?.cancel();
    _navRouteSub?.cancel();
    _updateEventSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locale = ref.watch(localeProvider);
    final themeMode = ref.watch(themeModeProvider);
    final router = ref.watch(appRouterProvider);
    final isUnlocked = ref.watch(appUnlockedProvider);

    // Keep the Android home-screen widget snapshot synchronized reactively
    // whenever transactions, transfers, subscriptions, recurring occurrences,
    // dashboard period filter, or locale change.
    if (widget.enablePlatformIntegrations) {
      ref.listen(activityFeedProvider, (_, _) => _scheduleWidgetSync());
      ref.listen(
        subscriptionsWithMetaProvider,
        (_, _) => _scheduleWidgetSync(),
      );
      ref.listen(
        subscriptionBillingHistoryProvider,
        (_, _) => _scheduleWidgetSync(),
      );
      ref.listen(dashboardFilterProvider, (_, _) => _scheduleWidgetSync());
      ref.listen(localeProvider, (_, _) => _scheduleWidgetSync());
    }

    return MaterialApp.router(
      title: 'WhatMash',
      debugShowCheckedModeBanner: false,
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: themeMode,
      routerConfig: router,
      builder: (context, child) {
        final content = child ?? const SizedBox.shrink();
        if (!isUnlocked) {
          return AppLockScreen(
            onUnlocked: () {
              ref.read(appUnlockedProvider.notifier).state = true;
              final pending = _deferredRoute;
              _deferredRoute = null;
              if (pending != null) {
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => _handleDeepLinkRoute(pending),
                );
              }
            },
          );
        }
        return content;
      },
    );
  }
}
