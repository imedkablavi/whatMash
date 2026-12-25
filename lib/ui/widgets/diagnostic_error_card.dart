import 'package:flutter/material.dart';

import '../../core/errors/diagnostic_error.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';

/// Material 3 card that presents an [AppDiagnosticError] with localized AR/TR
/// guidance, severity/operation chips, safe retry controls, and an expandable
/// sanitized technical diagnostics section.
class DiagnosticErrorCard extends StatelessWidget {
  const DiagnosticErrorCard({
    super.key,
    required this.error,
    this.onRetry,
    this.retryLabel,
    this.versionDetails = const {},
  });

  final AppDiagnosticError error;
  final VoidCallback? onRetry;
  final String? retryLabel;
  final Map<String, String> versionDetails;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final isTurkish = l10n.isTurkish;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final localized = WhatMashErrorLocalizer.localize(
      error,
      isTurkish: isTurkish,
    );
    final severityLabel = WhatMashErrorLocalizer.severityLabel(
      error.severity,
      isTurkish: isTurkish,
    );

    final accentColor = _accentColorFor(
      error.severity,
      colorScheme: colorScheme,
      isDark: isDark,
    );
    final severityIcon = _iconFor(error.severity);
    final containerTint = accentColor.withValues(alpha: isDark ? 0.14 : 0.08);
    final borderColor = accentColor.withValues(alpha: isDark ? 0.42 : 0.28);

    final safeContext = DiagnosticSanitizer.sanitizeContext(
      error.contextDetails,
    );
    final safeVersions = DiagnosticSanitizer.sanitizeContext(versionDetails);
    final safeNativeMessage = DiagnosticSanitizer.sanitizeNullable(
      error.nativeStatusMessage,
    );
    final safeErrorCode = DiagnosticSanitizer.sanitize(error.errorCode);
    final safeStateCode = DiagnosticSanitizer.sanitize(error.stateCode);
    final safePhase = DiagnosticSanitizer.sanitize(error.phase);
    final safeDiagnosticId = DiagnosticSanitizer.sanitize(error.diagnosticId);
    final occurredAtIso = error.occurredAt.toUtc().toIso8601String();

    final retryStatusText = error.retryable
        ? (isTurkish ? 'Yeniden denenebilir' : 'قابل لإعادة المحاولة')
        : (isTurkish ? 'Manuel işlem gerekir' : 'يتطلب تدخلاً يدوياً');

    final defaultRetryLabel = isTurkish ? 'Yeniden Dene' : 'إعادة المحاولة';
    final recoveryTitle = isTurkish ? 'Önerilen Çözüm' : 'الإجراء المقترح';
    final techSectionTitle = isTurkish
        ? 'Teknik Tanılama'
        : 'التفاصيل التقنية للتشخيص';

    final mergedNativeStatus = _formatNativeStatus(
      error.nativeStatusCode,
      error.nativeStatusName,
    );

    return Card(
      margin: EdgeInsets.zero,
      color: containerTint,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header: Severity icon + localized title + domain/severity chips
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsetsDirectional.all(8),
                      decoration: BoxDecoration(
                        color: accentColor.withValues(
                          alpha: isDark ? 0.24 : 0.14,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(severityIcon, color: accentColor, size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            localized.title,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              _MetaChip(
                                icon: Icons.layers_outlined,
                                label: localized.operationLabel,
                                color: colorScheme.primary,
                                isDark: isDark,
                              ),
                              _MetaChip(
                                icon: severityIcon,
                                label: severityLabel,
                                color: accentColor,
                                isDark: isDark,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Explanation
                Text(
                  localized.explanation,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 12),

                // Recommended recovery action box
                Container(
                  width: double.infinity,
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 12, 10),
                  decoration: BoxDecoration(
                    color: colorScheme.surface.withValues(
                      alpha: isDark ? 0.55 : 0.78,
                    ),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.tips_and_updates_outlined,
                        size: 18,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              recoveryTitle,
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: colorScheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              localized.recoveryAction,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Retryability status + optional retry button
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          error.retryable
                              ? Icons.refresh_rounded
                              : Icons.pan_tool_alt_outlined,
                          size: 16,
                          color: error.retryable
                              ? WhatMashColors.incomeFor(theme.brightness)
                              : accentColor,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          retryStatusText,
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    if (error.retryable && onRetry != null)
                      FilledButton.icon(
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(retryLabel ?? defaultRetryLabel),
                      ),
                  ],
                ),
              ],
            ),
          ),

          // Divider + expandable sanitized technical diagnostics
          Divider(height: 1, color: borderColor),
          Theme(
            data: theme.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: const EdgeInsetsDirectional.symmetric(
                horizontal: 16,
              ),
              childrenPadding: const EdgeInsetsDirectional.fromSTEB(
                16,
                0,
                16,
                16,
              ),
              leading: Icon(
                Icons.troubleshoot_outlined,
                size: 20,
                color: colorScheme.onSurfaceVariant,
              ),
              title: Text(
                techSectionTitle,
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface,
                ),
              ),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _DiagnosticRow(
                  label: isTurkish ? 'Hata Kodu' : 'رمز الخطأ',
                  value: safeErrorCode,
                ),
                _DiagnosticRow(
                  label: isTurkish ? 'Aşama (Durum Kodu)' : 'المرحلة (الحالة)',
                  value: safeStateCode,
                ),
                if (mergedNativeStatus != null)
                  _DiagnosticRow(
                    label: isTurkish ? 'Yerel Durum' : 'حالة النظام',
                    value: mergedNativeStatus,
                  ),
                if (safeNativeMessage != null)
                  _DiagnosticRow(
                    label: isTurkish ? 'Yerel Mesaj' : 'رسالة النظام',
                    value: safeNativeMessage,
                    preserveNaturalDirection: true,
                  ),
                _DiagnosticRow(
                  label: isTurkish ? 'İşlem Fazı' : 'طور العملية',
                  value: safePhase,
                ),
                _DiagnosticRow(
                  label: isTurkish ? 'Tanılama Kimliği' : 'معرّف التشخيص',
                  value: safeDiagnosticId,
                  selectable: true,
                ),
                _DiagnosticRow(
                  label: isTurkish ? 'Zaman (UTC)' : 'الوقت (UTC)',
                  value: occurredAtIso,
                ),
                if (safeVersions.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  _SectionSubheader(
                    label: isTurkish ? 'Sürüm Bilgileri' : 'تفاصيل الإصدار',
                  ),
                  for (final entry in safeVersions.entries)
                    _DiagnosticRow(label: entry.key, value: entry.value),
                ],
                if (safeContext.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  _SectionSubheader(
                    label: isTurkish ? 'Ek Bağlam' : 'تفاصيل إضافية',
                  ),
                  for (final entry in safeContext.entries)
                    _DiagnosticRow(label: entry.key, value: entry.value),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String? _formatNativeStatus(int? code, String? name) {
    final safeName = DiagnosticSanitizer.sanitizeNullable(name);
    if (code == null && safeName == null) return null;
    if (code != null && safeName != null) return '$code ($safeName)';
    if (code != null) return code.toString();
    return safeName;
  }

  static Color _accentColorFor(
    ErrorSeverity severity, {
    required ColorScheme colorScheme,
    required bool isDark,
  }) {
    final brightness = isDark ? Brightness.dark : Brightness.light;
    return switch (severity) {
      ErrorSeverity.info => colorScheme.primary,
      ErrorSeverity.warning => WhatMashColors.debtFor(brightness),
      ErrorSeverity.recoverable => WhatMashColors.debtFor(brightness),
      ErrorSeverity.critical => WhatMashColors.expenseFor(brightness),
    };
  }

  static IconData _iconFor(ErrorSeverity severity) {
    return switch (severity) {
      ErrorSeverity.info => Icons.info_outline_rounded,
      ErrorSeverity.warning => Icons.warning_amber_rounded,
      ErrorSeverity.recoverable => Icons.error_outline_rounded,
      ErrorSeverity.critical => Icons.gpp_bad_outlined,
    };
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.isDark,
  });

  final IconData icon;
  final String label;
  final Color color;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(8, 3, 8, 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.20 : 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: color.withValues(alpha: isDark ? 0.42 : 0.28),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionSubheader extends StatelessWidget {
  const _SectionSubheader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 4, bottom: 4),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

class _DiagnosticRow extends StatelessWidget {
  const _DiagnosticRow({
    required this.label,
    required this.value,
    this.selectable = false,
    this.preserveNaturalDirection = false,
  });

  final String label;
  final String value;
  final bool selectable;
  final bool preserveNaturalDirection;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final valueStyle = theme.textTheme.bodySmall?.copyWith(
      fontFamily: preserveNaturalDirection ? null : 'monospace',
      fontWeight: selectable ? FontWeight.w700 : FontWeight.w500,
      color: colorScheme.onSurface,
    );

    final valueWidget = selectable
        ? SelectableText(
            value,
            textDirection: preserveNaturalDirection ? null : TextDirection.ltr,
            style: valueStyle,
          )
        : Text(
            value,
            textDirection: preserveNaturalDirection ? null : TextDirection.ltr,
            style: valueStyle,
          );

    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 128,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: valueWidget,
            ),
          ),
        ],
      ),
    );
  }
}
