import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../data/repositories/category_repository.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/common_widgets.dart';

class CategoriesScreen extends ConsumerStatefulWidget {
  const CategoriesScreen({super.key});

  @override
  ConsumerState<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends ConsumerState<CategoriesScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  String _activeKind = 'expense';
  bool _showArchived = false;
  Map<int, CategoryBudgetProgress> _budgetMap = {};
  bool _loadingBudgets = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) return;
      final next = _tabController.index == 0 ? 'expense' : 'income';
      if (next != _activeKind) {
        setState(() => _activeKind = next);
      }
    });
    _refreshBudgets();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _refreshBudgets() async {
    if (_loadingBudgets) return;
    setState(() => _loadingBudgets = true);
    try {
      final now = DateTime.now();
      final list = await ref
          .read(categoryRepoProvider)
          .getBudgetProgress(year: now.year, month: now.month);
      if (!mounted) return;
      setState(() {
        _budgetMap = {for (final item in list) item.category.id: item};
      });
    } finally {
      if (mounted) setState(() => _loadingBudgets = false);
    }
  }

  Future<void> _reorder(List<Category> activeList, int index, int delta) async {
    final target = index + delta;
    if (target < 0 || target >= activeList.length) return;
    final ids = activeList.map((c) => c.id).toList();
    final moved = ids.removeAt(index);
    ids.insert(target, moved);
    await ref.read(categoryRepoProvider).reorderCategories(ids);
    await _refreshBudgets();
  }

  Future<void> _toggleArchive(Category category) async {
    final l10n = AppLocalizations.of(context);
    final newArchived = !category.isArchived;
    if (newArchived) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.tr('archive')),
          content: Text(l10n.tr('archiveHistoryHint')),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.tr('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.tr('archive')),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    await ref.read(categoryRepoProvider).setArchived(category.id, newArchived);
    await _refreshBudgets();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
  }

  Future<void> _openForm({Category? category}) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _CategoryFormSheet(
        kind: category?.kind ?? _activeKind,
        existing: category,
      ),
    );
    if (saved == true) {
      await _refreshBudgets();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final categoriesAsync = ref.watch(allCategoriesProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('categories')),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(54),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.55,
                ),
                borderRadius: BorderRadius.circular(14),
              ),
              child: TabBar(
                controller: _tabController,
                padding: const EdgeInsets.all(4),
                indicator: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(11),
                ),
                labelColor: theme.colorScheme.primary,
                unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
                tabs: [
                  Tab(text: l10n.tr('expenseGroups')),
                  Tab(text: l10n.tr('incomeCategories')),
                ],
              ),
            ),
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'categories_fab',
        onPressed: () => _openForm(),
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('addGroup')),
      ),
      body: categoriesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('${l10n.tr('error')}: $err')),
        data: (allCategories) {
          final ofKind = allCategories
              .where((c) => c.kind == _activeKind)
              .toList();
          final activeOnly = ofKind.where((c) => !c.isArchived).toList();
          final visible = _showArchived ? ofKind : activeOnly;

          return Column(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 16, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.tr('archiveHistoryHint'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.tr('showArchived'),
                          style: theme.textTheme.labelMedium,
                        ),
                        Switch(
                          value: _showArchived,
                          onChanged: (v) => setState(() => _showArchived = v),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Expanded(
                child: visible.isEmpty
                    ? EmptyStateView(
                        icon: Icons.category_outlined,
                        title: l10n.tr('empty'),
                        actionLabel: l10n.tr('addGroup'),
                        onAction: () => _openForm(),
                      )
                    : RefreshIndicator(
                        onRefresh: _refreshBudgets,
                        child: ListView.separated(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            16,
                            6,
                            16,
                            96,
                          ),
                          itemCount: visible.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final cat = visible[index];
                            final color = WhatMashColors.parseHex(cat.colorHex);
                            final budgetInfo =
                                _activeKind == 'expense' && !cat.isArchived
                                ? _budgetMap[cat.id]
                                : null;
                            final activeIdx = activeOnly.indexWhere(
                              (c) => c.id == cat.id,
                            );
                            final canMoveUp = !cat.isArchived && activeIdx > 0;
                            final canMoveDown =
                                !cat.isArchived &&
                                activeIdx >= 0 &&
                                activeIdx < activeOnly.length - 1;

                            return Card(
                              child: Opacity(
                                opacity: cat.isArchived ? 0.65 : 1.0,
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.all(10),
                                            decoration: BoxDecoration(
                                              color: color.withValues(
                                                alpha: 0.14,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                            ),
                                            child: Icon(
                                              iconFromName(cat.iconName),
                                              color: color,
                                              size: 22,
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Flexible(
                                                      child: Text(
                                                        localizedCategoryName(
                                                          cat,
                                                          l10n,
                                                        ),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: theme
                                                            .textTheme
                                                            .titleSmall
                                                            ?.copyWith(
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w700,
                                                            ),
                                                      ),
                                                    ),
                                                    if (cat.isArchived) ...[
                                                      const SizedBox(width: 6),
                                                      Container(
                                                        padding:
                                                            const EdgeInsetsDirectional.symmetric(
                                                              horizontal: 7,
                                                              vertical: 2,
                                                            ),
                                                        decoration: BoxDecoration(
                                                          color: theme
                                                              .colorScheme
                                                              .surfaceContainerHighest,
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                8,
                                                              ),
                                                        ),
                                                        child: Text(
                                                          l10n.tr('archived'),
                                                          style: theme
                                                              .textTheme
                                                              .labelSmall,
                                                        ),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                                if (cat.description != null &&
                                                    cat.description!
                                                        .trim()
                                                        .isNotEmpty)
                                                  Text(
                                                    cat.description!,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: theme
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                          color: theme
                                                              .colorScheme
                                                              .onSurfaceVariant,
                                                        ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          if (!cat.isArchived) ...[
                                            IconButton(
                                              tooltip: l10n.tr('moveUp'),
                                              visualDensity:
                                                  VisualDensity.compact,
                                              icon: const Icon(
                                                Icons.arrow_upward_rounded,
                                                size: 18,
                                              ),
                                              onPressed: canMoveUp
                                                  ? () => _reorder(
                                                      activeOnly,
                                                      activeIdx,
                                                      -1,
                                                    )
                                                  : null,
                                            ),
                                            IconButton(
                                              tooltip: l10n.tr('moveDown'),
                                              visualDensity:
                                                  VisualDensity.compact,
                                              icon: const Icon(
                                                Icons.arrow_downward_rounded,
                                                size: 18,
                                              ),
                                              onPressed: canMoveDown
                                                  ? () => _reorder(
                                                      activeOnly,
                                                      activeIdx,
                                                      1,
                                                    )
                                                  : null,
                                            ),
                                          ],
                                          PopupMenuButton<String>(
                                            onSelected: (value) {
                                              if (value == 'edit') {
                                                _openForm(category: cat);
                                              } else if (value == 'archive') {
                                                _toggleArchive(cat);
                                              }
                                            },
                                            itemBuilder: (ctx) => [
                                              PopupMenuItem(
                                                value: 'edit',
                                                child: Row(
                                                  children: [
                                                    const Icon(
                                                      Icons.edit_outlined,
                                                      size: 18,
                                                    ),
                                                    const SizedBox(width: 8),
                                                    Text(l10n.tr('edit')),
                                                  ],
                                                ),
                                              ),
                                              PopupMenuItem(
                                                value: 'archive',
                                                child: Row(
                                                  children: [
                                                    Icon(
                                                      cat.isArchived
                                                          ? Icons
                                                                .unarchive_outlined
                                                          : Icons
                                                                .archive_outlined,
                                                      size: 18,
                                                    ),
                                                    const SizedBox(width: 8),
                                                    Text(
                                                      cat.isArchived
                                                          ? l10n.tr('restore')
                                                          : l10n.tr('archive'),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                      if (budgetInfo != null &&
                                          budgetInfo.budgetMinor != null &&
                                          budgetInfo.budgetMinor! > 0) ...[
                                        const SizedBox(height: 12),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                budgetInfo.isOverBudget
                                                    ? l10n.tr('overBudget')
                                                    : l10n.tr('budgetProgress'),
                                                style: theme
                                                    .textTheme
                                                    .labelSmall
                                                    ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color:
                                                          budgetInfo
                                                              .isOverBudget
                                                          ? WhatMashColors.expenseFor(
                                                              brightness,
                                                            )
                                                          : theme
                                                                .colorScheme
                                                                .onSurfaceVariant,
                                                    ),
                                              ),
                                            ),
                                            MoneyText(
                                              amountMinor:
                                                  budgetInfo.spentMinor,
                                              currency:
                                                  budgetInfo.budgetCurrency,
                                              style: theme.textTheme.labelSmall
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                    color:
                                                        budgetInfo.isOverBudget
                                                        ? WhatMashColors.expenseFor(
                                                            brightness,
                                                          )
                                                        : null,
                                                  ),
                                            ),
                                            Text(
                                              ' / ',
                                              style: theme.textTheme.labelSmall,
                                            ),
                                            MoneyText(
                                              amountMinor:
                                                  budgetInfo.budgetMinor!,
                                              currency:
                                                  budgetInfo.budgetCurrency,
                                              style: theme.textTheme.labelSmall
                                                  ?.copyWith(
                                                    color: theme
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        ClipRRect(
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                          child: LinearProgressIndicator(
                                            value: budgetInfo.progress.clamp(
                                              0.0,
                                              1.0,
                                            ),
                                            minHeight: 7,
                                            backgroundColor: theme
                                                .colorScheme
                                                .surfaceContainerHighest,
                                            valueColor:
                                                AlwaysStoppedAnimation<Color>(
                                                  budgetInfo.isOverBudget
                                                      ? WhatMashColors.expenseFor(
                                                          brightness,
                                                        )
                                                      : color,
                                                ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CategoryFormSheet extends ConsumerStatefulWidget {
  const _CategoryFormSheet({required this.kind, this.existing});

  final String kind;
  final Category? existing;

  @override
  ConsumerState<_CategoryFormSheet> createState() => _CategoryFormSheetState();
}

class _CategoryFormSheetState extends ConsumerState<_CategoryFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameArController;
  late final TextEditingController _nameTrController;
  late final TextEditingController _customNameController;
  late final TextEditingController _descriptionController;
  late final TextEditingController _budgetController;

  late String _iconName;
  late String _colorHex;
  late CurrencyCode _budgetCurrency;
  bool _saving = false;

  static const List<String> _icons = [
    'home',
    'person',
    'shopping_bag',
    'directions_car',
    'restaurant',
    'receipt_long',
    'local_hospital',
    'school',
    'movie',
    'payments',
    'work',
    'account_balance_wallet',
    'savings',
    'credit_card',
    'flight',
    'pets',
    'wifi',
    'phone_android',
    'bolt',
    'fitness_center',
    'card_giftcard',
    'more_horiz',
  ];

  static const List<String> _swatches = [
    '#0F766E',
    '#15803D',
    '#0284C7',
    '#2563EB',
    '#4338CA',
    '#7C3AED',
    '#DB2777',
    '#DC2626',
    '#D97706',
    '#059669',
    '#64748B',
    '#0D9488',
  ];

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameArController = TextEditingController(text: e?.nameAr ?? '');
    _nameTrController = TextEditingController(text: e?.nameTr ?? '');
    _customNameController = TextEditingController(text: e?.customName ?? '');
    _descriptionController = TextEditingController(text: e?.description ?? '');
    _budgetController = TextEditingController(
      text: e?.monthlyBudgetMinor != null
          ? MoneyFormatter.formatForInput(e!.monthlyBudgetMinor!)
          : '',
    );
    _iconName = e?.iconName ?? (widget.kind == 'income' ? 'payments' : 'home');
    _colorHex = e?.colorHex ?? '#0F766E';
    _budgetCurrency = e != null
        ? CurrencyCode.fromCode(e.budgetCurrency)
        : CurrencyCode.tryCurrency;
  }

  @override
  void dispose() {
    _nameArController.dispose();
    _nameTrController.dispose();
    _customNameController.dispose();
    _descriptionController.dispose();
    _budgetController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    if (!_formKey.currentState!.validate()) return;

    int? budgetMinor;
    final budgetRaw = _budgetController.text.trim();
    if (budgetRaw.isNotEmpty) {
      budgetMinor = MoneyFormatter.parseToMinor(budgetRaw);
      if (budgetMinor == null || budgetMinor < 0) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.tr('invalidAmount'))));
        return;
      }
    }

    setState(() => _saving = true);
    try {
      final repo = ref.read(categoryRepoProvider);
      if (widget.existing == null) {
        await repo.createCategory(
          nameAr: _nameArController.text.trim(),
          nameTr: _nameTrController.text.trim(),
          customName: _customNameController.text.trim(),
          kind: widget.kind,
          iconName: _iconName,
          colorHex: _colorHex,
          description: _descriptionController.text.trim(),
          monthlyBudgetMinor: widget.kind == 'expense' ? budgetMinor : null,
          budgetCurrency: _budgetCurrency,
        );
      } else {
        await repo.updateCategory(
          id: widget.existing!.id,
          nameAr: _nameArController.text.trim(),
          nameTr: _nameTrController.text.trim(),
          customName: _customNameController.text.trim(),
          clearCustomName: _customNameController.text.trim().isEmpty,
          iconName: _iconName,
          colorHex: _colorHex,
          description: _descriptionController.text.trim(),
          clearDescription: _descriptionController.text.trim().isEmpty,
          monthlyBudgetMinor: widget.kind == 'expense' ? budgetMinor : null,
          clearMonthlyBudget: widget.kind == 'expense' && budgetMinor == null,
          budgetCurrency: _budgetCurrency,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final selectedColor = WhatMashColors.parseHex(_colorHex);

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        16,
        0,
        16,
        MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.existing == null
                    ? l10n.tr('addGroup')
                    : l10n.tr('editGroup'),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _nameArController,
                textDirection: TextDirection.rtl,
                decoration: InputDecoration(
                  labelText: '${l10n.tr('groupName')} (العربية)',
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? l10n.tr('requiredField')
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _nameTrController,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: '${l10n.tr('groupName')} (Türkçe)',
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? l10n.tr('requiredField')
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _customNameController,
                decoration: InputDecoration(
                  labelText:
                      '${l10n.isTurkish ? 'Özel Ad' : 'اسم مخصص'} (${l10n.tr('optional')})',
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _descriptionController,
                decoration: InputDecoration(
                  labelText:
                      '${l10n.tr('description')} (${l10n.tr('optional')})',
                ),
              ),
              if (widget.kind == 'expense') ...[
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextFormField(
                        controller: _budgetController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        textDirection: TextDirection.ltr,
                        decoration: InputDecoration(
                          labelText:
                              '${l10n.tr('monthlyBudget')} (${l10n.tr('optional')})',
                          prefixText: '${_budgetCurrency.symbol} ',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: DropdownButtonFormField<CurrencyCode>(
                        initialValue: _budgetCurrency,
                        decoration: InputDecoration(
                          labelText: l10n.tr('currency'),
                        ),
                        items: CurrencyCode.values
                            .map(
                              (c) => DropdownMenuItem(
                                value: c,
                                child: Text(c.code),
                              ),
                            )
                            .toList(),
                        onChanged: (v) {
                          if (v != null) setState(() => _budgetCurrency = v);
                        },
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 16),
              Text(
                l10n.tr('color'),
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _swatches.map((hex) {
                  final c = WhatMashColors.parseHex(hex);
                  final selected = _colorHex.toUpperCase() == hex.toUpperCase();
                  return InkWell(
                    onTap: () => setState(() => _colorHex = hex),
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: selected
                            ? Border.all(
                                color: theme.colorScheme.onSurface,
                                width: 3,
                              )
                            : null,
                      ),
                      child: selected
                          ? const Icon(
                              Icons.check_rounded,
                              color: Colors.white,
                              size: 18,
                            )
                          : null,
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.tr('icon'),
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _icons.map((name) {
                  final selected = _iconName == name;
                  return InkWell(
                    onTap: () => setState(() => _iconName = name),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: selected
                            ? selectedColor.withValues(alpha: 0.18)
                            : theme.colorScheme.surfaceContainerHighest
                                  .withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(12),
                        border: selected
                            ? Border.all(color: selectedColor, width: 2)
                            : null,
                      ),
                      child: Icon(
                        iconFromName(name),
                        color: selected
                            ? selectedColor
                            : theme.colorScheme.onSurfaceVariant,
                        size: 20,
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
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
