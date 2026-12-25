import 'package:flutter/material.dart';

import '../../core/currency.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';
import '../../data/database/app_database.dart';

/// Displays a monetary amount in LTR tabular numerals so TRY/USD symbols
/// stay properly ordered even inside an Arabic RTL layout.
class MoneyText extends StatelessWidget {
  const MoneyText({
    super.key,
    required this.amountMinor,
    required this.currency,
    this.style,
    this.showSign = false,
    this.showCode = false,
    this.maxLines = 1,
    this.overflow = TextOverflow.ellipsis,
  });

  final int amountMinor;
  final CurrencyCode currency;
  final TextStyle? style;
  final bool showSign;
  final bool showCode;
  final int maxLines;
  final TextOverflow overflow;

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = (style ?? DefaultTextStyle.of(context).style)
        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        MoneyFormatter.format(
          amountMinor,
          currency,
          showSign: showSign,
          showCode: showCode,
        ),
        style: effectiveStyle,
        maxLines: maxLines,
        overflow: overflow,
      ),
    );
  }
}

/// Side-by-side (or stacked on narrow screens) TRY and USD totals card.
/// Strictly keeps TRY and USD separate — NEVER sums them together.
class CurrencyTotalsPair extends StatelessWidget {
  const CurrencyTotalsPair({
    super.key,
    required this.totals,
    this.label,
    this.tryColor,
    this.usdColor,
    this.showSign = false,
    this.compact = false,
  });

  final CurrencyTotals totals;
  final String? label;
  final Color? tryColor;
  final Color? usdColor;
  final bool showSign;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tryStyle =
        (compact ? theme.textTheme.titleMedium : theme.textTheme.titleLarge)
            ?.copyWith(fontWeight: FontWeight.w800, color: tryColor);
    final usdStyle =
        (compact ? theme.textTheme.titleMedium : theme.textTheme.titleLarge)
            ?.copyWith(fontWeight: FontWeight.w800, color: usdColor);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label != null) ...[
          Text(
            label!,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
        ],
        Row(
          children: [
            Expanded(
              child: _CurrencyBadgeTile(
                code: 'TRY',
                amountMinor: totals.tryMinor,
                currency: CurrencyCode.tryCurrency,
                amountStyle: tryStyle,
                showSign: showSign,
                compact: compact,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _CurrencyBadgeTile(
                code: 'USD',
                amountMinor: totals.usdMinor,
                currency: CurrencyCode.usd,
                amountStyle: usdStyle,
                showSign: showSign,
                compact: compact,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _CurrencyBadgeTile extends StatelessWidget {
  const _CurrencyBadgeTile({
    required this.code,
    required this.amountMinor,
    required this.currency,
    required this.amountStyle,
    required this.showSign,
    required this.compact,
  });

  final String code;
  final int amountMinor;
  final CurrencyCode currency;
  final TextStyle? amountStyle;
  final bool showSign;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsetsDirectional.symmetric(
        horizontal: compact ? 10 : 12,
        vertical: compact ? 8 : 11,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.45,
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            code,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: MoneyText(
              amountMinor: amountMinor,
              currency: currency,
              style: amountStyle,
              showSign: showSign,
            ),
          ),
        ],
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (actionLabel != null && onAction != null)
          TextButton(onPressed: onAction, child: Text(actionLabel!)),
      ],
    );
  }
}

class EmptyStateView extends StatelessWidget {
  const EmptyStateView({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(
                  alpha: 0.5,
                ),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 38, color: theme.colorScheme.primary),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 8),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: onAction,
                icon: const Icon(Icons.add),
                label: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class QuickActionTile extends StatelessWidget {
  const QuickActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.cardTheme.color ?? theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<bool> showConfirmDeleteDialog(
  BuildContext context, {
  String? title,
  String? message,
  String? confirmLabel,
}) async {
  final l10n = AppLocalizations.of(context);
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title ?? l10n.tr('confirmDeleteTitle')),
      content: Text(message ?? l10n.tr('confirmDeleteMessage')),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.tr('cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: WhatMashColors.expenseFor(
              Theme.of(ctx).brightness,
            ),
          ),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmLabel ?? l10n.tr('delete')),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// Maps stored icon string names to Material [IconData].
IconData iconFromName(String name) {
  return switch (name) {
    'home' => Icons.home_rounded,
    'person' => Icons.person_rounded,
    'shopping_bag' => Icons.shopping_bag_rounded,
    'directions_car' => Icons.directions_car_rounded,
    'restaurant' => Icons.restaurant_rounded,
    'receipt_long' => Icons.receipt_long_rounded,
    'local_hospital' => Icons.local_hospital_rounded,
    'school' => Icons.school_rounded,
    'movie' => Icons.movie_rounded,
    'more_horiz' => Icons.more_horiz_rounded,
    'payments' => Icons.payments_rounded,
    'work' => Icons.work_rounded,
    'account_balance_wallet' => Icons.account_balance_wallet_rounded,
    'add_circle_outline' => Icons.add_circle_outline_rounded,
    'account_balance' => Icons.account_balance_rounded,
    'savings' => Icons.savings_rounded,
    'credit_card' => Icons.credit_card_rounded,
    'wallet' => Icons.wallet_rounded,
    'attach_money' => Icons.attach_money_rounded,
    'flight' => Icons.flight_rounded,
    'pets' => Icons.pets_rounded,
    'wifi' => Icons.wifi_rounded,
    'phone_android' => Icons.phone_android_rounded,
    'bolt' => Icons.bolt_rounded,
    'fitness_center' => Icons.fitness_center_rounded,
    'card_giftcard' => Icons.card_giftcard_rounded,
    'code' => Icons.code_rounded,
    'cleaning_services' => Icons.cleaning_services_rounded,
    'menu_book' => Icons.menu_book_rounded,
    'event' => Icons.event_rounded,
    'check_circle' => Icons.check_circle_rounded,
    'checklist' => Icons.checklist_rounded,
    'star' => Icons.star_rounded,
    'lightbulb' => Icons.lightbulb_rounded,
    'palette' => Icons.palette_rounded,
    'music_note' => Icons.music_note_rounded,
    'brush' => Icons.brush_rounded,
    'build' => Icons.build_rounded,
    'laptop' => Icons.laptop_rounded,
    _ => Icons.category_rounded,
  };
}

String localizedCategoryName(Category category, AppLocalizations l10n) {
  if (category.customName != null && category.customName!.trim().isNotEmpty) {
    return category.customName!;
  }
  return l10n.isTurkish ? category.nameTr : category.nameAr;
}
