import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../../services/calendar_service.dart';
import '../../widgets/common_widgets.dart';

class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key});

  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends ConsumerState<CalendarScreen> {
  late DateTime _visibleMonth;
  late DateTime _selectedDay;
  final Set<CalendarItemCategory> _activeCategories = {
    CalendarItemCategory.confirmed,
    CalendarItemCategory.expected,
    CalendarItemCategory.personal,
  };

  bool _isLoading = true;
  Object? _error;
  List<CalendarEntry> _monthEntries = const [];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _visibleMonth = DateTime(now.year, now.month, 1);
    _selectedDay = DateTime(now.year, now.month, now.day);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadEntries());
  }

  Future<void> _loadEntries() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final start = DateTime(_visibleMonth.year, _visibleMonth.month, 1);
      final end = DateTime(_visibleMonth.year, _visibleMonth.month + 1, 0);
      final entries = _activeCategories.isEmpty
          ? const <CalendarEntry>[]
          : await ref
                .read(calendarServiceProvider)
                .getEntriesForRange(start, end, categories: _activeCategories);
      if (!mounted) return;
      setState(() {
        _monthEntries = entries;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _isLoading = false;
      });
    }
  }

  void _shiftMonth(int delta) {
    final next = DateTime(_visibleMonth.year, _visibleMonth.month + delta, 1);
    setState(() {
      _visibleMonth = next;
      if (_selectedDay.year != next.year || _selectedDay.month != next.month) {
        _selectedDay = next;
      }
    });
    _loadEntries();
  }

  void _jumpToToday() {
    final now = DateTime.now();
    setState(() {
      _visibleMonth = DateTime(now.year, now.month, 1);
      _selectedDay = DateTime(now.year, now.month, now.day);
    });
    _loadEntries();
  }

  Future<void> _openEventForm({CalendarEvent? existing}) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _CalendarEventFormSheet(
        existing: existing,
        initialDate: _selectedDay,
      ),
    );
    if (saved == true && mounted) {
      _loadEntries();
    }
  }

  Future<void> _editEventById(int eventId) async {
    final l10n = AppLocalizations.of(context);
    try {
      final event = await ref
          .read(calendarServiceProvider)
          .getEventById(eventId);
      if (!mounted || event == null) return;
      await _openEventForm(existing: event);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _toggleEventCompleted(CalendarEntry entry) async {
    final l10n = AppLocalizations.of(context);
    final isAr = l10n.isArabic;
    try {
      final calService = ref.read(calendarServiceProvider);
      final notifService = ref.read(notificationServiceProvider);
      final nextStatus = entry.status == 'completed' ? 'active' : 'completed';
      await calService.updateEventStatus(entry.sourceId, nextStatus);
      final updated = await calService.getEventById(entry.sourceId);
      if (nextStatus == 'completed') {
        await notifService.cancelCalendarEventReminder(entry.sourceId);
      } else if (updated != null) {
        await notifService.scheduleCalendarEventReminder(
          updated,
          isArabic: isAr,
        );
      }
      if (!mounted) return;
      if (nextStatus == 'completed') {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.tr('eventCompleted'))));
      }
      await _loadEntries();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _deleteEvent(CalendarEntry entry) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(
      context,
      message: '${entry.title}\n${l10n.tr('confirmDeleteMessage')}',
    );
    if (!confirmed || !mounted) return;
    try {
      await ref.read(calendarServiceProvider).deleteEvent(entry.sourceId);
      await ref
          .read(notificationServiceProvider)
          .cancelCalendarEventReminder(entry.sourceId);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
      await _loadEntries();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Color _categoryColor(CalendarItemCategory cat, Brightness brightness) {
    return switch (cat) {
      CalendarItemCategory.confirmed => WhatMashColors.incomeFor(brightness),
      CalendarItemCategory.expected => WhatMashColors.debtFor(brightness),
      CalendarItemCategory.personal => WhatMashColors.transferFor(brightness),
    };
  }

  String _categoryLabel(CalendarItemCategory cat, AppLocalizations l10n) {
    return switch (cat) {
      CalendarItemCategory.confirmed => l10n.tr('calCategoryConfirmed'),
      CalendarItemCategory.expected => l10n.tr('calCategoryExpected'),
      CalendarItemCategory.personal => l10n.tr('calCategoryPersonal'),
    };
  }

  String _monthLabel(DateTime month, AppLocalizations l10n) {
    const arMonths = [
      'يناير',
      'فبراير',
      'مارس',
      'أبريل',
      'مايو',
      'يونيو',
      'يوليو',
      'أغسطس',
      'سبتمبر',
      'أكتوبر',
      'نوفمبر',
      'ديسمبر',
    ];
    const trMonths = [
      'Ocak',
      'Şubat',
      'Mart',
      'Nisan',
      'Mayıs',
      'Haziran',
      'Temmuz',
      'Ağustos',
      'Eylül',
      'Ekim',
      'Kasım',
      'Aralık',
    ];
    final names = l10n.isTurkish ? trMonths : arMonths;
    return '${names[month.month - 1]} ${month.year}';
  }

  String _dayKey(DateTime dt) => '${dt.year}-${dt.month}-${dt.day}';

  String _formatDateLabel(DateTime dt) {
    final y = dt.year.toString();
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;

    ref.listen(calendarEventsProvider, (_, _) => _loadEntries());
    ref.listen(activityFeedProvider, (_, _) => _loadEntries());

    final entriesByDay = <String, List<CalendarEntry>>{};
    for (final entry in _monthEntries) {
      entriesByDay.putIfAbsent(_dayKey(entry.dateTime), () => []).add(entry);
    }
    final selectedEntries =
        entriesByDay[_dayKey(_selectedDay)] ?? const <CalendarEntry>[];

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('calendarTitle')),
        actions: [
          IconButton(
            tooltip: l10n.tr('filterToday'),
            icon: const Icon(Icons.today_rounded),
            onPressed: _jumpToToday,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'fab_calendar_add',
        onPressed: () => _openEventForm(),
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('addCalendarEvent')),
      ),
      body: RefreshIndicator(
        onRefresh: _loadEntries,
        child: ListView(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 96),
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(
                  alpha: 0.4,
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: theme.colorScheme.primary.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.visibility_outlined,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n.tr('calReadOnlyHint'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: CalendarItemCategory.values.map((cat) {
                  final color = _categoryColor(cat, brightness);
                  final selected = _activeCategories.contains(cat);
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: FilterChip(
                      selected: selected,
                      avatar: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      label: Text(_categoryLabel(cat, l10n)),
                      onSelected: (value) {
                        setState(() {
                          if (value) {
                            _activeCategories.add(cat);
                          } else {
                            _activeCategories.remove(cat);
                          }
                        });
                        _loadEntries();
                      },
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.chevron_left_rounded),
                          onPressed: () => _shiftMonth(-1),
                        ),
                        Expanded(
                          child: Text(
                            _monthLabel(_visibleMonth, l10n),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.chevron_right_rounded),
                          onPressed: () => _shiftMonth(1),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _MonthCalendarGrid(
                      visibleMonth: _visibleMonth,
                      selectedDay: _selectedDay,
                      entriesByDay: entriesByDay,
                      categoryColorBuilder: (cat) =>
                          _categoryColor(cat, brightness),
                      onDaySelected: (day) {
                        setState(() => _selectedDay = day);
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            SectionHeader(
              title: _formatDateLabel(_selectedDay),
              actionLabel: l10n.tr('addCalendarEvent'),
              onAction: () => _openEventForm(),
            ),
            const SizedBox(height: 8),
            if (_isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('${l10n.tr('error')}: $_error'),
                ),
              )
            else if (selectedEntries.isEmpty)
              EmptyStateView(
                icon: Icons.event_available_outlined,
                title: l10n.tr('calEmptyDay'),
              )
            else
              ...selectedEntries.map(
                (entry) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _AgendaEntryCard(
                    entry: entry,
                    categoryLabel: _categoryLabel(entry.category, l10n),
                    categoryColor: _categoryColor(entry.category, brightness),
                    onTap: () {
                      if (entry.source == CalendarItemSource.calendarEvent) {
                        _editEventById(entry.sourceId);
                      } else if (entry.routePath != null &&
                          entry.routePath!.isNotEmpty) {
                        context.push(entry.routePath!);
                      }
                    },
                    onToggleComplete:
                        entry.source == CalendarItemSource.calendarEvent
                        ? () => _toggleEventCompleted(entry)
                        : null,
                    onEdit: entry.source == CalendarItemSource.calendarEvent
                        ? () => _editEventById(entry.sourceId)
                        : null,
                    onDelete: entry.source == CalendarItemSource.calendarEvent
                        ? () => _deleteEvent(entry)
                        : null,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _MonthCalendarGrid extends StatelessWidget {
  const _MonthCalendarGrid({
    required this.visibleMonth,
    required this.selectedDay,
    required this.entriesByDay,
    required this.categoryColorBuilder,
    required this.onDaySelected,
  });

  final DateTime visibleMonth;
  final DateTime selectedDay;
  final Map<String, List<CalendarEntry>> entriesByDay;
  final Color Function(CalendarItemCategory) categoryColorBuilder;
  final ValueChanged<DateTime> onDaySelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final now = DateTime.now();

    const arWeekdays = ['ن', 'ث', 'ر', 'خ', 'ج', 'س', 'ح'];
    const trWeekdays = ['Pt', 'Sa', 'Ça', 'Pe', 'Cu', 'Ct', 'Pz'];
    final weekdays = l10n.isTurkish ? trWeekdays : arWeekdays;

    final firstOfMonth = DateTime(visibleMonth.year, visibleMonth.month, 1);
    final daysInMonth = DateTime(
      visibleMonth.year,
      visibleMonth.month + 1,
      0,
    ).day;
    final leadingBlanks = firstOfMonth.weekday - 1; // Monday = 0
    final totalCells = ((leadingBlanks + daysInMonth + 6) ~/ 7) * 7;

    return Column(
      children: [
        Row(
          children: weekdays
              .map(
                (label) => Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 4),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            childAspectRatio: 1.0,
            mainAxisSpacing: 4,
            crossAxisSpacing: 4,
          ),
          itemCount: totalCells,
          itemBuilder: (context, index) {
            final dayNum = index - leadingBlanks + 1;
            if (dayNum < 1 || dayNum > daysInMonth) {
              return const SizedBox.shrink();
            }

            final dayDate = DateTime(
              visibleMonth.year,
              visibleMonth.month,
              dayNum,
            );
            final isSelected =
                dayDate.year == selectedDay.year &&
                dayDate.month == selectedDay.month &&
                dayDate.day == selectedDay.day;
            final isToday =
                dayDate.year == now.year &&
                dayDate.month == now.month &&
                dayDate.day == now.day;

            final key = '${dayDate.year}-${dayDate.month}-${dayDate.day}';
            final dayEntries = entriesByDay[key] ?? const <CalendarEntry>[];
            final categoriesPresent = <CalendarItemCategory>{
              for (final e in dayEntries) e.category,
            };

            return InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => onDaySelected(dayDate),
              child: Container(
                decoration: BoxDecoration(
                  color: isSelected
                      ? theme.colorScheme.primary
                      : isToday
                      ? theme.colorScheme.primaryContainer.withValues(
                          alpha: 0.45,
                        )
                      : null,
                  borderRadius: BorderRadius.circular(12),
                  border: isToday && !isSelected
                      ? Border.all(color: theme.colorScheme.primary, width: 1.3)
                      : null,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '$dayNum',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: isSelected || isToday
                            ? FontWeight.w800
                            : FontWeight.w500,
                        color: isSelected
                            ? theme.colorScheme.onPrimary
                            : theme.colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    if (categoriesPresent.isNotEmpty)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: CalendarItemCategory.values
                            .where(categoriesPresent.contains)
                            .map(
                              (cat) => Container(
                                width: 5,
                                height: 5,
                                margin: const EdgeInsets.symmetric(
                                  horizontal: 1.2,
                                ),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? theme.colorScheme.onPrimary
                                      : categoryColorBuilder(cat),
                                  shape: BoxShape.circle,
                                ),
                              ),
                            )
                            .toList(),
                      )
                    else
                      const SizedBox(height: 5),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _AgendaEntryCard extends StatelessWidget {
  const _AgendaEntryCard({
    required this.entry,
    required this.categoryLabel,
    required this.categoryColor,
    required this.onTap,
    this.onToggleComplete,
    this.onEdit,
    this.onDelete,
  });

  final CalendarEntry entry;
  final String categoryLabel;
  final Color categoryColor;
  final VoidCallback onTap;
  final VoidCallback? onToggleComplete;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  String _formatTime(DateTime dt, AppLocalizations l10n) {
    if (entry.isAllDay) return l10n.tr('allDay');
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final isCompleted = entry.status == 'completed';

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 4,
                height: 46,
                decoration: BoxDecoration(
                  color: categoryColor,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            entry.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              decoration: isCompleted
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                        ),
                        if (entry.amountMinor != null &&
                            entry.currency != null) ...[
                          const SizedBox(width: 8),
                          MoneyText(
                            amountMinor: entry.amountMinor!,
                            currency: entry.currency!,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: categoryColor,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (entry.subtitle != null &&
                        entry.subtitle!.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        entry.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _MiniBadge(label: categoryLabel, color: categoryColor),
                        _MiniBadge(
                          label: _formatTime(entry.dateTime, l10n),
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        if (entry.isOverdue)
                          _MiniBadge(
                            label: l10n.tr('overdueLabel'),
                            color: WhatMashColors.expenseFor(brightness),
                          ),
                        if (isCompleted)
                          _MiniBadge(
                            label: l10n.tr('completedLabel'),
                            color: WhatMashColors.incomeFor(brightness),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (onEdit != null ||
                  onToggleComplete != null ||
                  onDelete != null)
                PopupMenuButton<String>(
                  onSelected: (action) {
                    switch (action) {
                      case 'complete':
                        onToggleComplete?.call();
                      case 'edit':
                        onEdit?.call();
                      case 'delete':
                        onDelete?.call();
                    }
                  },
                  itemBuilder: (_) => [
                    if (onToggleComplete != null)
                      PopupMenuItem(
                        value: 'complete',
                        child: Row(
                          children: [
                            Icon(
                              isCompleted
                                  ? Icons.replay_rounded
                                  : Icons.check_circle_outline_rounded,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.tr(
                                isCompleted ? 'reopenTask' : 'markComplete',
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (onEdit != null)
                      PopupMenuItem(
                        value: 'edit',
                        child: Row(
                          children: [
                            const Icon(Icons.edit_outlined, size: 18),
                            const SizedBox(width: 8),
                            Text(l10n.tr('edit')),
                          ],
                        ),
                      ),
                    if (onDelete != null)
                      PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                              color: WhatMashColors.expenseFor(brightness),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.tr('delete'),
                              style: TextStyle(
                                color: WhatMashColors.expenseFor(brightness),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniBadge extends StatelessWidget {
  const _MiniBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 10.5,
        ),
      ),
    );
  }
}

class _CalendarEventFormSheet extends ConsumerStatefulWidget {
  const _CalendarEventFormSheet({this.existing, required this.initialDate});

  final CalendarEvent? existing;
  final DateTime initialDate;

  @override
  ConsumerState<_CalendarEventFormSheet> createState() =>
      _CalendarEventFormSheetState();
}

class _CalendarEventFormSheetState
    extends ConsumerState<_CalendarEventFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _titleController;
  late final TextEditingController _notesController;

  late String _eventType;
  late DateTime _selectedDate;
  late TimeOfDay _selectedTime;
  late bool _isAllDay;
  late String _recurrence;
  int? _reminderMinutes;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _titleController = TextEditingController(text: e?.title ?? '');
    _notesController = TextEditingController(text: e?.notes ?? '');
    _eventType = e?.eventType ?? 'personal';
    final baseDate = e?.startAt ?? widget.initialDate;
    _selectedDate = DateTime(baseDate.year, baseDate.month, baseDate.day);
    _selectedTime = e != null
        ? TimeOfDay(hour: e.startAt.hour, minute: e.startAt.minute)
        : const TimeOfDay(hour: 9, minute: 0);
    _isAllDay = e?.isAllDay ?? false;
    _recurrence = e?.recurrence ?? 'none';
    _reminderMinutes = e?.reminderMinutesBefore;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _selectedTime,
    );
    if (picked != null && mounted) {
      setState(() => _selectedTime = picked);
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false) || _isSaving) return;
    final l10n = AppLocalizations.of(context);
    final isAr = l10n.isArabic;

    setState(() => _isSaving = true);
    try {
      final calService = ref.read(calendarServiceProvider);
      final notifService = ref.read(notificationServiceProvider);
      final startAt = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        _isAllDay ? 0 : _selectedTime.hour,
        _isAllDay ? 0 : _selectedTime.minute,
      );

      final existing = widget.existing;
      int eventId;
      if (existing == null) {
        eventId = await calService.createEvent(
          title: _titleController.text.trim(),
          eventType: _eventType,
          startAt: startAt,
          isAllDay: _isAllDay,
          recurrence: _recurrence,
          reminderMinutesBefore: _reminderMinutes,
          notes: _notesController.text,
        );
      } else {
        eventId = existing.id;
        await calService.updateEvent(
          id: existing.id,
          title: _titleController.text.trim(),
          eventType: _eventType,
          startAt: startAt,
          isAllDay: _isAllDay,
          recurrence: _recurrence,
          reminderMinutesBefore: _reminderMinutes,
          clearReminder: _reminderMinutes == null,
          notes: _notesController.text,
          clearNotes: _notesController.text.trim().isEmpty,
        );
      }

      final savedEvent = await calService.getEventById(eventId);
      if (savedEvent != null) {
        if (savedEvent.reminderMinutesBefore != null &&
            savedEvent.status == 'active') {
          await notifService.scheduleCalendarEventReminder(
            savedEvent,
            isArabic: isAr,
          );
        } else {
          await notifService.cancelCalendarEventReminder(savedEvent.id);
        }
      }

      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
      setState(() => _isSaving = false);
    }
  }

  String _eventTypeLabel(String type, AppLocalizations l10n) {
    return switch (type) {
      'appointment' => l10n.tr('eventTypeAppointment'),
      'bill' => l10n.tr('eventTypeBill'),
      'custom' => l10n.tr('eventTypeCustom'),
      _ => l10n.tr('eventTypePersonal'),
    };
  }

  String _recurrenceLabel(String rec, AppLocalizations l10n) {
    return switch (rec) {
      'daily' => l10n.tr('recurrenceDaily'),
      'weekly' => l10n.tr('recurrenceWeekly'),
      'monthly' => l10n.tr('recurrenceMonthly'),
      'yearly' => l10n.tr('recurrenceYearly'),
      _ => l10n.tr('recurrenceNone'),
    };
  }

  String _reminderOptionLabel(int? minutes, AppLocalizations l10n) {
    if (minutes == null) return l10n.tr('none');
    if (minutes >= 60 && minutes % 60 == 0) {
      return l10n.trParams('hoursBefore', {'h': '${minutes ~/ 60}'});
    }
    return l10n.trParams('minutesBefore', {'m': '$minutes'});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final dateText =
        '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-${_selectedDate.day.toString().padLeft(2, '0')}';
    final timeText =
        '${_selectedTime.hour.toString().padLeft(2, '0')}:${_selectedTime.minute.toString().padLeft(2, '0')}';

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.tr(
                  widget.existing == null
                      ? 'addCalendarEvent'
                      : 'editCalendarEvent',
                ),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _titleController,
                decoration: InputDecoration(labelText: l10n.tr('eventTitle')),
                validator: (val) => (val == null || val.trim().isEmpty)
                    ? l10n.tr('requiredField')
                    : null,
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _eventType,
                decoration: InputDecoration(labelText: l10n.tr('eventType')),
                items: CalendarService.validEventTypes
                    .map(
                      (t) => DropdownMenuItem(
                        value: t,
                        child: Text(_eventTypeLabel(t, l10n)),
                      ),
                    )
                    .toList(),
                onChanged: (val) {
                  if (val != null) setState(() => _eventType = val);
                },
              ),
              const SizedBox(height: 10),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('allDay')),
                value: _isAllDay,
                onChanged: (val) => setState(() => _isAllDay = val),
              ),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _pickDate,
                      icon: const Icon(Icons.calendar_today_outlined, size: 18),
                      label: Text(dateText),
                    ),
                  ),
                  if (!_isAllDay) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _pickTime,
                        icon: const Icon(Icons.access_time_rounded, size: 18),
                        label: Text(timeText),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _recurrence,
                decoration: InputDecoration(labelText: l10n.tr('recurrence')),
                items: CalendarService.validRecurrences
                    .map(
                      (r) => DropdownMenuItem(
                        value: r,
                        child: Text(_recurrenceLabel(r, l10n)),
                      ),
                    )
                    .toList(),
                onChanged: (val) {
                  if (val != null) setState(() => _recurrence = val);
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int?>(
                initialValue:
                    const [null, 15, 30, 60, 1440].contains(_reminderMinutes)
                    ? _reminderMinutes
                    : null,
                decoration: InputDecoration(labelText: l10n.tr('reminderTime')),
                items: const [null, 15, 30, 60, 1440]
                    .map(
                      (m) => DropdownMenuItem<int?>(
                        value: m,
                        child: Text(_reminderOptionLabel(m, l10n)),
                      ),
                    )
                    .toList(),
                onChanged: (val) => setState(() => _reminderMinutes = val),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _notesController,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                ),
              ),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: _isSaving ? null : _save,
                child: _isSaving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(l10n.tr('save')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
