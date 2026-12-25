import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/updates/update_models.dart';
import '../../../providers/app_providers.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = ref.watch(localeProvider);
    final themeMode = ref.watch(themeModeProvider);
    final pendingCount = ref
        .watch(pendingSuggestionsProvider)
        .maybeWhen(data: (list) => list.length, orElse: () => 0);
    final updateState = ref.watch(lanUpdateStateProvider);
    final isLanDevChannel =
        updateState.settings.channel == UpdateChannel.lanDev;
    final versionText = updateState.installedInfo != null
        ? '${updateState.installedInfo!.versionName}+${updateState.installedInfo!.versionCode}'
        : '2.1.0+7';

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('settings'))),
      body: ListView(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 36),
        children: [
          _SectionLabel(l10n.tr('sectionFinance')),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _SettingsNavTile(
                  icon: Icons.bar_chart_rounded,
                  iconColor: theme.colorScheme.primary,
                  title: l10n.tr('reports'),
                  onTap: () => context.push('/settings/reports'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.upload_file_rounded,
                  iconColor: WhatMashColors.incomeFor(theme.brightness),
                  title: l10n.tr('statementImportTitle'),
                  onTap: () => context.push('/statements'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.category_rounded,
                  iconColor: WhatMashColors.transferFor(theme.brightness),
                  title: l10n.tr('categories'),
                  onTap: () => context.push('/settings/categories'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.currency_exchange_rounded,
                  iconColor: WhatMashColors.debtFor(theme.brightness),
                  title: l10n.tr('exchangeRatesTitle'),
                  onTap: () => context.push('/exchange-rates'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          _SectionLabel(l10n.tr('sectionCommitments')),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _SettingsNavTile(
                  icon: Icons.trending_up_rounded,
                  iconColor: WhatMashColors.incomeFor(theme.brightness),
                  title: l10n.tr('incomeOverview'),
                  onTap: () => context.push('/income'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.trending_down_rounded,
                  iconColor: WhatMashColors.expenseFor(theme.brightness),
                  title: l10n.tr('expensesOverview'),
                  onTap: () => context.push('/expenses'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.subscriptions_rounded,
                  iconColor: WhatMashColors.transferFor(theme.brightness),
                  title: l10n.tr('subscriptions'),
                  onTap: () => context.push('/subscriptions'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          _SectionLabel(l10n.tr('sectionAutomation')),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _SettingsNavTile(
                  icon: Icons.notifications_active_outlined,
                  iconColor: WhatMashColors.debtFor(theme.brightness),
                  title: l10n.tr('notificationsSettings'),
                  onTap: () => context.push('/settings/notifications'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.sms_outlined,
                  iconColor: WhatMashColors.incomeFor(theme.brightness),
                  title: l10n.tr('bankMonitoring'),
                  trailing: pendingCount > 0
                      ? Container(
                          padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: WhatMashColors.expenseFor(theme.brightness),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '$pendingCount',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        )
                      : null,
                  onTap: () => context.push('/settings/monitoring'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          _SectionLabel(l10n.tr('sectionData')),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _SettingsNavTile(
                  icon: Icons.backup_outlined,
                  iconColor: theme.colorScheme.primary,
                  title: l10n.tr('backupAndRestore'),
                  onTap: () => context.push('/settings/backup'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.lock_outline_rounded,
                  iconColor: WhatMashColors.expenseFor(theme.brightness),
                  title: l10n.tr('securitySettings'),
                  onTap: () => context.push('/settings/security'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.system_update_rounded,
                  iconColor: WhatMashColors.debtFor(theme.brightness),
                  title: l10n.tr('developerUpdates'),
                  trailing: isLanDevChannel
                      ? Container(
                          padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: WhatMashColors.debtFor(theme.brightness),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            'DEV',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        )
                      : null,
                  onTap: () => context.push('/settings/developer-updates'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          _SectionLabel(l10n.tr('sectionSupport')),
          Card(
            clipBehavior: Clip.antiAlias,
            child: _SettingsNavTile(
              icon: Icons.lan_outlined,
              iconColor: theme.colorScheme.primary,
              title: l10n.tr('lanDiagnosticsTitle'),
              onTap: () => context.push('/settings/diagnostics'),
            ),
          ),
          const SizedBox(height: 18),

          _SectionLabel(l10n.tr('toolsAndPlanning')),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _SettingsNavTile(
                  icon: Icons.checklist_rounded,
                  iconColor: theme.colorScheme.primary,
                  title: l10n.tr('todoTitle'),
                  onTap: () => context.push('/todo'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.account_balance_wallet_outlined,
                  iconColor: WhatMashColors.debtFor(theme.brightness),
                  title: l10n.tr('budgetsTitle'),
                  onTap: () => context.push('/budgets'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.calendar_month_rounded,
                  iconColor: WhatMashColors.transferFor(theme.brightness),
                  title: l10n.tr('calendarTitle'),
                  onTap: () => context.push('/calendar'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.savings_outlined,
                  iconColor: WhatMashColors.incomeFor(theme.brightness),
                  title: l10n.tr('savingsTitle'),
                  onTap: () => context.push('/savings'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.lightbulb_outline_rounded,
                  iconColor: WhatMashColors.debtFor(theme.brightness),
                  title: l10n.tr('insightsTitle'),
                  onTap: () => context.push('/insights'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.receipt_long_outlined,
                  iconColor: theme.colorScheme.primary,
                  title: l10n.tr('receiptsTitle'),
                  onTap: () => context.push('/receipts'),
                ),
                const Divider(height: 1, indent: 58),
                _SettingsNavTile(
                  icon: Icons.summarize_outlined,
                  iconColor: WhatMashColors.transferFor(theme.brightness),
                  title: l10n.tr('monthlyReviewTitle'),
                  onTap: () => context.push('/monthly-review'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          _SectionLabel(l10n.tr('sectionPreferences')),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.language_rounded,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        l10n.tr('language'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<String>(
                      segments: [
                        ButtonSegment(
                          value: 'ar',
                          label: Text(l10n.tr('arabic')),
                        ),
                        ButtonSegment(
                          value: 'tr',
                          label: Text(l10n.tr('turkish')),
                        ),
                      ],
                      selected: {locale.languageCode},
                      onSelectionChanged: (sel) {
                        ref.read(localeProvider.notifier).setLocale(sel.first);
                      },
                    ),
                  ),
                  const Divider(height: 24),
                  Row(
                    children: [
                      Icon(
                        Icons.palette_outlined,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        l10n.tr('theme'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<ThemeMode>(
                      segments: [
                        ButtonSegment(
                          value: ThemeMode.system,
                          label: Text(l10n.tr('themeSystem')),
                        ),
                        ButtonSegment(
                          value: ThemeMode.light,
                          label: Text(l10n.tr('themeLight')),
                        ),
                        ButtonSegment(
                          value: ThemeMode.dark,
                          label: Text(l10n.tr('themeDark')),
                        ),
                      ],
                      selected: {themeMode},
                      onSelectionChanged: (sel) {
                        ref
                            .read(themeModeProvider.notifier)
                            .setThemeMode(sel.first);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),

          _SectionLabel(l10n.tr('homeWidgetTitle')),
          const _HomeWidgetCard(),
          const SizedBox(height: 18),

          _SectionLabel(l10n.tr('sectionAbout')),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.account_balance_wallet_rounded,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.tr('appName'),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '${l10n.tr('versionLabel')}: $versionText',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    l10n.tr('aboutOffline'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeWidgetCard extends ConsumerStatefulWidget {
  const _HomeWidgetCard();

  @override
  ConsumerState<_HomeWidgetCard> createState() => _HomeWidgetCardState();
}

class _HomeWidgetCardState extends ConsumerState<_HomeWidgetCard> {
  bool _isRefreshing = false;

  Future<void> _refreshWidget() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    final l10n = AppLocalizations.of(context);
    try {
      final filter = ref.read(dashboardFilterProvider);
      final locale = ref.read(localeProvider);
      final range = filter.resolveRange();
      final label = formatWidgetPeriodLabel(filter, locale.languageCode);
      await ref
          .read(widgetSyncServiceProvider)
          .syncSnapshot(
            start: range.start,
            end: range.end,
            periodLabel: label,
            localeCode: locale.languageCode,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('homeWidgetRefreshed'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.widgets_outlined,
                    color: theme.colorScheme.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.tr('homeWidgetTitle'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.tr('homeWidgetSubtitle'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              l10n.tr('homeWidgetInstructions'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: _isRefreshing ? null : _refreshWidget,
                icon: _isRefreshing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
                label: Text(l10n.tr('homeWidgetRefresh')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 0, 4, 8),
      child: Text(
        text,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _SettingsNavTile extends StatelessWidget {
  const _SettingsNavTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: iconColor.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: iconColor, size: 20),
      ),
      title: Text(
        title,
        style: theme.textTheme.bodyMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (trailing != null) ...[trailing!, const SizedBox(width: 6)],
          Icon(
            Icons.chevron_right_rounded,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ],
      ),
      onTap: onTap,
    );
  }
}
