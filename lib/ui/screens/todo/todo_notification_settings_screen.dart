import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/todo/todo_templates.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class TodoNotificationSettingsScreen extends ConsumerStatefulWidget {
  const TodoNotificationSettingsScreen({super.key});

  @override
  ConsumerState<TodoNotificationSettingsScreen> createState() =>
      _TodoNotificationSettingsScreenState();
}

class _TodoNotificationSettingsScreenState
    extends ConsumerState<TodoNotificationSettingsScreen> {
  bool _rescheduling = false;

  static const List<int> _leadTimeMinutes = [15, 30, 60, 120, 1440];

  String _formatLeadTime(int minutes, AppLocalizations l10n) {
    if (minutes >= 60 && minutes % 60 == 0) {
      return l10n.trParams('hoursBefore', {'h': '${minutes ~/ 60}'});
    }
    return l10n.trParams('minutesBefore', {'m': '$minutes'});
  }

  String _formatTime(int hour, int minute) {
    final h = hour.toString().padLeft(2, '0');
    final m = minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Future<void> _rescheduleAll() async {
    if (_rescheduling) return;
    setState(() => _rescheduling = true);
    final l10n = AppLocalizations.of(context);
    try {
      final isArabic = ref.read(localeProvider).languageCode == 'ar';
      await ref
          .read(notificationServiceProvider)
          .rescheduleAllRules(isArabic: isArabic);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('rescheduledDone'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) {
        setState(() => _rescheduling = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final settingsAsync = ref.watch(todoNotificationSettingsProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('todoNotificationSettings'))),
      body: settingsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => EmptyStateView(
          icon: Icons.error_outline_rounded,
          title: l10n.tr('error'),
          subtitle: '$err',
        ),
        data: (settings) {
          final repo = ref.read(todoRepoProvider);
          final customTemplates = TodoTemplateItem.decodeCustomList(
            settings.customTemplatesJson,
          );

          return ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 36),
            children: [
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      secondary: Icon(
                        Icons.notifications_active_outlined,
                        color: theme.colorScheme.primary,
                      ),
                      title: Text(
                        l10n.tr('todoRemindersEnabled'),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        l10n.tr('todoNoReminderForCompleted'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      value: settings.remindersEnabled,
                      onChanged: (value) async {
                        await repo.updateNotificationSettings(
                          remindersEnabled: value,
                        );
                        await _rescheduleAll();
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Upcoming reminders
              Card(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(bottom: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile(
                        secondary: Icon(
                          Icons.schedule_rounded,
                          color: theme.colorScheme.primary,
                        ),
                        title: Text(
                          l10n.tr('todoUpcomingEnabled'),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        value: settings.upcomingEnabled,
                        onChanged: settings.remindersEnabled
                            ? (value) => repo.updateNotificationSettings(
                                upcomingEnabled: value,
                              )
                            : null,
                      ),
                      if (settings.remindersEnabled &&
                          settings.upcomingEnabled) ...[
                        Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            16,
                            4,
                            16,
                            8,
                          ),
                          child: Text(
                            l10n.tr('todoUpcomingLeadTime'),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: 16,
                          ),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final minutes in _leadTimeMinutes)
                                ChoiceChip(
                                  label: Text(_formatLeadTime(minutes, l10n)),
                                  selected:
                                      settings.upcomingMinutesBefore == minutes,
                                  onSelected: (_) =>
                                      repo.updateNotificationSettings(
                                        upcomingMinutesBefore: minutes,
                                      ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // Overdue daily notification
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      secondary: Icon(
                        Icons.warning_amber_rounded,
                        color: WhatMashColors.expenseFor(theme.brightness),
                      ),
                      title: Text(
                        l10n.tr('todoOverdueEnabled'),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      value: settings.overdueEnabled,
                      onChanged: settings.remindersEnabled
                          ? (value) => repo.updateNotificationSettings(
                              overdueEnabled: value,
                            )
                          : null,
                    ),
                    if (settings.remindersEnabled &&
                        settings.overdueEnabled) ...[
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.access_time_rounded),
                        title: Text(l10n.tr('todoOverdueTime')),
                        trailing: Container(
                          padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _formatTime(
                              settings.overdueNotifyHour,
                              settings.overdueNotifyMinute,
                            ),
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: theme.colorScheme.onPrimaryContainer,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        onTap: () async {
                          final picked = await showTimePicker(
                            context: context,
                            initialTime: TimeOfDay(
                              hour: settings.overdueNotifyHour,
                              minute: settings.overdueNotifyMinute,
                            ),
                          );
                          if (picked != null) {
                            await repo.updateNotificationSettings(
                              overdueNotifyHour: picked.hour,
                              overdueNotifyMinute: picked.minute,
                            );
                          }
                        },
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // Reschedule button
              FilledButton.tonalIcon(
                onPressed: _rescheduling ? null : _rescheduleAll,
                icon: _rescheduling
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
                label: Text(l10n.tr('rescheduleAll')),
              ),
              const SizedBox(height: 22),

              // Custom reusable templates
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(4, 0, 4, 8),
                child: Text(
                  l10n.tr('customTemplates'),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (customTemplates.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Row(
                      children: [
                        Icon(
                          Icons.bookmark_border_rounded,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            l10n.tr('noCustomTemplates'),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (var i = 0; i < customTemplates.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            indent: 56,
                            color: theme.colorScheme.outlineVariant.withValues(
                              alpha: 0.45,
                            ),
                          ),
                        ListTile(
                          leading: Icon(
                            Icons.bookmark_rounded,
                            color: theme.colorScheme.primary,
                          ),
                          title: Text(
                            customTemplates[i].localizedTitle(l10n.isTurkish),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            customTemplates[i].defaultPriority == 'high'
                                ? l10n.tr('priorityHigh')
                                : (customTemplates[i].defaultPriority == 'low'
                                      ? l10n.tr('priorityLow')
                                      : l10n.tr('priorityMedium')),
                          ),
                          trailing: IconButton(
                            tooltip: l10n.tr('delete'),
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              color: WhatMashColors.expenseFor(
                                theme.brightness,
                              ),
                            ),
                            onPressed: () async {
                              final ok = await showConfirmDeleteDialog(context);
                              if (!ok) return;
                              await repo.removeCustomTemplate(
                                customTemplates[i].id,
                              );
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
