import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/todo/todo_templates.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/todo_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class TodoFormScreen extends ConsumerStatefulWidget {
  const TodoFormScreen({super.key, this.taskId});

  final int? taskId;

  @override
  ConsumerState<TodoFormScreen> createState() => _TodoFormScreenState();
}

class _TodoFormScreenState extends ConsumerState<TodoFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _customCategoryController = TextEditingController();
  final _notesController = TextEditingController();

  int? _selectedCategoryId;
  TodoPriority _priority = TodoPriority.medium;
  TodoStatus _status = TodoStatus.pending;
  DateTime? _dueDate;
  bool _reminderEnabled = false;
  DateTime? _reminderAt;

  bool _loading = false;
  bool _saving = false;
  bool _notFound = false;

  bool get _isEditing => widget.taskId != null;

  @override
  void initState() {
    super.initState();
    if (_isEditing) {
      _loadTask();
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _customCategoryController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _loadTask() async {
    setState(() => _loading = true);
    try {
      final task = await ref.read(todoRepoProvider).getTaskById(widget.taskId!);
      if (!mounted) return;
      if (task == null) {
        setState(() {
          _loading = false;
          _notFound = true;
        });
        return;
      }
      setState(() {
        _titleController.text = task.title;
        _descriptionController.text = task.description ?? '';
        _customCategoryController.text = task.customCategory ?? '';
        _notesController.text = task.notes ?? '';
        _selectedCategoryId = task.categoryId;
        _priority = TodoPriority.fromValue(task.priority);
        _status = TodoStatus.fromValue(task.status);
        _dueDate = task.dueDate;
        _reminderEnabled = task.reminderAt != null;
        _reminderAt = task.reminderAt;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _notFound = true;
        });
      }
    }
  }

  Future<void> _pickDueDate() async {
    final now = DateTime.now();
    final initial = _dueDate ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 10),
    );
    if (picked != null && mounted) {
      setState(() {
        _dueDate = DateTime(picked.year, picked.month, picked.day);
      });
    }
  }

  Future<void> _pickReminderDateTime() async {
    final now = DateTime.now();
    final base =
        _reminderAt ??
        (_dueDate != null
            ? DateTime(_dueDate!.year, _dueDate!.month, _dueDate!.day, 9, 0)
            : now.add(const Duration(hours: 1)));

    final date = await showDatePicker(
      context: context,
      initialDate: base.isBefore(now) ? now : base,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 10),
    );
    if (date == null || !mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(base),
    );
    if (time == null || !mounted) return;

    setState(() {
      _reminderEnabled = true;
      _reminderAt = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
    });
  }

  void _applyTemplate(TodoTemplateItem template, bool isTurkish) {
    setState(() {
      _titleController.text = template.localizedTitle(isTurkish);
      final desc = template.localizedDescription(isTurkish);
      if (desc != null && desc.trim().isNotEmpty) {
        _descriptionController.text = desc.trim();
      }
      _priority = TodoPriority.fromValue(template.defaultPriority);
    });
  }

  String _currentCategoryKey(List<TodoCategory> categories) {
    if (_selectedCategoryId == null) return 'other';
    final cat = categories
        .where((c) => c.id == _selectedCategoryId)
        .firstOrNull;
    if (cat == null) return 'other';
    return TodoBuiltInTemplates.categoryKeyForNames(cat.nameAr, cat.nameTr);
  }

  Future<void> _saveAsTemplate(List<TodoCategory> categories) async {
    final l10n = AppLocalizations.of(context);
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('taskTitleRequired'))));
      return;
    }

    final desc = _descriptionController.text.trim();
    final key = _currentCategoryKey(categories);
    final item = TodoTemplateItem(
      id: 'custom_${DateTime.now().microsecondsSinceEpoch}',
      categoryKey: key,
      titleAr: title,
      titleTr: title,
      descriptionAr: desc.isEmpty ? null : desc,
      descriptionTr: desc.isEmpty ? null : desc,
      defaultPriority: _priority.value,
      isCustom: true,
    );

    try {
      await ref.read(todoRepoProvider).addCustomTemplate(item);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('templateSaved'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _openQuickAddCategoryDialog() async {
    final l10n = AppLocalizations.of(context);
    final nameController = TextEditingController();
    var selectedColor = '#0F766E';
    var selectedIcon = 'checklist';

    const quickIcons = [
      'checklist',
      'code',
      'school',
      'cleaning_services',
      'work',
      'fitness_center',
      'shopping_bag',
      'menu_book',
      'person',
      'event',
      'star',
      'lightbulb',
    ];
    const quickColors = [
      '#0F766E',
      '#0284C7',
      '#7C3AED',
      '#0D9488',
      '#4338CA',
      '#15803D',
      '#D97706',
      '#DC2626',
    ];

    final createdId = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.tr('addTodoCategory')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameController,
                  autofocus: true,
                  decoration: InputDecoration(labelText: l10n.tr('groupName')),
                ),
                const SizedBox(height: 14),
                Text(
                  l10n.tr('icon'),
                  style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final icon in quickIcons)
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => setDialogState(() => selectedIcon = icon),
                        child: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: selectedIcon == icon
                                ? Theme.of(ctx).colorScheme.primaryContainer
                                : Theme.of(ctx)
                                      .colorScheme
                                      .surfaceContainerHighest
                                      .withValues(alpha: 0.4),
                            borderRadius: BorderRadius.circular(10),
                            border: selectedIcon == icon
                                ? Border.all(
                                    color: Theme.of(ctx).colorScheme.primary,
                                    width: 1.5,
                                  )
                                : null,
                          ),
                          child: Icon(
                            iconFromName(icon),
                            size: 20,
                            color: WhatMashColors.parseHex(selectedColor),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  l10n.tr('color'),
                  style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final hex in quickColors)
                      GestureDetector(
                        onTap: () => setDialogState(() => selectedColor = hex),
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: WhatMashColors.parseHex(hex),
                            shape: BoxShape.circle,
                            border: selectedColor == hex
                                ? Border.all(
                                    color: Theme.of(ctx).colorScheme.onSurface,
                                    width: 2.5,
                                  )
                                : null,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(l10n.tr('cancel')),
            ),
            FilledButton(
              onPressed: () async {
                final name = nameController.text.trim();
                if (name.isEmpty) return;
                try {
                  final id = await ref
                      .read(todoRepoProvider)
                      .createCategory(
                        nameAr: name,
                        nameTr: name,
                        customName: name,
                        iconName: selectedIcon,
                        colorHex: selectedColor,
                      );
                  if (ctx.mounted) Navigator.of(ctx).pop(id);
                } catch (e) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      SnackBar(content: Text('${l10n.tr('error')}: $e')),
                    );
                  }
                }
              },
              child: Text(l10n.tr('save')),
            ),
          ],
        ),
      ),
    );
    nameController.dispose();

    if (createdId != null && mounted) {
      setState(() => _selectedCategoryId = createdId);
    }
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() => _saving = true);
    try {
      final repo = ref.read(todoRepoProvider);
      final notifications = ref.read(notificationServiceProvider);
      final isArabic = ref.read(localeProvider).languageCode == 'ar';

      final title = _titleController.text.trim();
      final description = _descriptionController.text.trim();
      final customCat = _customCategoryController.text.trim();
      final notes = _notesController.text.trim();
      final reminder = _reminderEnabled ? _reminderAt : null;

      int savedId;
      if (_isEditing) {
        savedId = widget.taskId!;
        await repo.updateTask(
          id: savedId,
          title: title,
          description: description.isEmpty ? null : description,
          clearDescription: description.isEmpty,
          categoryId: _selectedCategoryId,
          clearCategory: _selectedCategoryId == null,
          customCategory: customCat.isEmpty ? null : customCat,
          clearCustomCategory: customCat.isEmpty,
          priority: _priority,
          dueDate: _dueDate,
          clearDueDate: _dueDate == null,
          reminderAt: reminder,
          clearReminder: reminder == null,
          notes: notes.isEmpty ? null : notes,
          clearNotes: notes.isEmpty,
        );
      } else {
        savedId = await repo.createTask(
          title: title,
          description: description.isEmpty ? null : description,
          categoryId: _selectedCategoryId,
          customCategory: customCat.isEmpty ? null : customCat,
          priority: _priority,
          dueDate: _dueDate,
          reminderAt: reminder,
          notes: notes.isEmpty ? null : notes,
        );
      }

      final savedTask = await repo.getTaskById(savedId);
      if (savedTask != null) {
        final isTerminal =
            savedTask.status == TodoStatus.completed.value ||
            savedTask.status == TodoStatus.cancelled.value;
        if (isTerminal ||
            (savedTask.reminderAt == null && savedTask.dueDate == null)) {
          await notifications.cancelTaskReminders(savedTask.id);
        } else {
          await notifications.scheduleTaskReminders(
            savedTask,
            isArabic: isArabic,
          );
        }
      }

      if (!mounted) return;
      if (context.canPop()) {
        context.pop(true);
      } else {
        context.go('/todo');
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(context);
    if (!confirmed || !mounted) return;

    setState(() => _saving = true);
    try {
      await ref
          .read(notificationServiceProvider)
          .cancelTaskReminders(widget.taskId!);
      await ref.read(todoRepoProvider).deleteTask(widget.taskId!);
      if (!mounted) return;
      context.go('/todo');
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
      setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final categoriesAsync = ref.watch(todoCategoriesProvider);
    final settingsAsync = ref.watch(todoNotificationSettingsProvider);

    final allCategories = categoriesAsync.valueOrNull ?? const <TodoCategory>[];
    final availableCategories = allCategories
        .where((c) => !c.isArchived || c.id == _selectedCategoryId)
        .toList();

    final customTemplates = TodoTemplateItem.decodeCustomList(
      settingsAsync.valueOrNull?.customTemplatesJson,
    );
    final categoryKey = _currentCategoryKey(allCategories);
    final suggestions = TodoBuiltInTemplates.forCategoryKey(
      categoryKey,
      customTemplates: customTemplates,
    );

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    final nextWeek = today.add(const Duration(days: 7));
    final df = intl.DateFormat('dd/MM/yyyy');
    final dtf = intl.DateFormat('dd/MM/yyyy HH:mm');

    bool isSameDay(DateTime? a, DateTime b) =>
        a != null && a.year == b.year && a.month == b.month && a.day == b.day;

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? l10n.tr('editTask') : l10n.tr('addTask')),
        actions: [
          if (_isEditing && !_notFound)
            IconButton(
              tooltip: l10n.tr('delete'),
              icon: Icon(
                Icons.delete_outline_rounded,
                color: WhatMashColors.expenseFor(theme.brightness),
              ),
              onPressed: _saving ? null : _delete,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _notFound
          ? EmptyStateView(
              icon: Icons.task_outlined,
              title: l10n.tr('taskNotFound'),
            )
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 36),
                children: [
                  TextFormField(
                    controller: _titleController,
                    autofocus: !_isEditing,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: l10n.tr('taskTitle'),
                      prefixIcon: const Icon(Icons.edit_note_rounded),
                    ),
                    validator: (val) {
                      if (val == null || val.trim().isEmpty) {
                        return l10n.tr('taskTitleRequired');
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),

                  // Categories horizontal chips
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.tr('todoCategories'),
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _openQuickAddCategoryDialog,
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: Text(l10n.tr('addTodoCategory')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final cat in availableCategories) ...[
                          ChoiceChip(
                            avatar: Icon(
                              iconFromName(cat.iconName),
                              size: 16,
                              color: _selectedCategoryId == cat.id
                                  ? theme.colorScheme.onSecondaryContainer
                                  : WhatMashColors.parseHex(cat.colorHex),
                            ),
                            label: Text(
                              cat.customName != null &&
                                      cat.customName!.trim().isNotEmpty
                                  ? cat.customName!.trim()
                                  : (l10n.isTurkish ? cat.nameTr : cat.nameAr),
                            ),
                            selected: _selectedCategoryId == cat.id,
                            onSelected: (sel) {
                              setState(() {
                                _selectedCategoryId = sel ? cat.id : null;
                              });
                            },
                          ),
                          const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _customCategoryController,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: l10n.tr('customCategoryOptional'),
                      prefixIcon: const Icon(Icons.label_outline_rounded),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Contextual Quick Suggestions (pre-fill only, NEVER auto-create)
                  Row(
                    children: [
                      Icon(
                        Icons.auto_awesome_outlined,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          l10n.tr('quickSuggestions'),
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => _saveAsTemplate(allCategories),
                        icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                        label: Text(
                          l10n.tr('saveAsTemplate'),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final tpl in suggestions) ...[
                          ActionChip(
                            avatar: tpl.isCustom
                                ? Icon(
                                    Icons.bookmark_rounded,
                                    size: 15,
                                    color: theme.colorScheme.primary,
                                  )
                                : null,
                            label: Text(tpl.localizedTitle(l10n.isTurkish)),
                            onPressed: () =>
                                _applyTemplate(tpl, l10n.isTurkish),
                          ),
                          const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),

                  // Priority
                  Text(
                    l10n.tr('priority'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<TodoPriority>(
                      segments: [
                        ButtonSegment(
                          value: TodoPriority.low,
                          label: Text(l10n.tr('priorityLow')),
                        ),
                        ButtonSegment(
                          value: TodoPriority.medium,
                          label: Text(l10n.tr('priorityMedium')),
                        ),
                        ButtonSegment(
                          value: TodoPriority.high,
                          label: Text(l10n.tr('priorityHigh')),
                        ),
                      ],
                      selected: {_priority},
                      onSelectionChanged: (sel) =>
                          setState(() => _priority = sel.first),
                    ),
                  ),
                  const SizedBox(height: 18),

                  // Due Date quick chips
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.tr('dueDate'),
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (_dueDate != null)
                        Text(
                          df.format(_dueDate!),
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text(l10n.tr('filterToday')),
                        selected: isSameDay(_dueDate, today),
                        onSelected: (_) => setState(() => _dueDate = today),
                      ),
                      ChoiceChip(
                        label: Text(l10n.tr('filterTomorrow')),
                        selected: isSameDay(_dueDate, tomorrow),
                        onSelected: (_) => setState(() => _dueDate = tomorrow),
                      ),
                      ChoiceChip(
                        label: Text(l10n.tr('nextWeek')),
                        selected: isSameDay(_dueDate, nextWeek),
                        onSelected: (_) => setState(() => _dueDate = nextWeek),
                      ),
                      ChoiceChip(
                        label: Text(l10n.tr('noDueDate')),
                        selected: _dueDate == null,
                        onSelected: (_) => setState(() => _dueDate = null),
                      ),
                      ActionChip(
                        avatar: const Icon(
                          Icons.calendar_today_outlined,
                          size: 16,
                        ),
                        label: Text(l10n.tr('date')),
                        onPressed: _pickDueDate,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Local Reminder
                  Card(
                    child: Column(
                      children: [
                        SwitchListTile(
                          secondary: Icon(
                            Icons.notifications_active_outlined,
                            color: theme.colorScheme.primary,
                          ),
                          title: Text(
                            l10n.tr('enableTaskReminder'),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            _status.isTerminal
                                ? l10n.tr('todoNoReminderForCompleted')
                                : (_reminderEnabled && _reminderAt != null
                                      ? dtf.format(_reminderAt!)
                                      : l10n.tr('reminderTime')),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          value: _reminderEnabled,
                          onChanged: (enabled) {
                            setState(() {
                              _reminderEnabled = enabled;
                              if (enabled && _reminderAt == null) {
                                final base = _dueDate ?? now;
                                _reminderAt = DateTime(
                                  base.year,
                                  base.month,
                                  base.day,
                                  9,
                                  0,
                                );
                                if (!_reminderAt!.isAfter(now)) {
                                  _reminderAt = now.add(
                                    const Duration(hours: 1),
                                  );
                                }
                              }
                            });
                          },
                        ),
                        if (_reminderEnabled) ...[
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.schedule_rounded),
                            title: Text(l10n.tr('reminderTime')),
                            subtitle: Text(
                              _reminderAt != null
                                  ? dtf.format(_reminderAt!)
                                  : l10n.tr('none'),
                            ),
                            trailing: const Icon(Icons.edit_calendar_outlined),
                            onTap: _pickReminderDateTime,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Description & Notes
                  TextFormField(
                    controller: _descriptionController,
                    minLines: 2,
                    maxLines: 4,
                    decoration: InputDecoration(
                      labelText:
                          '${l10n.tr('taskDescription')} (${l10n.tr('optional')})',
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _notesController,
                    minLines: 2,
                    maxLines: 5,
                    decoration: InputDecoration(
                      labelText: '${l10n.tr('notes')} (${l10n.tr('optional')})',
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 24),

                  FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_rounded),
                    label: Text(l10n.tr('save')),
                  ),
                ],
              ),
            ),
    );
  }
}
