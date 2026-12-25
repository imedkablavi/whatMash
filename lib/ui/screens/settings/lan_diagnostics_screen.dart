import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../../services/lan_diagnostic_service.dart';

class LanDiagnosticsScreen extends ConsumerStatefulWidget {
  const LanDiagnosticsScreen({super.key});

  @override
  ConsumerState<LanDiagnosticsScreen> createState() =>
      _LanDiagnosticsScreenState();
}

class _LanDiagnosticsScreenState extends ConsumerState<LanDiagnosticsScreen> {
  bool _includeRedactedSamples = false;
  bool _isBusy = false;
  String? _errorMessage;
  late final Stream<List<DiagnosticSessionLog>> _logsStream;

  @override
  void initState() {
    super.initState();
    _logsStream = ref
        .read(lanDiagnosticServiceProvider)
        .watchRecentLogs(limit: 50);
  }

  Future<void> _startSession() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _errorMessage = null;
    });
    try {
      final service = ref.read(lanDiagnosticServiceProvider);
      final scopes = _includeRedactedSamples
          ? const <String>{
              LanDiagnosticService.scopeIncludeRedactedImportSamples,
            }
          : const <String>{};
      await service.startSession(optInScopes: scopes);
    } catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      final msg = '${l10n.tr('error')}: $e';
      setState(() => _errorMessage = msg);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  Future<void> _stopSession() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _errorMessage = null;
    });
    try {
      await ref.read(lanDiagnosticServiceProvider).revokeSession();
    } catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      final msg = '${l10n.tr('error')}: $e';
      setState(() => _errorMessage = msg);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  Future<void> _copyToClipboard(String value) async {
    if (value.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(l10n.tr('copiedToClipboard')),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final service = ref.watch(lanDiagnosticServiceProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('lanDiagnosticsTitle'))),
      body: ValueListenableBuilder<DiagnosticSessionInfo?>(
        valueListenable: service.sessionNotifier,
        builder: (context, session, _) {
          final isActive = session != null && session.isActive;
          return ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 32),
            children: [
              _SecurityBanner(note: l10n.tr('diagnosticSecurityNote')),
              const SizedBox(height: 14),
              if (_errorMessage != null) ...[
                _ErrorBanner(message: _errorMessage!),
                const SizedBox(height: 14),
              ],
              _SessionControlCard(
                isActive: isActive,
                isBusy: _isBusy,
                includeRedactedSamples: isActive
                    ? session.optInScopes.contains(
                        LanDiagnosticService.scopeIncludeRedactedImportSamples,
                      )
                    : _includeRedactedSamples,
                onToggleSamples: isActive
                    ? null
                    : (value) {
                        setState(() => _includeRedactedSamples = value);
                      },
                onStart: _startSession,
                onStop: _stopSession,
                session: session,
              ),
              if (isActive) ...[
                const SizedBox(height: 14),
                _ActiveSessionDetailsCard(
                  session: session,
                  onCopy: _copyToClipboard,
                ),
              ],
              const SizedBox(height: 20),
              Text(
                l10n.tr('sessionAuditLog'),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              _AuditLogSection(logsStream: _logsStream),
            ],
          );
        },
      ),
    );
  }
}

class _SecurityBanner extends StatelessWidget {
  const _SecurityBanner({required this.note});

  final String note;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark
        ? colorScheme.primaryContainer.withValues(alpha: 0.45)
        : colorScheme.primaryContainer.withValues(alpha: 0.65);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.primary.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.shield_outlined, color: colorScheme.primary, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              note,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.onPrimaryContainer,
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.error.withValues(alpha: 0.45)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.error_outline_rounded,
            color: colorScheme.onErrorContainer,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.onErrorContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SessionControlCard extends StatelessWidget {
  const _SessionControlCard({
    required this.isActive,
    required this.isBusy,
    required this.includeRedactedSamples,
    required this.onToggleSamples,
    required this.onStart,
    required this.onStop,
    required this.session,
  });

  final bool isActive;
  final bool isBusy;
  final bool includeRedactedSamples;
  final ValueChanged<bool>? onToggleSamples;
  final VoidCallback onStart;
  final VoidCallback onStop;
  final DiagnosticSessionInfo? session;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final activeColor = WhatMashColors.incomeFor(theme.brightness);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: isActive
                        ? activeColor.withValues(alpha: 0.14)
                        : colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: isActive
                          ? activeColor.withValues(alpha: 0.45)
                          : colorScheme.outlineVariant,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: isActive
                              ? activeColor
                              : colorScheme.onSurfaceVariant,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        l10n.tr(
                          isActive ? 'diagnosticActive' : 'diagnosticInactive',
                        ),
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: isActive
                              ? activeColor
                              : colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                if (isActive && session != null)
                  _SessionCountdownChip(expiresAt: session!.expiresAt),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              l10n.tr('lanDiagnosticsSubtitle'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Material(
              color: colorScheme.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: SwitchListTile.adaptive(
                value: includeRedactedSamples,
                onChanged: isBusy ? null : onToggleSamples,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 2,
                ),
                title: Text(
                  l10n.tr('optInRedactedSamples'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  l10n.tr(includeRedactedSamples ? 'enabled' : 'disabled'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (!isActive)
              FilledButton.icon(
                onPressed: isBusy ? null : onStart,
                icon: isBusy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow_rounded),
                label: Text(l10n.tr('startDiagnosticSession')),
              )
            else
              FilledButton.icon(
                onPressed: isBusy ? null : onStop,
                style: FilledButton.styleFrom(
                  backgroundColor: colorScheme.error,
                  foregroundColor: colorScheme.onError,
                ),
                icon: isBusy
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colorScheme.onError,
                        ),
                      )
                    : const Icon(Icons.stop_circle_outlined),
                label: Text(l10n.tr('stopDiagnosticSession')),
              ),
          ],
        ),
      ),
    );
  }
}

class _SessionCountdownChip extends StatefulWidget {
  const _SessionCountdownChip({required this.expiresAt});

  final DateTime expiresAt;

  @override
  State<_SessionCountdownChip> createState() => _SessionCountdownChipState();
}

class _SessionCountdownChipState extends State<_SessionCountdownChip> {
  Timer? _timer;
  Duration _remaining = Duration.zero;

  @override
  void initState() {
    super.initState();
    _remaining = _computeRemaining();
    _startTimerIfNeeded();
  }

  @override
  void didUpdateWidget(covariant _SessionCountdownChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expiresAt != widget.expiresAt) {
      _remaining = _computeRemaining();
      if (_remaining == Duration.zero) {
        _timer?.cancel();
        _timer = null;
      } else {
        _startTimerIfNeeded();
      }
    }
  }

  Duration _computeRemaining() {
    final diff = widget.expiresAt.toUtc().difference(DateTime.now().toUtc());
    return diff.isNegative ? Duration.zero : diff;
  }

  void _startTimerIfNeeded() {
    if (_remaining == Duration.zero || _timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _recompute();
    });
  }

  void _recompute() {
    final next = _computeRemaining();
    setState(() => _remaining = next);
    if (next == Duration.zero) {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final totalSeconds = _remaining.inSeconds;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final formatted = hours > 0
        ? '${hours.toString().padLeft(2, '0')}:'
              '${minutes.toString().padLeft(2, '0')}:'
              '${seconds.toString().padLeft(2, '0')}'
        : '${minutes.toString().padLeft(2, '0')}:'
              '${seconds.toString().padLeft(2, '0')}';

    final isLow = totalSeconds <= 120;
    final tint = isLow
        ? WhatMashColors.debtFor(theme.brightness)
        : theme.colorScheme.primary;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.timer_outlined, size: 14, color: tint),
          const SizedBox(width: 4),
          Text(
            '${l10n.tr('sessionExpiresIn')}: ',
            style: theme.textTheme.labelSmall?.copyWith(
              color: tint,
              fontWeight: FontWeight.w600,
            ),
          ),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              formatted,
              style: theme.textTheme.labelMedium?.copyWith(
                color: tint,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActiveSessionDetailsCard extends StatelessWidget {
  const _ActiveSessionDetailsCard({
    required this.session,
    required this.onCopy,
  });

  final DiagnosticSessionInfo session;
  final Future<void> Function(String value) onCopy;

  String _shortenFingerprint(String fp) {
    final clean = fp.trim();
    if (clean.length <= 20) return clean;
    return '${clean.substring(0, 12)}…${clean.substring(clean.length - 8)}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final endpoint = '${session.host}:${session.port}';
    final hasSecret = session.pairingSecret.isNotEmpty;
    final hasUri = session.pairingUri.isNotEmpty;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CopyableValueRow(
              icon: Icons.wifi_tethering_rounded,
              label: 'LAN HTTPS (Host:Port)',
              displayValue: endpoint,
              copyValue: endpoint,
              onCopy: onCopy,
            ),
            const Divider(height: 20),
            _CopyableValueRow(
              icon: Icons.fingerprint_rounded,
              label: 'TLS Cert SHA-256',
              displayValue: _shortenFingerprint(session.certFingerprintSha256),
              secondaryValue: session.certFingerprintSha256,
              copyValue: session.certFingerprintSha256,
              onCopy: onCopy,
            ),
            const Divider(height: 20),
            _CopyableValueRow(
              icon: Icons.key_rounded,
              label: l10n.tr('pairingSecret'),
              displayValue: hasSecret ? session.pairingSecret : '—',
              copyValue: hasSecret ? session.pairingSecret : '',
              onCopy: onCopy,
              enabled: hasSecret,
              emphasize: hasSecret,
            ),
            const Divider(height: 20),
            _CopyableValueRow(
              icon: Icons.link_rounded,
              label: l10n.tr('pairingUri'),
              displayValue: hasUri ? session.pairingUri : '—',
              copyValue: hasUri ? session.pairingUri : '',
              onCopy: onCopy,
              enabled: hasUri,
              maxLines: 3,
            ),
            const Divider(height: 20),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.devices_rounded,
                  size: 18,
                  color: session.isPaired
                      ? WhatMashColors.incomeFor(theme.brightness)
                      : colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.tr('connectedClient'),
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Directionality(
                        textDirection: session.connectedClientInfo != null
                            ? TextDirection.ltr
                            : Directionality.of(context),
                        child: Text(
                          session.connectedClientInfo ?? l10n.tr('none'),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: session.isPaired
                                ? WhatMashColors.incomeFor(theme.brightness)
                                : colorScheme.onSurface,
                          ),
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
    );
  }
}

class _CopyableValueRow extends StatelessWidget {
  const _CopyableValueRow({
    required this.icon,
    required this.label,
    required this.displayValue,
    required this.copyValue,
    required this.onCopy,
    this.secondaryValue,
    this.enabled = true,
    this.emphasize = false,
    this.maxLines = 2,
  });

  final IconData icon;
  final String label;
  final String displayValue;
  final String? secondaryValue;
  final String copyValue;
  final Future<void> Function(String value) onCopy;
  final bool enabled;
  final bool emphasize;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          icon,
          size: 18,
          color: emphasize ? colorScheme.primary : colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: emphasize
                    ? const EdgeInsets.symmetric(horizontal: 10, vertical: 8)
                    : EdgeInsets.zero,
                decoration: emphasize
                    ? BoxDecoration(
                        color: colorScheme.primaryContainer.withValues(
                          alpha: 0.45,
                        ),
                        borderRadius: BorderRadius.circular(10),
                      )
                    : null,
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: SelectableText(
                    displayValue,
                    maxLines: maxLines,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      fontWeight: emphasize ? FontWeight.w800 : FontWeight.w600,
                      color: enabled
                          ? colorScheme.onSurface
                          : colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              if (secondaryValue != null && secondaryValue!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: SelectableText(
                    secondaryValue!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontFamily: 'monospace',
                      fontSize: 10.5,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (enabled && copyValue.isNotEmpty)
          IconButton(
            tooltip: l10n.tr('copiedToClipboard'),
            icon: const Icon(Icons.copy_rounded, size: 18),
            onPressed: () => onCopy(copyValue),
          ),
      ],
    );
  }
}

class _AuditLogSection extends StatelessWidget {
  const _AuditLogSection({required this.logsStream});

  final Stream<List<DiagnosticSessionLog>> logsStream;

  IconData _iconForEvent(String eventType) {
    return switch (eventType) {
      'session_started' => Icons.play_circle_outline_rounded,
      'client_paired' => Icons.verified_user_outlined,
      'tool_called' => Icons.build_circle_outlined,
      'stopped_by_user' ||
      'revoked_by_user' ||
      'expired' ||
      'service_disposed' => Icons.stop_circle_outlined,
      'unauthorized_access' ||
      'unauthorized_write_attempt' ||
      'forbidden_tool_request' ||
      'pairing_rejected' => Icons.gpp_bad_outlined,
      'rate_limited' => Icons.speed_rounded,
      _ => Icons.receipt_long_outlined,
    };
  }

  Color _colorForEvent(String eventType, ThemeData theme) {
    final brightness = theme.brightness;
    return switch (eventType) {
      'session_started' ||
      'client_paired' => WhatMashColors.incomeFor(brightness),
      'tool_called' => theme.colorScheme.primary,
      'unauthorized_access' ||
      'unauthorized_write_attempt' ||
      'forbidden_tool_request' ||
      'pairing_rejected' => WhatMashColors.expenseFor(brightness),
      'rate_limited' || 'expired' => WhatMashColors.debtFor(brightness),
      _ => theme.colorScheme.onSurfaceVariant,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dateFmt = intl.DateFormat('yyyy-MM-dd HH:mm:ss');

    return StreamBuilder<List<DiagnosticSessionLog>>(
      stream: logsStream,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _ErrorBanner(
            message: '${l10n.tr('error')}: ${snapshot.error}',
          );
        }
        if (!snapshot.hasData) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Text(l10n.tr('loading')),
                ],
              ),
            ),
          );
        }

        final logs = snapshot.data!;
        if (logs.isEmpty) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Icon(
                    Icons.history_toggle_off_rounded,
                    size: 32,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.tr('empty'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        return Card(
          child: ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: logs.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final log = logs[index];
              final color = _colorForEvent(log.eventType, theme);
              final timestamp = dateFmt.format(log.createdAt.toLocal());

              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        _iconForEvent(log.eventType),
                        size: 18,
                        color: color,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Directionality(
                                  textDirection: TextDirection.ltr,
                                  child: Text(
                                    log.eventType,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontFamily: 'monospace',
                                      fontWeight: FontWeight.w700,
                                      color: color,
                                    ),
                                  ),
                                ),
                              ),
                              Directionality(
                                textDirection: TextDirection.ltr,
                                child: Text(
                                  timestamp,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (log.toolName != null &&
                              log.toolName!.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Directionality(
                              textDirection: TextDirection.ltr,
                              child: Text(
                                log.toolName!,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontFamily: 'monospace',
                                  fontWeight: FontWeight.w600,
                                  color: colorScheme.onSurface,
                                ),
                              ),
                            ),
                          ],
                          if (log.clientInfo != null &&
                              log.clientInfo!.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Directionality(
                              textDirection: TextDirection.ltr,
                              child: Text(
                                log.clientInfo!,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}
