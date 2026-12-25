import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../core/errors/diagnostic_error.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/updates/update_models.dart';
import '../../../providers/app_providers.dart';
import '../../../services/lan_update_service.dart';
import '../../widgets/diagnostic_error_card.dart';

class DeveloperUpdatesScreen extends ConsumerStatefulWidget {
  const DeveloperUpdatesScreen({super.key});

  @override
  ConsumerState<DeveloperUpdatesScreen> createState() =>
      _DeveloperUpdatesScreenState();
}

class _DeveloperUpdatesScreenState
    extends ConsumerState<DeveloperUpdatesScreen> {
  final _serverController = TextEditingController();
  final _certPinController = TextEditingController();
  String? _manualInputError;
  bool _hydratedControllers = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(lanUpdateServiceProvider).refreshEnvironmentStatus();
    });
  }

  @override
  void dispose() {
    _serverController.dispose();
    _certPinController.dispose();
    super.dispose();
  }

  void _syncControllersIfNeeded(LanUpdateSettings settings) {
    if (_hydratedControllers) return;
    _hydratedControllers = true;
    if (settings.hasManualServer) {
      final scheme = settings.manualUseHttp ? 'http' : 'https';
      final host = settings.manualHost!.trim();
      final formattedHost = host.contains(':') && !host.startsWith('[')
          ? '[$host]'
          : host;
      _serverController.text =
          '$scheme://$formattedHost:${settings.manualPort}';
    }
    if (settings.manualCertPinSha256 != null) {
      _certPinController.text = settings.manualCertPinSha256!;
    }
  }

  Future<void> _saveManualServer() async {
    final l10n = AppLocalizations.of(context);
    final raw = _serverController.text.trim();
    final parsed = LanAddressValidator.parseManualEndpoint(raw);
    if (parsed == null) {
      setState(() {
        _manualInputError = l10n.tr('manualServerHint');
      });
      return;
    }

    final pinRaw = _certPinController.text.trim();
    final normalizedPin = pinRaw
        .replaceAll(':', '')
        .replaceAll(' ', '')
        .toLowerCase();
    if (normalizedPin.isNotEmpty &&
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(normalizedPin)) {
      setState(() {
        _manualInputError = 'SHA-256 must be 64 hex characters';
      });
      return;
    }

    setState(() => _manualInputError = null);

    final service = ref.read(lanUpdateServiceProvider);
    final updated = service.state.settings.copyWith(
      manualHost: parsed.host,
      manualPort: parsed.port,
      manualUseHttp: parsed.useHttp,
      manualCertPinSha256: normalizedPin.isEmpty ? null : normalizedPin,
      clearManualCertPin: normalizedPin.isEmpty,
    );
    await service.saveSettings(updated);

    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.tr('save'))));
  }

  Future<void> _clearManualServer() async {
    setState(() {
      _serverController.clear();
      _certPinController.clear();
      _manualInputError = null;
    });
    final service = ref.read(lanUpdateServiceProvider);
    await service.saveSettings(
      service.state.settings.copyWith(clearManualServer: true),
    );
  }

  String _stageText(AppLocalizations l10n, UpdateStage stage) {
    return switch (stage) {
      UpdateStage.idle => l10n.tr('stageIdle'),
      UpdateStage.discovering => l10n.tr('stageDiscovering'),
      UpdateStage.checking => l10n.tr('stageChecking'),
      UpdateStage.upToDate => l10n.tr('stageUpToDate'),
      UpdateStage.available => l10n.tr('stageAvailable'),
      UpdateStage.downloading => l10n.tr('stageDownloading'),
      UpdateStage.verifying => l10n.tr('stageVerifying'),
      UpdateStage.readyToInstall => l10n.tr('stageReadyToInstall'),
      UpdateStage.installing => l10n.tr('stageInstalling'),
      UpdateStage.installed => l10n.tr('stageInstalled'),
      UpdateStage.cancelled => l10n.tr('stageCancelled'),
      UpdateStage.error => l10n.tr('stageError'),
    };
  }

  String _discoveryText(AppLocalizations l10n, String? status) {
    return switch (status) {
      'discovering' => l10n.tr('stageDiscovering'),
      'found' => l10n.tr('stageAvailable'),
      'manual_fallback' => l10n.tr('manualServerFallback'),
      'not_found' => l10n.tr('serverNotFound'),
      'wifi_required' => l10n.tr('wifiRequiredNotice'),
      _ => l10n.tr('stageIdle'),
    };
  }

  String _formatDate(
    BuildContext context,
    AppLocalizations l10n,
    DateTime? value,
  ) {
    if (value == null) return l10n.tr('neverLabel');
    final locale = Localizations.localeOf(context).languageCode;
    return DateFormat('yyyy-MM-dd HH:mm', locale).format(value.toLocal());
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Color _stageColor(ThemeData theme, UpdateStage stage) {
    return switch (stage) {
      UpdateStage.installed ||
      UpdateStage.upToDate ||
      UpdateStage.readyToInstall => WhatMashColors.incomeFor(theme.brightness),
      UpdateStage.available ||
      UpdateStage.downloading ||
      UpdateStage.verifying ||
      UpdateStage.installing ||
      UpdateStage.discovering ||
      UpdateStage.checking => theme.colorScheme.primary,
      UpdateStage.cancelled => WhatMashColors.debtFor(theme.brightness),
      UpdateStage.error => WhatMashColors.expenseFor(theme.brightness),
      UpdateStage.idle => theme.colorScheme.onSurfaceVariant,
    };
  }

  AppDiagnosticError _resolveDiagnosticError(LanUpdateState updateState) {
    final existing = updateState.diagnosticError;
    if (existing != null) return existing;

    final rawCode = updateState.errorCode?.trim();
    final numeric = rawCode != null ? int.tryParse(rawCode) : null;
    if (numeric != null) {
      return PackageInstallerStatusMapper.fromNativeStatus(
        numeric,
        nativeMessage: updateState.errorMessage,
        phase: 'install',
        sessionId: updateState.activeInstallSessionId,
        attemptId: updateState.activeInstallAttemptId,
      );
    }

    final semanticCode = switch (rawCode) {
      'wifi_required' => WhatMashErrorCodes.updateWifiRequired,
      'server_not_found' => WhatMashErrorCodes.updateServerNotFound,
      'tls_pin_failed' => WhatMashErrorCodes.updateTlsPinFailed,
      'invalid_manifest' => WhatMashErrorCodes.updateManifestInvalid,
      'invalid_signature' => WhatMashErrorCodes.updateManifestSignatureInvalid,
      'downgrade_rejected' => WhatMashErrorCodes.updateDowngradeRejected,
      'replay_rejected' => WhatMashErrorCodes.updateReplayRejected,
      'sha256_mismatch' => WhatMashErrorCodes.updateDownloadHashMismatch,
      'signing_cert_mismatch' =>
        WhatMashErrorCodes.updateSigningCertificateMismatch,
      'install_version_mismatch' =>
        WhatMashErrorCodes.updatePostInstallVersionMismatch,
      'db_integrity_failed' || 'db_integrity_error' =>
        WhatMashErrorCodes.updatePostInstallDatabaseIntegrityFailed,
      'install_cancelled' => WhatMashErrorCodes.updateInstallUserCancelled,
      'insufficient_storage' => WhatMashErrorCodes.updateInstallStorageFailure,
      _ => WhatMashErrorCodes.updateInstallFailed,
    };

    final isCritical =
        semanticCode == WhatMashErrorCodes.updateTlsPinFailed ||
        semanticCode == WhatMashErrorCodes.updateManifestSignatureInvalid ||
        semanticCode == WhatMashErrorCodes.updateDowngradeRejected ||
        semanticCode == WhatMashErrorCodes.updateReplayRejected ||
        semanticCode == WhatMashErrorCodes.updateSigningCertificateMismatch ||
        semanticCode ==
            WhatMashErrorCodes.updatePostInstallDatabaseIntegrityFailed;

    return AppDiagnosticError.create(
      stateCode: updateState.stage.name,
      errorCode: semanticCode,
      domain: ErrorDomain.update,
      phase: 'update',
      retryable: !isCritical,
      severity: isCritical
          ? ErrorSeverity.critical
          : (updateState.stage == UpdateStage.cancelled
                ? ErrorSeverity.warning
                : ErrorSeverity.recoverable),
      technicalCause:
          updateState.errorMessage ?? 'Update operation did not complete.',
      contextDetails: {
        if (rawCode != null && rawCode.isNotEmpty && rawCode != semanticCode)
          'reasonCode': rawCode,
      },
    );
  }

  VoidCallback? _buildRetryCallback({
    required LanUpdateService service,
    required LanUpdateState updateState,
    required AppDiagnosticError diagnostic,
    required bool isEnabled,
  }) {
    if (!isEnabled || !diagnostic.retryable || updateState.isBusy) return null;

    final manifest = updateState.availableManifest;
    final hasApk =
        updateState.downloadedApkPath != null &&
        updateState.downloadedApkPath!.isNotEmpty;
    final errCode = diagnostic.errorCode;

    final isInstallPhaseError =
        errCode == WhatMashErrorCodes.updateInstallTimeout ||
        errCode == WhatMashErrorCodes.updateInstallUserCancelled ||
        errCode == WhatMashErrorCodes.updateInstallFailed ||
        errCode == WhatMashErrorCodes.updateInstallBlocked ||
        errCode == WhatMashErrorCodes.updateInstallStorageFailure ||
        errCode == WhatMashErrorCodes.updateInstallPermissionDenied ||
        errCode == WhatMashErrorCodes.updatePostInstallVersionMismatch;

    if (hasApk && manifest != null && isInstallPhaseError) {
      return () => service.prepareAndInstallUpdate();
    }

    if (manifest != null &&
        errCode != WhatMashErrorCodes.updateServerNotFound &&
        errCode != WhatMashErrorCodes.updateManifestSignatureInvalid &&
        errCode != WhatMashErrorCodes.updateDowngradeRejected &&
        errCode != WhatMashErrorCodes.updateReplayRejected &&
        errCode != WhatMashErrorCodes.updateTlsPinFailed) {
      return () => service.downloadAndVerifyUpdate(manifest);
    }

    return () => service.checkForUpdate(isManual: true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final updateState = ref.watch(lanUpdateStateProvider);
    final service = ref.read(lanUpdateServiceProvider);
    final settings = updateState.settings;
    _syncControllersIfNeeded(settings);

    final isLanDev = settings.channel == UpdateChannel.lanDev;
    final isEnabled = settings.channel != UpdateChannel.disabled;
    final serverDisplay =
        updateState.discoveredServer?.baseUrl ??
        settings.manualBaseUrl ??
        l10n.tr('neverLabel');

    final installedVersion = updateState.installedInfo != null
        ? '${updateState.installedInfo!.versionName}+${updateState.installedInfo!.versionCode}'
        : '—';
    final availableVersion = updateState.availableManifest != null
        ? '${updateState.availableManifest!.versionName}+${updateState.availableManifest!.versionCode}'
        : '—';

    final stageColor = _stageColor(theme, updateState.stage);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('developerUpdates'))),
      body: ListView(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 36),
        children: [
          // Developer Mode + Privacy Banner
          Card(
            color: WhatMashColors.debtFor(
              theme.brightness,
            ).withValues(alpha: 0.1),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: WhatMashColors.debtFor(theme.brightness),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          l10n.tr('developerModeBadge'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          l10n.tr('developerUpdatesSubtitle'),
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.tr('developerUpdatesPrivacyNote'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // Wi-Fi Warning Banner
          if (!updateState.isOnWifi) ...[
            Card(
              color: theme.colorScheme.errorContainer.withValues(alpha: 0.45),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Icon(
                      Icons.wifi_off_rounded,
                      color: theme.colorScheme.error,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l10n.tr('wifiRequiredNotice'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
          ],

          // Permission Cards
          if (updateState.needsLocalNetworkPermission) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.lan_outlined,
                          color: WhatMashColors.debtFor(theme.brightness),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            l10n.tr('requestLocalNetworkPermission'),
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        onPressed: () =>
                            service.requestLocalNetworkPermission(),
                        icon: const Icon(Icons.security_rounded),
                        label: Text(l10n.tr('requestLocalNetworkPermission')),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
          ],

          if (updateState.needsInstallPermission) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.install_mobile_rounded,
                          color: WhatMashColors.debtFor(theme.brightness),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            l10n.tr('openInstallPermissionSettings'),
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      l10n.tr('autoInstallDisclaimer'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        onPressed: () => service.openUnknownSourcesSettings(),
                        icon: const Icon(Icons.settings_rounded),
                        label: Text(l10n.tr('openInstallPermissionSettings')),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
          ],

          // Channel & Toggles Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      l10n.tr('enableLanUpdates'),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    value: isEnabled,
                    onChanged: (enabled) {
                      service.saveSettings(
                        settings.copyWith(
                          channel: enabled
                              ? UpdateChannel.lanDev
                              : UpdateChannel.disabled,
                        ),
                      );
                    },
                  ),
                  const Divider(height: 16),
                  Text(
                    l10n.tr('updateChannel'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<UpdateChannel>(
                      segments: [
                        ButtonSegment(
                          value: UpdateChannel.lanDev,
                          label: Text(
                            l10n.tr('channelLanDev'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        ButtonSegment(
                          value: UpdateChannel.manual,
                          label: Text(
                            l10n.tr('channelManual'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        ButtonSegment(
                          value: UpdateChannel.disabled,
                          label: Text(
                            l10n.tr('channelDisabled'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      selected: {settings.channel},
                      onSelectionChanged: (sel) {
                        final nextChannel = sel.first;
                        service.saveSettings(
                          settings.copyWith(
                            channel: nextChannel,
                            autoCheckOnOpen: nextChannel == UpdateChannel.lanDev
                                ? settings.autoCheckOnOpen
                                : false,
                            autoDownloadOnWifi:
                                nextChannel == UpdateChannel.lanDev
                                ? settings.autoDownloadOnWifi
                                : false,
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    switch (settings.channel) {
                      UpdateChannel.lanDev => l10n.tr('channelLanDevHint'),
                      UpdateChannel.manual => l10n.tr('channelManualHint'),
                      UpdateChannel.disabled => l10n.tr('channelDisabledHint'),
                    },
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const Divider(height: 20),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.tr('autoCheckOnOpen')),
                    value: settings.autoCheckOnOpen,
                    onChanged: isLanDev
                        ? (val) => service.saveSettings(
                            settings.copyWith(autoCheckOnOpen: val),
                          )
                        : null,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.tr('autoDownloadOnWifi')),
                    subtitle: Text(
                      l10n.tr('autoInstallDisclaimer'),
                      style: theme.textTheme.bodySmall,
                    ),
                    value: settings.autoDownloadOnWifi,
                    onChanged: isLanDev
                        ? (val) => service.saveSettings(
                            settings.copyWith(autoDownloadOnWifi: val),
                          )
                        : null,
                  ),
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.verified_user_outlined,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.tr('preUpdateBackupNote'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // Status & Actions Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.system_update_rounded, color: stageColor),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _stageText(l10n, updateState.stage),
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: stageColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (updateState.stage == UpdateStage.downloading ||
                      updateState.stage == UpdateStage.verifying ||
                      updateState.stage == UpdateStage.discovering ||
                      updateState.stage == UpdateStage.checking ||
                      updateState.stage == UpdateStage.installing) ...[
                    const SizedBox(height: 10),
                    LinearProgressIndicator(
                      value: updateState.stage == UpdateStage.downloading
                          ? updateState.progress
                          : null,
                    ),
                    if (updateState.stage == UpdateStage.downloading &&
                        updateState.totalBytes > 0) ...[
                      const SizedBox(height: 6),
                      Text(
                        '${_formatBytes(updateState.bytesReceived)} / ${_formatBytes(updateState.totalBytes)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                  if (updateState.stage == UpdateStage.installing &&
                      updateState.pendingUserAction) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        12,
                        8,
                        12,
                        8,
                      ),
                      decoration: BoxDecoration(
                        color: WhatMashColors.debtFor(
                          theme.brightness,
                        ).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: WhatMashColors.debtFor(
                            theme.brightness,
                          ).withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.touch_app_rounded,
                            size: 18,
                            color: WhatMashColors.debtFor(theme.brightness),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l10n.isTurkish
                                  ? 'Devam etmek için Android onay penceresinde kurulumu onaylayın.'
                                  : 'يرجى تأكيد التثبيت في نافذة نظام Android للمتابعة.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: (!isEnabled || updateState.isBusy)
                          ? null
                          : () => service.checkForUpdate(isManual: true),
                      icon: const Icon(Icons.refresh_rounded),
                      label: Text(l10n.tr('checkForUpdateNow')),
                    ),
                  ),
                  if (updateState.stage == UpdateStage.available &&
                      updateState.availableManifest != null) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        onPressed: updateState.isBusy
                            ? null
                            : () => service.downloadAndVerifyUpdate(
                                updateState.availableManifest!,
                              ),
                        icon: const Icon(Icons.download_rounded),
                        label: Text(l10n.tr('downloadUpdate')),
                      ),
                    ),
                  ],
                  if ((updateState.stage == UpdateStage.readyToInstall ||
                          updateState.stage == UpdateStage.cancelled) &&
                      updateState.downloadedApkPath != null) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: WhatMashColors.incomeFor(
                            theme.brightness,
                          ),
                        ),
                        onPressed: updateState.isBusy
                            ? null
                            : () => service.prepareAndInstallUpdate(),
                        icon: const Icon(Icons.install_mobile_rounded),
                        label: Text(l10n.tr('installUpdate')),
                      ),
                    ),
                  ],
                  if (updateState.stage == UpdateStage.downloading) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => service.cancelActiveDownload(),
                        icon: const Icon(Icons.close_rounded),
                        label: Text(l10n.tr('cancel')),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (updateState.stage == UpdateStage.error ||
              updateState.diagnosticError != null) ...[
            const SizedBox(height: 14),
            Builder(
              builder: (context) {
                final diagnostic = _resolveDiagnosticError(updateState);
                final retryCallback = _buildRetryCallback(
                  service: service,
                  updateState: updateState,
                  diagnostic: diagnostic,
                  isEnabled: isEnabled,
                );
                return DiagnosticErrorCard(
                  error: diagnostic,
                  onRetry: retryCallback,
                  retryLabel: l10n.tr('retryUpdate'),
                  versionDetails: {
                    if (updateState.installedInfo != null)
                      (l10n.isTurkish ? 'Yüklü Sürüm' : 'الإصدار المثبّت'):
                          installedVersion,
                    if (updateState.availableManifest != null)
                      (l10n.isTurkish ? 'Mevcut Sürüm' : 'الإصدار المتاح'):
                          availableVersion,
                    (l10n.isTurkish ? 'Kanal' : 'القناة'):
                        settings.channel.wireValue,
                  },
                );
              },
            ),
          ],
          const SizedBox(height: 14),

          // Versions & History Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoRow(
                    label: l10n.tr('installedVersion'),
                    value: installedVersion,
                  ),
                  const Divider(height: 16),
                  _InfoRow(
                    label: l10n.tr('availableVersion'),
                    value: availableVersion,
                  ),
                  if (updateState.availableManifest != null &&
                      updateState.availableManifest!.changelog.isNotEmpty) ...[
                    const Divider(height: 16),
                    Text(
                      l10n.tr('updateChangelog'),
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      updateState.availableManifest!.changelog,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  const Divider(height: 16),
                  _InfoRow(
                    label: l10n.tr('lastSuccessfulCheck'),
                    value: _formatDate(
                      context,
                      l10n,
                      updateState.lastCheckedAt ?? settings.lastCheckedAt,
                    ),
                  ),
                  const Divider(height: 16),
                  _InfoRow(
                    label: l10n.tr('lastSuccessfulInstall'),
                    value: _formatDate(
                      context,
                      l10n,
                      updateState.lastInstalledAt ?? settings.lastInstalledAt,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // Discovery & Manual Fallback Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoRow(
                    label: l10n.tr('discoveryStatus'),
                    value: _discoveryText(l10n, updateState.discoveryStatus),
                  ),
                  const Divider(height: 16),
                  _InfoRow(
                    label: l10n.tr('serverAddress'),
                    value: serverDisplay,
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: (!isEnabled || updateState.isBusy)
                          ? null
                          : () => service.discoverServer(),
                      icon: const Icon(Icons.radar_rounded),
                      label: Text(l10n.tr('discoverServer')),
                    ),
                  ),
                  const Divider(height: 24),
                  Text(
                    l10n.tr('manualServerFallback'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _serverController,
                    keyboardType: TextInputType.url,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      hintText: l10n.tr('manualServerHint'),
                      errorText: _manualInputError,
                      prefixIcon: const Icon(Icons.dns_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _certPinController,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                      labelText: 'TLS Cert Pin (SHA-256 hex, optional)',
                      prefixIcon: Icon(Icons.fingerprint_rounded),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonal(
                          onPressed: _saveManualServer,
                          child: Text(l10n.tr('saveServerFallback')),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _clearManualServer,
                          child: Text(l10n.tr('clearServerFallback')),
                        ),
                      ),
                    ],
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

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}
