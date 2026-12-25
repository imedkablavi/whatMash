import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/todo_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

final _todoDetailTaskProvider = StreamProvider.autoDispose
    .family<TodoTask?, int>((ref, taskId) {
      return ref.watch(todoRepoProvider).watchTaskById(taskId);
    });

class TodoDetailScreen extends ConsumerWidget {
  const TodoDetailScreen({super.key, required this.taskId});

  final int taskId;

  Future<void> _toggleComplete(
    BuildContext context,
    WidgetRef ref,
    TodoTask task,
  ) async {
    final repo = ref.read(todoRepoProvider);
    final notifications = ref.read(notificationServiceProvider);
    final isArabic = ref.read(localeProvider).languageCode == 'ar';
    final status = TodoStatus.fromValue(task.status);

    try {
      if (status == TodoStatus.completed) {
        await repo.reopenTask(task.id);
        final updated = await repo.getTaskById(task.id);
        if (updated != null) {
          await notifications.scheduleTaskReminders(
            updated,
            isArabic: isArabic,
          );
        }
      } else {
        await repo.completeTask(task.id);
        await notifications.cancelTaskReminders(task.id);
      }
    } catch (e) {
      if (!context.mounted) return;
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _markInProgress(
    BuildContext context,
    WidgetRef ref,
    TodoTask task,
  ) async {
    final repo = ref.read(todoRepoProvider);
    final notifications = ref.read(notificationServiceProvider);
    final isArabic = ref.read(localeProvider).languageCode == 'ar';

    try {
      await repo.setTaskStatus(task.id, TodoStatus.inProgress);
      final updated = await repo.getTaskById(task.id);
      if (updated != null) {
        await notifications.scheduleTaskReminders(updated, isArabic: isArabic);
      }
    } catch (e) {
      if (!context.mounted) return;
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _cancelTask(
    BuildContext context,
    WidgetRef ref,
    TodoTask task,
  ) async {
    final repo = ref.read(todoRepoProvider);
    final notifications = ref.read(notificationServiceProvider);
    try {
      await repo.setTaskStatus(task.id, TodoStatus.cancelled);
      await notifications.cancelTaskReminders(task.id);
    } catch (e) {
      if (!context.mounted) return;
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _postponeTo(
    BuildContext context,
    WidgetRef ref,
    TodoTask task,
    DateTime newDueDate,
  ) async {
    final repo = ref.read(todoRepoProvider);
    final notifications = ref.read(notificationServiceProvider);
    final isArabic = ref.read(localeProvider).languageCode == 'ar';

    DateTime? newReminderAt;
    if (task.reminderAt != null) {
      final oldRem = task.reminderAt!;
      newReminderAt = DateTime(
        newDueDate.year,
        newDueDate.month,
        newDueDate.day,
        oldRem.hour,
        oldRem.minute,
      );
    }

    try {
      await repo.postponeTask(
        task.id,
        newDueDate,
        newReminderAt: newReminderAt,
      );
      final updated = await repo.getTaskById(task.id);
      if (updated != null) {
        await notifications.scheduleTaskReminders(updated, isArabic: isArabic);
      }
    } catch (e) {
      if (!context.mounted) return;
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _showPostponeSheet(
    BuildContext context,
    WidgetRef ref,
    TodoTask task,
  ) async {
    final l10n = AppLocalizations.of(context);
    final now = DateTime.now();
    final baseDay = TodoRepository.startOfToday(
      task.dueDate != null && task.dueDate!.isAfter(now) ? task.dueDate! : now,
    );
    final plusOneDay = baseDay.add(const Duration(days: 1));
    final plusOneWeek = baseDay.add(const Duration(days: 7));
    final df = intl.DateFormat('dd/MM/yyyy');

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(bottom: 8),
                child: Text(
                  l10n.tr('postponeTask'),
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.today_rounded),
                title: Text(l10n.tr('postponeTomorrow')),
                subtitle: Text(df.format(plusOneDay)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _postponeTo(context, ref, task, plusOneDay);
                },
              ),
              ListTile(
                leading: const Icon(Icons.date_range_rounded),
                title: Text(l10n.tr('postponeNextWeek')),
                subtitle: Text(df.format(plusOneWeek)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _postponeTo(context, ref, task, plusOneWeek);
                },
              ),
              ListTile(
                leading: const Icon(Icons.calendar_month_rounded),
                title: Text(l10n.tr('postponeCustomDate')),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: plusOneDay,
                    firstDate: DateTime(now.year - 1),
                    lastDate: DateTime(now.year + 10),
                  );
                  if (picked != null && context.mounted) {
                    await _postponeTo(
                      context,
                      ref,
                      task,
                      DateTime(picked.year, picked.month, picked.day),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _deleteTask(
    BuildContext context,
    WidgetRef ref,
    TodoTask task,
  ) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(context);
    if (!confirmed || !context.mounted) return;

    try {
      await ref.read(notificationServiceProvider).cancelTaskReminders(task.id);
      await ref.read(todoRepoProvider).deleteTask(task.id);
      if (!context.mounted) return;
      if (context.canPop()) {
        context.pop();
      } else {
        context.go('/todo');
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final taskAsync = ref.watch(_todoDetailTaskProvider(taskId));
    final categories =
        ref.watch(todoCategoriesProvider).valueOrNull ?? const <TodoCategory>[];

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('taskDetails')),
        actions: [
          if (taskAsync.valueOrNull != null) ...[
            IconButton(
              tooltip: l10n.tr('edit'),
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => context.push('/todo/$taskId/edit'),
            ),
            IconButton(
              tooltip: l10n.tr('delete'),
              icon: Icon(
                Icons.delete_outline_rounded,
                color: WhatMashColors.expenseFor(b),
              ),
              onPressed: () =>
                  _deleteTask(context, ref, taskAsync.valueOrNull!),
            ),
          ],
        ],
      ),
      body: taskAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => EmptyStateView(
          icon: Icons.error_outline_rounded,
          title: l10n.tr('error'),
          subtitle: '$err',
        ),
        data: (task) {
          if (task == null) {
            return EmptyStateView(
              icon: Icons.task_outlined,
              title: l10n.tr('taskNotFound'),
              actionLabel: l10n.tr('todoTitle'),
              onAction: () => context.go('/todo'),
            );
          }

          final category = categories
              .where((c) => c.id == task.categoryId)
              .firstOrNull;
          final status = TodoStatus.fromValue(task.status);
          final priority = TodoPriority.fromValue(task.priority);
          final isOverdue = TodoRepository.isTaskOverdue(task);
          final isCompleted = status == TodoStatus.completed;
          final isCancelled = status == TodoStatus.cancelled;

          final (statusColor, statusLabel) = switch (status) {
            TodoStatus.pending => (
              theme.colorScheme.onSurfaceVariant,
              l10n.tr('todoStatusPending'),
            ),
            TodoStatus.inProgress => (
              WhatMashColors.transferFor(b),
              l10n.tr('todoStatusInProgress'),
            ),
            TodoStatus.completed => (
              WhatMashColors.incomeFor(b),
              l10n.tr('todoStatusCompleted'),
            ),
            TodoStatus.postponed => (
              WhatMashColors.debtFor(b),
              l10n.tr('todoStatusPostponed'),
            ),
            TodoStatus.cancelled => (
              WhatMashColors.expenseFor(b),
              l10n.tr('todoStatusCancelled'),
            ),
          };

          final (priorityColor, priorityLabel) = switch (priority) {
            TodoPriority.high => (
              WhatMashColors.expenseFor(b),
              l10n.tr('priorityHigh'),
            ),
            TodoPriority.medium => (
              WhatMashColors.debtFor(b),
              l10n.tr('priorityMedium'),
            ),
            TodoPriority.low => (
              WhatMashColors.incomeFor(b),
              l10n.tr('priorityLow'),
            ),
          };

          final catLabel = category != null
              ? (category.customName != null &&
                        category.customName!.trim().isNotEmpty
                    ? category.customName!.trim()
                    : (l10n.isTurkish ? category.nameTr : category.nameAr))
              : (task.customCategory != null &&
                        task.customCategory!.trim().isNotEmpty
                    ? task.customCategory!.trim()
                    : null);
          final catColor = category != null
              ? WhatMashColors.parseHex(category.colorHex)
              : theme.colorScheme.primary;
          final catIcon = category != null
              ? iconFromName(category.iconName)
              : Icons.label_outline_rounded;

          final df = intl.DateFormat('dd/MM/yyyy');
          final dtf = intl.DateFormat('dd/MM/yyyy HH:mm');

          return ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 36),
            children: [
              // Hero Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _DetailPill(label: statusLabel, color: statusColor),
                          _DetailPill(
                            icon: Icons.flag_rounded,
                            label: priorityLabel,
                            color: priorityColor,
                          ),
                          if (catLabel != null)
                            _DetailPill(
                              icon: catIcon,
                              label: catLabel,
                              color: catColor,
                            ),
                          if (isOverdue)
                            _DetailPill(
                              icon: Icons.warning_amber_rounded,
                              label: l10n.tr('overdueLabel'),
                              color: WhatMashColors.expenseFor(b),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Text(
                        task.title,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          decoration: (isCompleted || isCancelled)
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                      ),
                      if (task.description != null &&
                          task.description!.trim().isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          task.description!.trim(),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // Primary Action Button
              FilledButton.icon(
                onPressed: () => _toggleComplete(context, ref, task),
                style: FilledButton.styleFrom(
                  backgroundColor: isCompleted
                      ? theme.colorScheme.primary
                      : WhatMashColors.incomeFor(b),
                ),
                icon: Icon(
                  isCompleted
                      ? Icons.replay_rounded
                      : Icons.check_circle_outline_rounded,
                ),
                label: Text(
                  isCompleted ? l10n.tr('reopenTask') : l10n.tr('markComplete'),
                ),
              ),
              const SizedBox(height: 10),

              // Secondary Quick Actions
              Row(
                children: [
                  if (!isCompleted &&
                      status != TodoStatus.inProgress &&
                      !isCancelled)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _markInProgress(context, ref, task),
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: Text(
                          l10n.tr('startProgress'),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  if (!isCompleted &&
                      status != TodoStatus.inProgress &&
                      !isCancelled)
                    const SizedBox(width: 8),
                  if (!isCompleted && !isCancelled)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _showPostponeSheet(context, ref, task),
                        icon: const Icon(Icons.schedule_rounded, size: 18),
                        label: Text(
                          l10n.tr('postponeTask'),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                ],
              ),
              if (!isCompleted && !isCancelled) ...[
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: () => _cancelTask(context, ref, task),
                  style: TextButton.styleFrom(
                    foregroundColor: WhatMashColors.expenseFor(b),
                  ),
                  icon: const Icon(Icons.cancel_outlined, size: 18),
                  label: Text(l10n.tr('cancelTask')),
                ),
              ],
              const SizedBox(height: 14),

              // Schedule & Metadata Card
              Card(
                child: Column(
                  children: [
                    _InfoRow(
                      icon: Icons.calendar_today_outlined,
                      label: l10n.tr('dueDate'),
                      value: task.dueDate != null
                          ? df.format(task.dueDate!)
                          : l10n.tr('noDueDate'),
                      valueColor: isOverdue
                          ? WhatMashColors.expenseFor(b)
                          : null,
                    ),
                    const Divider(height: 1, indent: 52),
                    _InfoRow(
                      icon: Icons.notifications_active_outlined,
                      label: l10n.tr('reminderTime'),
                      value: task.reminderAt != null
                          ? dtf.format(task.reminderAt!)
                          : l10n.tr('none'),
                    ),
                    const Divider(height: 1, indent: 52),
                    _InfoRow(
                      icon: Icons.add_circle_outline_rounded,
                      label: l10n.tr('createdDate'),
                      value: dtf.format(task.createdAt),
                    ),
                    const Divider(height: 1, indent: 52),
                    _InfoRow(
                      icon: Icons.update_rounded,
                      label: l10n.tr('sortCreatedAt'),
                      value: dtf.format(task.updatedAt),
                    ),
                    if (task.completedAt != null) ...[
                      const Divider(height: 1, indent: 52),
                      _InfoRow(
                        icon: Icons.task_alt_rounded,
                        label: l10n.tr('completedLabel'),
                        value: dtf.format(task.completedAt!),
                        valueColor: WhatMashColors.incomeFor(b),
                      ),
                    ],
                  ],
                ),
              ),

              if (task.notes != null && task.notes!.trim().isNotEmpty) ...[
                const SizedBox(height: 14),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.notes_rounded,
                              size: 18,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.tr('notes'),
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          task.notes!.trim(),
                          style: theme.textTheme.bodyMedium,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _DetailPill extends StatelessWidget {
  const _DetailPill({this.icon, required this.label, required this.color});

  final IconData? icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 10,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.valueColor,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      dense: true,
      leading: Icon(icon, size: 20, color: theme.colorScheme.primary),
      title: Text(
        label,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
      trailing: Text(
        value,
        style: theme.textTheme.bodySmall?.copyWith(
          fontWeight: FontWeight.w700,
          color: valueColor,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}
