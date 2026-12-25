import 'dart:async';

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

class _TodoListQuery {
  const _TodoListQuery({
    required this.filter,
    required this.sort,
    required this.categoryId,
    required this.searchQuery,
  });

  final TodoFilter filter;
  final TodoSort sort;
  final int? categoryId;
  final String searchQuery;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _TodoListQuery &&
          filter == other.filter &&
          sort == other.sort &&
          categoryId == other.categoryId &&
          searchQuery == other.searchQuery;

  @override
  int get hashCode => Object.hash(filter, sort, categoryId, searchQuery);
}

final _todoTasksStreamProvider = StreamProvider.autoDispose
    .family<List<TodoTaskWithCategory>, _TodoListQuery>((ref, query) {
      return ref
          .watch(todoRepoProvider)
          .watchTasks(
            filter: query.filter,
            sort: query.sort,
            categoryId: query.categoryId,
            searchQuery: query.searchQuery,
          );
    });

final _todoWeeklyStatsProvider =
    FutureProvider.autoDispose<TodoCompletionStats>((ref) {
      ref.watch(todoDashboardSummaryProvider);
      return ref.watch(todoRepoProvider).getCompletionStatistics();
    });

class TodoHomeScreen extends ConsumerStatefulWidget {
  const TodoHomeScreen({super.key});

  @override
  ConsumerState<TodoHomeScreen> createState() => _TodoHomeScreenState();
}

class _TodoHomeScreenState extends ConsumerState<TodoHomeScreen> {
  final _searchController = TextEditingController();
  Timer? _debounce;

  TodoFilter _filter = TodoFilter.all;
  TodoSort _sort = TodoSort.priority;
  int? _selectedCategoryId;
  String _searchQuery = '';

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), () {
      if (mounted && _searchQuery != value) {
        setState(() => _searchQuery = value);
      }
    });
  }

  Future<void> _toggleComplete(TodoTask task) async {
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
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final summaryAsync = ref.watch(todoDashboardSummaryProvider);
    final categoriesAsync = ref.watch(todoCategoriesProvider);
    final allCategories = categoriesAsync.valueOrNull ?? const <TodoCategory>[];
    final activeCategories = allCategories.where((c) => !c.isArchived).toList();

    final query = _TodoListQuery(
      filter: _filter,
      sort: _sort,
      categoryId: _selectedCategoryId,
      searchQuery: _searchQuery,
    );
    final tasksAsync = ref.watch(_todoTasksStreamProvider(query));

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('todoTitle')),
        actions: [
          IconButton(
            tooltip: l10n.tr('todoCategories'),
            icon: const Icon(Icons.category_outlined),
            onPressed: () => context.push('/todo/categories'),
          ),
          IconButton(
            tooltip: l10n.tr('todoNotificationSettings'),
            icon: const Icon(Icons.notifications_outlined),
            onPressed: () => context.push('/todo/settings'),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'todo_home_fab',
        onPressed: () => context.push('/todo/new'),
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('addTask')),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(todoDashboardSummaryProvider);
          ref.invalidate(todoCategoriesProvider);
          ref.invalidate(_todoWeeklyStatsProvider);
          ref.invalidate(_todoTasksStreamProvider(query));
        },
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
              sliver: SliverList.list(
                children: [
                  _TodoProgressCard(summary: summaryAsync.valueOrNull),
                  const SizedBox(height: 10),
                  _TodoWeeklyStatsCard(),
                  const SizedBox(height: 10),
                  _PrivacyHintStrip(text: l10n.tr('todoPrivacyNote')),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          onChanged: _onSearchChanged,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: l10n.tr('search'),
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              size: 20,
                            ),
                            suffixIcon: _searchController.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                    ),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _searchQuery = '');
                                    },
                                  )
                                : null,
                            isDense: true,
                            contentPadding:
                                const EdgeInsetsDirectional.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      PopupMenuButton<TodoSort>(
                        tooltip: l10n.tr('sortBy'),
                        initialValue: _sort,
                        onSelected: (value) => setState(() => _sort = value),
                        icon: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color:
                                theme.cardTheme.color ??
                                theme.colorScheme.surface,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: theme.colorScheme.outlineVariant
                                  .withValues(alpha: 0.7),
                            ),
                          ),
                          child: Icon(
                            Icons.sort_rounded,
                            size: 20,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        itemBuilder: (ctx) => [
                          PopupMenuItem(
                            value: TodoSort.priority,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.flag_outlined,
                                  size: 18,
                                  color: _sort == TodoSort.priority
                                      ? theme.colorScheme.primary
                                      : null,
                                ),
                                const SizedBox(width: 10),
                                Text(l10n.tr('sortPriority')),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: TodoSort.dueDate,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.calendar_today_outlined,
                                  size: 18,
                                  color: _sort == TodoSort.dueDate
                                      ? theme.colorScheme.primary
                                      : null,
                                ),
                                const SizedBox(width: 10),
                                Text(l10n.tr('sortDueDate')),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: TodoSort.createdAt,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.schedule_rounded,
                                  size: 18,
                                  color: _sort == TodoSort.createdAt
                                      ? theme.colorScheme.primary
                                      : null,
                                ),
                                const SizedBox(width: 10),
                                Text(l10n.tr('sortCreatedAt')),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final f in TodoFilter.values) ...[
                          if (f != TodoFilter.values.first)
                            const SizedBox(width: 8),
                          ChoiceChip(
                            label: Text(_filterLabel(f, l10n)),
                            selected: _filter == f,
                            onSelected: (_) => setState(() => _filter = f),
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (activeCategories.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          FilterChip(
                            label: Text(l10n.tr('all')),
                            selected: _selectedCategoryId == null,
                            onSelected: (_) =>
                                setState(() => _selectedCategoryId = null),
                            visualDensity: VisualDensity.compact,
                          ),
                          for (final cat in activeCategories) ...[
                            const SizedBox(width: 8),
                            FilterChip(
                              avatar: Icon(
                                iconFromName(cat.iconName),
                                size: 16,
                                color: _selectedCategoryId == cat.id
                                    ? theme.colorScheme.onSecondaryContainer
                                    : WhatMashColors.parseHex(cat.colorHex),
                              ),
                              label: Text(
                                _localizedTodoCategoryName(cat, l10n),
                              ),
                              selected: _selectedCategoryId == cat.id,
                              onSelected: (selected) {
                                setState(() {
                                  _selectedCategoryId = selected
                                      ? cat.id
                                      : null;
                                });
                              },
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                ],
              ),
            ),
            tasksAsync.when(
              loading: () => const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (err, _) => SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyStateView(
                  icon: Icons.error_outline_rounded,
                  title: l10n.tr('error'),
                  subtitle: '$err',
                ),
              ),
              data: (tasks) {
                if (tasks.isEmpty) {
                  return SliverFillRemaining(
                    hasScrollBody: false,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(bottom: 72),
                      child: EmptyStateView(
                        icon: Icons.checklist_rounded,
                        title: l10n.tr('todoEmptyTitle'),
                        subtitle: l10n.tr('todoEmptySubtitle'),
                        actionLabel: l10n.tr('addTask'),
                        onAction: () => context.push('/todo/new'),
                      ),
                    ),
                  );
                }

                return SliverPadding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 96),
                  sliver: SliverList.separated(
                    itemCount: tasks.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final item = tasks[index];
                      return _TodoTaskCard(
                        item: item,
                        onToggleComplete: () => _toggleComplete(item.task),
                        onTap: () => context.push('/todo/${item.task.id}'),
                      );
                    },
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  String _filterLabel(TodoFilter filter, AppLocalizations l10n) {
    return switch (filter) {
      TodoFilter.today => l10n.tr('filterToday'),
      TodoFilter.tomorrow => l10n.tr('filterTomorrow'),
      TodoFilter.thisWeek => l10n.tr('filterThisWeek'),
      TodoFilter.upcoming => l10n.tr('filterUpcoming'),
      TodoFilter.all => l10n.tr('filterAll'),
      TodoFilter.completed => l10n.tr('filterCompleted'),
    };
  }
}

class _TodoWeeklyStatsCard extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final statsAsync = ref.watch(_todoWeeklyStatsProvider);
    final stats = statsAsync.valueOrNull;
    final pct = stats != null ? (stats.completionRate * 100).round() : null;
    final df = intl.DateFormat('dd/MM');
    final dayFmt = intl.DateFormat.E(l10n.locale.languageCode);

    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsetsDirectional.symmetric(horizontal: 14),
        childrenPadding: const EdgeInsetsDirectional.fromSTEB(14, 0, 14, 14),
        leading: Icon(
          Icons.bar_chart_rounded,
          color: theme.colorScheme.primary,
          size: 20,
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                l10n.tr('weeklyStatsTitle'),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (pct != null)
              Container(
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 8,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: WhatMashColors.incomeFor(b).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$pct%',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: WhatMashColors.incomeFor(b),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
          ],
        ),
        children: [
          if (stats == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else ...[
            _SevenDayMiniChart(
              days: stats.last7Days,
              dayFmt: dayFmt,
              color: WhatMashColors.incomeFor(b),
            ),
            if (stats.recentCompleted.isNotEmpty) ...[
              const Divider(height: 20),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  l10n.tr('recentCompletedHistory'),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              for (final task in stats.recentCompleted.take(5))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Icon(
                        Icons.check_circle_rounded,
                        size: 15,
                        color: WhatMashColors.incomeFor(b),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          task.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (task.completedAt != null) ...[
                        const SizedBox(width: 8),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(
                            df.format(task.completedAt!),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

class _SevenDayMiniChart extends StatelessWidget {
  const _SevenDayMiniChart({
    required this.days,
    required this.dayFmt,
    required this.color,
  });

  final List<TodoDailyStat> days;
  final intl.DateFormat dayFmt;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var maxCount = 1;
    for (final d in days) {
      if (d.completedCount > maxCount) maxCount = d.completedCount;
      if (d.dueCount > maxCount) maxCount = d.dueCount;
    }

    return SizedBox(
      height: 82,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final d in days)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      '${d.completedCount}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: d.completedCount > 0
                            ? color
                            : theme.colorScheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 3),
                    Stack(
                      alignment: Alignment.bottomCenter,
                      children: [
                        Container(
                          width: 14,
                          height: 40,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                        if (d.dueCount > 0)
                          Container(
                            width: 14,
                            height: (40 * (d.dueCount / maxCount)).clamp(4, 40),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.22),
                              borderRadius: BorderRadius.circular(5),
                            ),
                          ),
                        if (d.completedCount > 0)
                          Container(
                            width: 14,
                            height: (40 * (d.completedCount / maxCount)).clamp(
                              6,
                              40,
                            ),
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(5),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      dayFmt.format(d.day),
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 10,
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

class _TodoProgressCard extends StatelessWidget {
  const _TodoProgressCard({required this.summary});

  final TodoDashboardSummary? summary;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;

    final dueToday = summary?.dueTodayCount ?? 0;
    final overdue = summary?.overdueCount ?? 0;
    final inProgress = summary?.inProgressCount ?? 0;
    final completed = summary?.completedCount ?? 0;
    final ratio = (summary?.completionRatio ?? 0.0).clamp(0.0, 1.0);
    final percent = (ratio * 100).round();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.tr('completionProgress'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  '$percent%',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 8,
                backgroundColor: theme.colorScheme.primary.withValues(
                  alpha: 0.14,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _StatPill(
                    label: l10n.tr('dueTodayLabel'),
                    value: '$dueToday',
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _StatPill(
                    label: l10n.tr('overdueLabel'),
                    value: '$overdue',
                    color: WhatMashColors.expenseFor(b),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _StatPill(
                    label: l10n.tr('inProgressLabel'),
                    value: '$inProgress',
                    color: WhatMashColors.transferFor(b),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _StatPill(
                    label: l10n.tr('completedLabel'),
                    value: '$completed',
                    color: WhatMashColors.incomeFor(b),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StatPill extends StatelessWidget {
  const _StatPill({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 6,
        vertical: 8,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: theme.textTheme.titleMedium?.copyWith(
              color: color,
              fontWeight: FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _PrivacyHintStrip extends StatelessWidget {
  const _PrivacyHintStrip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 12,
        vertical: 8,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.lock_outline_rounded,
            size: 16,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TodoTaskCard extends StatelessWidget {
  const _TodoTaskCard({
    required this.item,
    required this.onToggleComplete,
    required this.onTap,
  });

  final TodoTaskWithCategory item;
  final VoidCallback onToggleComplete;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final task = item.task;
    final category = item.category;
    final status = TodoStatus.fromValue(task.status);
    final priority = TodoPriority.fromValue(task.priority);
    final isCompleted = status == TodoStatus.completed;
    final isCancelled = status == TodoStatus.cancelled;

    final priorityColor = switch (priority) {
      TodoPriority.high => WhatMashColors.expenseFor(b),
      TodoPriority.medium => WhatMashColors.debtFor(b),
      TodoPriority.low => WhatMashColors.incomeFor(b),
    };
    final priorityLabel = switch (priority) {
      TodoPriority.high => l10n.tr('priorityHigh'),
      TodoPriority.medium => l10n.tr('priorityMedium'),
      TodoPriority.low => l10n.tr('priorityLow'),
    };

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

    final catName = category != null
        ? _localizedTodoCategoryName(category, l10n)
        : (task.customCategory != null && task.customCategory!.trim().isNotEmpty
              ? task.customCategory!.trim()
              : null);
    final catColor = category != null
        ? WhatMashColors.parseHex(category.colorHex)
        : theme.colorScheme.primary;
    final catIcon = category != null
        ? iconFromName(category.iconName)
        : Icons.label_outline_rounded;

    final df = intl.DateFormat('dd/MM/yyyy');

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(6, 10, 14, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                value: isCompleted,
                onChanged: (_) => onToggleComplete(),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
                activeColor: WhatMashColors.incomeFor(b),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            task.title,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              decoration: (isCompleted || isCancelled)
                                  ? TextDecoration.lineThrough
                                  : null,
                              color: (isCompleted || isCancelled)
                                  ? theme.colorScheme.onSurfaceVariant
                                  : null,
                            ),
                          ),
                        ),
                        if (task.reminderAt != null) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.notifications_active_outlined,
                            size: 16,
                            color: isCompleted || isCancelled
                                ? theme.colorScheme.onSurfaceVariant.withValues(
                                    alpha: 0.5,
                                  )
                                : theme.colorScheme.primary,
                          ),
                        ],
                      ],
                    ),
                    if (task.description != null &&
                        task.description!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        task.description!.trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (catName != null)
                          _BadgePill(
                            icon: catIcon,
                            label: catName,
                            color: catColor,
                          ),
                        _BadgePill(
                          icon: Icons.flag_rounded,
                          label: priorityLabel,
                          color: priorityColor,
                        ),
                        _BadgePill(label: statusLabel, color: statusColor),
                        if (task.dueDate != null)
                          _BadgePill(
                            icon: item.isOverdue
                                ? Icons.warning_amber_rounded
                                : Icons.calendar_today_outlined,
                            label: item.isOverdue
                                ? '${l10n.tr('overdueLabel')} · ${df.format(task.dueDate!)}'
                                : df.format(task.dueDate!),
                            color: item.isOverdue
                                ? WhatMashColors.expenseFor(b)
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BadgePill extends StatelessWidget {
  const _BadgePill({this.icon, required this.label, required this.color});

  final IconData? icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 8,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

String _localizedTodoCategoryName(
  TodoCategory category,
  AppLocalizations l10n,
) {
  if (category.customName != null && category.customName!.trim().isNotEmpty) {
    return category.customName!.trim();
  }
  return l10n.isTurkish ? category.nameTr : category.nameAr;
}
