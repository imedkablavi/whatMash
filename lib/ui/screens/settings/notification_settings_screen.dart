import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';

class NotificationSettingsScreen extends ConsumerStatefulWidget {
  const NotificationSettingsScreen({super.key});

  @override
  ConsumerState<NotificationSettingsScreen> createState() =>
      _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState
    extends ConsumerState<NotificationSettingsScreen> {
  bool _permissionGranted = false;
  bool _checkingPermission = true;
  bool _busy = false;

  static const Set<int> _defaultMonthlyDays = {1, 15, 30};

  @override
  void initState() {
    super.initState();
    _checkPermission();
  }

  Future<void> _checkPermission() async {
    setState(() => _checkingPermission = true);
    try {
      final granted = await ref
          .read(nativeBridgeProvider)
          .isNotificationPermissionGranted();
      if (!mounted) return;
      setState(() => _permissionGranted = granted);
    } finally {
      if (mounted) setState(() => _checkingPermission = false);
    }
  }

  Future<void> _requestPermission() async {
    final granted = await ref
        .read(nativeBridgeProvider)
        .requestNotificationPermission();
    if (!mounted) return;
    setState(() => _permissionGranted = granted);
    if (granted) {
      await _reschedule(showToast: true);
    }
  }

  Future<void> _reschedule({bool showToast = false}) async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      await ref
          .read(notificationServiceProvider)
          .rescheduleAllRules(isArabic: l10n.isArabic);
      if (!mounted) return;
      if (showToast) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.tr('rescheduledDone'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendTest() async {
    final l10n = AppLocalizations.of(context);
    await ref
        .read(notificationServiceProvider)
        .showTestNotification(isArabic: l10n.isArabic);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.tr('testNotificationSent'))));
  }

  Future<void> _pickRuleTime(NotificationRule rule) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: rule.hour, minute: rule.minute),
    );
    if (picked == null || !mounted) return;
    await ref
        .read(notificationServiceProvider)
        .updateRule(id: rule.id, hour: picked.hour, minute: picked.minute);
    await _reschedule();
  }

  Future<void> _addCustomMonthlyDay() async {
    final l10n = AppLocalizations.of(context);
    final dayController = TextEditingController();
    TimeOfDay selectedTime = const TimeOfDay(hour: 10, minute: 0);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.tr('addCustomMonthlyDay')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: dayController,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: l10n.tr('dayOfMonth')),
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.access_time_rounded),
                title: Text(l10n.tr('time')),
                trailing: Text(
                  _formatTime(selectedTime.hour, selectedTime.minute),
                ),
                onTap: () async {
                  final picked = await showTimePicker(
                    context: ctx,
                    initialTime: selectedTime,
                  );
                  if (picked != null) {
                    setDialogState(() => selectedTime = picked);
                  }
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.tr('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.tr('add')),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) {
      dayController.dispose();
      return;
    }

    final day = int.tryParse(dayController.text.trim());
    dayController.dispose();
    if (day == null || day < 1 || day > 31) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('invalidNumber'))));
      return;
    }

    try {
      await ref
          .read(notificationServiceProvider)
          .addCustomMonthlyRule(day, selectedTime.hour, selectedTime.minute);
      await _reschedule();
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  String _formatTime(int hour, int minute) {
    return '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final rulesAsync = ref.watch(notificationRulesProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('notificationsSettings'))),
      body: ListView(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 36),
        children: [
          // Permission Status Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color:
                              (_permissionGranted
                                      ? WhatMashColors.incomeFor(brightness)
                                      : WhatMashColors.debtFor(brightness))
                                  .withValues(alpha: 0.14),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          _permissionGranted
                              ? Icons.notifications_active_rounded
                              : Icons.notifications_off_outlined,
                          color: _permissionGranted
                              ? WhatMashColors.incomeFor(brightness)
                              : WhatMashColors.debtFor(brightness),
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.tr('notificationPermission'),
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              _checkingPermission
                                  ? l10n.tr('loading')
                                  : (_permissionGranted
                                        ? l10n.tr('permissionGranted')
                                        : l10n.tr('permissionDenied')),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: _permissionGranted
                                    ? WhatMashColors.incomeFor(brightness)
                                    : WhatMashColors.debtFor(brightness),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!_permissionGranted)
                        FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 38),
                          ),
                          onPressed: _requestPermission,
                          child: Text(l10n.tr('requestPermission')),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _sendTest,
                          icon: const Icon(Icons.send_outlined, size: 18),
                          label: Text(
                            l10n.tr('sendTestNotification'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(48),
                          ),
                          onPressed: _busy
                              ? null
                              : () => _reschedule(showToast: true),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: Text(
                            l10n.tr('rescheduleAll'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          rulesAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (err, _) => Text('${l10n.tr('error')}: $err'),
            data: (rules) {
              final dailyRules = rules
                  .where((r) => r.ruleType == 'daily')
                  .toList();
              final monthlyRules = rules
                  .where((r) => r.ruleType == 'monthly')
                  .toList();
              final debtRules = rules
                  .where((r) => r.ruleType == 'debt_reminder')
                  .toList();

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Daily Reminder Card
                  if (dailyRules.isNotEmpty) ...[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                l10n.tr('dailyReminder'),
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: Text(l10n.tr('dailyReminderQuestion')),
                              value: dailyRules.first.isEnabled,
                              onChanged: (v) async {
                                await ref
                                    .read(notificationServiceProvider)
                                    .updateRule(
                                      id: dailyRules.first.id,
                                      isEnabled: v,
                                    );
                                await _reschedule();
                              },
                            ),
                            const Divider(height: 12),
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.access_time_rounded),
                              title: Text(l10n.tr('time')),
                              trailing: Directionality(
                                textDirection: TextDirection.ltr,
                                child: Text(
                                  _formatTime(
                                    dailyRules.first.hour,
                                    dailyRules.first.minute,
                                  ),
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                              ),
                              onTap: () => _pickRuleTime(dailyRules.first),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],

                  // Monthly Reminders Card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.tr('monthlyReminders'),
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: _addCustomMonthlyDay,
                                icon: const Icon(Icons.add_rounded, size: 18),
                                label: Text(l10n.tr('addCustomMonthlyDay')),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          ...monthlyRules.map((rule) {
                            final day = rule.dayOfMonth ?? 1;
                            final isCustom = !_defaultMonthlyDays.contains(day);
                            return Column(
                              children: [
                                const Divider(height: 1),
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(
                                    l10n.trParams('monthlyDay', {
                                      'day': '$day',
                                    }),
                                  ),
                                  subtitle: Directionality(
                                    textDirection: TextDirection.ltr,
                                    child: Text(
                                      _formatTime(rule.hour, rule.minute),
                                    ),
                                  ),
                                  onTap: () => _pickRuleTime(rule),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (isCustom)
                                        IconButton(
                                          icon: Icon(
                                            Icons.delete_outline_rounded,
                                            size: 20,
                                            color: WhatMashColors.expenseFor(
                                              brightness,
                                            ),
                                          ),
                                          onPressed: () async {
                                            await ref
                                                .read(
                                                  notificationServiceProvider,
                                                )
                                                .deleteRule(rule.id);
                                            await _reschedule();
                                          },
                                        ),
                                      Switch(
                                        value: rule.isEnabled,
                                        onChanged: (v) async {
                                          await ref
                                              .read(notificationServiceProvider)
                                              .updateRule(
                                                id: rule.id,
                                                isEnabled: v,
                                              );
                                          await _reschedule();
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            );
                          }),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Debt Reminders Card
                  if (debtRules.isNotEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                l10n.tr('debtReminders'),
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: Text(
                                l10n.trParams('daysBeforeDue', {
                                  'days':
                                      '${debtRules.first.daysBeforeDue ?? 2}',
                                }),
                              ),
                              value: debtRules.first.isEnabled,
                              onChanged: (v) async {
                                await ref
                                    .read(notificationServiceProvider)
                                    .updateRule(
                                      id: debtRules.first.id,
                                      isEnabled: v,
                                    );
                                await _reschedule();
                              },
                            ),
                            const Divider(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: DropdownButtonFormField<int>(
                                    initialValue:
                                        (debtRules.first.daysBeforeDue ?? 2)
                                            .clamp(0, 14),
                                    decoration: InputDecoration(
                                      labelText: l10n.isTurkish
                                          ? 'Vadeden önce (gün)'
                                          : 'أيام قبل الاستحقاق',
                                    ),
                                    items: const [0, 1, 2, 3, 5, 7, 14]
                                        .map(
                                          (d) => DropdownMenuItem(
                                            value: d,
                                            child: Text(
                                              l10n.trParams('daysBeforeDue', {
                                                'days': '$d',
                                              }),
                                            ),
                                          ),
                                        )
                                        .toList(),
                                    onChanged: (val) async {
                                      if (val == null) return;
                                      await ref
                                          .read(notificationServiceProvider)
                                          .updateRule(
                                            id: debtRules.first.id,
                                            daysBeforeDue: val,
                                          );
                                      await _reschedule();
                                    },
                                  ),
                                ),
                                const SizedBox(width: 10),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 52),
                                  ),
                                  onPressed: () =>
                                      _pickRuleTime(debtRules.first),
                                  icon: const Icon(
                                    Icons.access_time_rounded,
                                    size: 18,
                                  ),
                                  label: Directionality(
                                    textDirection: TextDirection.ltr,
                                    child: Text(
                                      _formatTime(
                                        debtRules.first.hour,
                                        debtRules.first.minute,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
