import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class TodoCategoriesScreen extends ConsumerStatefulWidget {
  const TodoCategoriesScreen({super.key});

  @override
  ConsumerState<TodoCategoriesScreen> createState() =>
      _TodoCategoriesScreenState();
}

class _TodoCategoriesScreenState extends ConsumerState<TodoCategoriesScreen> {
  bool _showArchived = false;

  static const List<String> _todoIcons = [
    'code',
    'school',
    'cleaning_services',
    'work',
    'fitness_center',
    'shopping_bag',
    'menu_book',
    'person',
    'event',
    'more_horiz',
    'checklist',
    'check_circle',
    'star',
    'lightbulb',
    'palette',
    'music_note',
    'brush',
    'build',
    'laptop',
    'home',
    'payments',
    'local_hospital',
    'flight',
    'phone_android',
    'bolt',
    'card_giftcard',
  ];

  static const List<String> _todoColors = [
    '#0F766E',
    '#0284C7',
    '#7C3AED',
    '#0D9488',
    '#4338CA',
    '#15803D',
    '#D97706',
    '#059669',
    '#DC2626',
    '#DB2777',
    '#2563EB',
    '#64748B',
  ];

  Future<void> _openCategoryModal([TodoCategory? existing]) async {
    final l10n = AppLocalizations.of(context);
    final isEditing = existing != null;

    final nameArController = TextEditingController(
      text: existing?.nameAr ?? '',
    );
    final nameTrController = TextEditingController(
      text: existing?.nameTr ?? '',
    );
    final customNameController = TextEditingController(
      text: existing?.customName ?? '',
    );
    var selectedIcon = existing?.iconName ?? 'checklist';
    var selectedColor = existing?.colorHex ?? '#0F766E';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => SafeArea(
          child: Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              20,
              0,
              20,
              20 + MediaQuery.of(ctx).viewInsets.bottom,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isEditing
                        ? l10n.tr('editTodoCategory')
                        : l10n.tr('addTodoCategory'),
                    style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: nameArController,
                    decoration: InputDecoration(
                      labelText: '${l10n.tr('groupName')} (العربية)',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameTrController,
                    decoration: InputDecoration(
                      labelText: '${l10n.tr('groupName')} (Türkçe)',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: customNameController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('customCategoryOptional'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l10n.tr('icon'),
                    style: Theme.of(ctx).textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final icon in _todoIcons)
                        InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => setModalState(() => selectedIcon = icon),
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: selectedIcon == icon
                                  ? Theme.of(ctx).colorScheme.primaryContainer
                                  : Theme.of(ctx)
                                        .colorScheme
                                        .surfaceContainerHighest
                                        .withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(10),
                              border: selectedIcon == icon
                                  ? Border.all(
                                      color: Theme.of(ctx).colorScheme.primary,
                                      width: 1.6,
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
                  const SizedBox(height: 16),
                  Text(
                    l10n.tr('color'),
                    style: Theme.of(ctx).textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final hex in _todoColors)
                        GestureDetector(
                          onTap: () => setModalState(() => selectedColor = hex),
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: WhatMashColors.parseHex(hex),
                              shape: BoxShape.circle,
                              border: selectedColor == hex
                                  ? Border.all(
                                      color: Theme.of(
                                        ctx,
                                      ).colorScheme.onSurface,
                                      width: 2.5,
                                    )
                                  : null,
                            ),
                            child: selectedColor == hex
                                ? const Icon(
                                    Icons.check_rounded,
                                    size: 16,
                                    color: Colors.white,
                                  )
                                : null,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: () async {
                      final rawAr = nameArController.text.trim();
                      final rawTr = nameTrController.text.trim();
                      final custom = customNameController.text.trim();
                      final ar = rawAr.isNotEmpty
                          ? rawAr
                          : (rawTr.isNotEmpty ? rawTr : custom);
                      final tr = rawTr.isNotEmpty
                          ? rawTr
                          : (rawAr.isNotEmpty ? rawAr : custom);
                      if (ar.isEmpty || tr.isEmpty) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(content: Text(l10n.tr('requiredField'))),
                        );
                        return;
                      }
                      try {
                        final repo = ref.read(todoRepoProvider);
                        if (isEditing) {
                          await repo.updateCategory(
                            id: existing.id,
                            nameAr: ar,
                            nameTr: tr,
                            customName: custom.isEmpty ? null : custom,
                            clearCustomName: custom.isEmpty,
                            iconName: selectedIcon,
                            colorHex: selectedColor,
                          );
                        } else {
                          await repo.createCategory(
                            nameAr: ar,
                            nameTr: tr,
                            customName: custom.isEmpty ? null : custom,
                            iconName: selectedIcon,
                            colorHex: selectedColor,
                          );
                        }
                        if (ctx.mounted) Navigator.of(ctx).pop();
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
          ),
        ),
      ),
    );

    nameArController.dispose();
    nameTrController.dispose();
    customNameController.dispose();
  }

  Future<void> _toggleArchive(TodoCategory cat) async {
    try {
      await ref
          .read(todoRepoProvider)
          .setCategoryArchived(cat.id, !cat.isArchived);
    } catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _deleteCategory(TodoCategory cat) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showConfirmDeleteDialog(
      context,
      message: l10n.tr('archiveHistoryHint'),
    );
    if (!confirmed || !mounted) return;

    try {
      await ref.read(todoRepoProvider).deleteCategory(cat.id);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final categoriesAsync = ref.watch(todoCategoriesProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('todoCategories'))),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'todo_categories_fab',
        onPressed: () => _openCategoryModal(),
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('addTodoCategory')),
      ),
      body: categoriesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => EmptyStateView(
          icon: Icons.error_outline_rounded,
          title: l10n.tr('error'),
          subtitle: '$err',
        ),
        data: (allCategories) {
          final visible = _showArchived
              ? allCategories
              : allCategories.where((c) => !c.isArchived).toList();

          return ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 96),
            children: [
              Card(
                child: SwitchListTile(
                  secondary: Icon(
                    Icons.archive_outlined,
                    color: theme.colorScheme.primary,
                  ),
                  title: Text(
                    l10n.tr('showArchived'),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  value: _showArchived,
                  onChanged: (v) => setState(() => _showArchived = v),
                ),
              ),
              const SizedBox(height: 12),
              if (visible.isEmpty)
                EmptyStateView(
                  icon: Icons.category_outlined,
                  title: l10n.tr('empty'),
                )
              else
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (var i = 0; i < visible.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            indent: 68,
                            color: theme.colorScheme.outlineVariant.withValues(
                              alpha: 0.45,
                            ),
                          ),
                        _TodoCategoryTile(
                          category: visible[i],
                          onEdit: () => _openCategoryModal(visible[i]),
                          onToggleArchive: () => _toggleArchive(visible[i]),
                          onDelete: () => _deleteCategory(visible[i]),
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

class _TodoCategoryTile extends StatelessWidget {
  const _TodoCategoryTile({
    required this.category,
    required this.onEdit,
    required this.onToggleArchive,
    required this.onDelete,
  });

  final TodoCategory category;
  final VoidCallback onEdit;
  final VoidCallback onToggleArchive;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final color = WhatMashColors.parseHex(category.colorHex);
    final hasCustom =
        category.customName != null && category.customName!.trim().isNotEmpty;
    final displayName = hasCustom
        ? category.customName!.trim()
        : (l10n.isTurkish ? category.nameTr : category.nameAr);
    final secondaryName = l10n.isTurkish ? category.nameAr : category.nameTr;

    return ListTile(
      onTap: onEdit,
      leading: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(iconFromName(category.iconName), color: color, size: 22),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: category.isArchived
                    ? theme.colorScheme.onSurfaceVariant
                    : null,
              ),
            ),
          ),
          if (category.isArchived) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 6,
                vertical: 2,
              ),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                l10n.tr('archived'),
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
      subtitle: Text(
        secondaryName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: PopupMenuButton<String>(
        onSelected: (action) {
          switch (action) {
            case 'edit':
              onEdit();
            case 'archive':
              onToggleArchive();
            case 'delete':
              onDelete();
          }
        },
        itemBuilder: (ctx) => [
          PopupMenuItem(
            value: 'edit',
            child: Row(
              children: [
                const Icon(Icons.edit_outlined, size: 18),
                const SizedBox(width: 10),
                Text(l10n.tr('edit')),
              ],
            ),
          ),
          PopupMenuItem(
            value: 'archive',
            child: Row(
              children: [
                Icon(
                  category.isArchived
                      ? Icons.unarchive_outlined
                      : Icons.archive_outlined,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Text(
                  category.isArchived ? l10n.tr('restore') : l10n.tr('archive'),
                ),
              ],
            ),
          ),
          PopupMenuItem(
            value: 'delete',
            child: Row(
              children: [
                Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: WhatMashColors.expenseFor(theme.brightness),
                ),
                const SizedBox(width: 10),
                Text(
                  l10n.tr('delete'),
                  style: TextStyle(
                    color: WhatMashColors.expenseFor(theme.brightness),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
