import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../../services/bank_monitoring_service.dart';
import '../../widgets/common_widgets.dart';

class BankMonitoringScreen extends ConsumerStatefulWidget {
  const BankMonitoringScreen({super.key});

  @override
  ConsumerState<BankMonitoringScreen> createState() =>
      _BankMonitoringScreenState();
}

class _BankMonitoringScreenState extends ConsumerState<BankMonitoringScreen> {
  bool _smsEnabled = false;
  bool _notifEnabled = false;
  bool _notifListenerGranted = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    setState(() => _loading = true);
    try {
      final svc = ref.read(bankMonitoringServiceProvider);
      final bridge = ref.read(nativeBridgeProvider);
      final sms = await svc.isSmsMonitoringEnabled();
      final notif = await svc.isNotificationMonitoringEnabled();
      final listener = await bridge.isNotificationListenerEnabled();
      if (!mounted) return;
      setState(() {
        _smsEnabled = sms;
        _notifEnabled = notif;
        _notifListenerGranted = listener;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleSms(bool enable) async {
    final l10n = AppLocalizations.of(context);
    final svc = ref.read(bankMonitoringServiceProvider);
    final bridge = ref.read(nativeBridgeProvider);

    if (!enable) {
      await svc.setSmsMonitoringEnabled(false);
      if (mounted) setState(() => _smsEnabled = false);
      return;
    }

    // Show pre-permission explanation BEFORE requesting SMS permission
    final agreed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('smsPermissionHintTitle')),
        content: Text(l10n.tr('smsPermissionHintBody')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.tr('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.tr('confirm')),
          ),
        ],
      ),
    );
    if (agreed != true || !mounted) return;

    final granted = await bridge.requestSmsPermission();
    if (!mounted) return;
    if (!granted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('permissionDenied'))));
      return;
    }

    await svc.setSmsMonitoringEnabled(true);
    if (mounted) setState(() => _smsEnabled = true);
  }

  Future<void> _toggleNotification(bool enable) async {
    final svc = ref.read(bankMonitoringServiceProvider);
    await svc.setNotificationMonitoringEnabled(enable);
    if (mounted) setState(() => _notifEnabled = enable);
  }

  Future<void> _openListenerSettings() async {
    await ref.read(nativeBridgeProvider).openNotificationListenerSettings();
    await _loadState();
  }

  Future<void> _addPreset(BankSenderPreset preset) async {
    final l10n = AppLocalizations.of(context);
    final existing = await ref.read(bankMonitoringServiceProvider).getSenders();
    final alreadyExists = existing.any(
      (s) =>
          s.sourceType == preset.sourceType &&
          s.senderIdentifier.toLowerCase() ==
              preset.senderIdentifier.toLowerCase(),
    );
    if (alreadyExists) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.isTurkish ? 'Bu kural zaten ekli' : 'هذه القاعدة مضافة بالفعل',
          ),
        ),
      );
      return;
    }

    await ref
        .read(bankMonitoringServiceProvider)
        .addSender(
          sourceType: preset.sourceType,
          senderName: preset.senderName,
          senderIdentifier: preset.senderIdentifier,
          isEnabled: true,
        );
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
  }

  Future<void> _openRuleForm({MonitoredBankSender? existing}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _SenderRuleSheet(existing: existing),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final sendersAsync = ref.watch(monitoredSendersProvider);
    final pendingCount = ref
        .watch(pendingSuggestionsProvider)
        .maybeWhen(data: (list) => list.length, orElse: () => 0);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('bankMonitoring'))),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'bank_monitoring_fab',
        onPressed: () => _openRuleForm(),
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.tr('addSenderRule')),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadState,
              child: ListView(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 96),
                children: [
                  // Privacy-First Card
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer.withValues(
                        alpha: 0.45,
                      ),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: theme.colorScheme.primary.withValues(
                          alpha: 0.28,
                        ),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                l10n.tr('monitoringPrivacyTitle'),
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          l10n.tr('monitoringPrivacyBody'),
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Pending Suggestions Banner
                  Card(
                    clipBehavior: Clip.antiAlias,
                    color: pendingCount > 0
                        ? WhatMashColors.debtFor(
                            brightness,
                          ).withValues(alpha: 0.14)
                        : null,
                    child: ListTile(
                      leading: Badge(
                        isLabelVisible: pendingCount > 0,
                        label: Text('$pendingCount'),
                        child: Icon(
                          Icons.inbox_outlined,
                          color: pendingCount > 0
                              ? WhatMashColors.debtFor(brightness)
                              : theme.colorScheme.primary,
                        ),
                      ),
                      title: Text(
                        l10n.tr('pendingSuggestions'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        pendingCount > 0
                            ? l10n.trParams('pendingSuggestionsBanner', {
                                'count': '$pendingCount',
                              })
                            : l10n.tr('noPendingSuggestions'),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => context.push('/settings/monitoring/pending'),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // SMS Monitoring Card
                  Card(
                    child: SwitchListTile(
                      title: Text(
                        l10n.tr('smsMonitoring'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(l10n.tr('smsMonitoringSubtitle')),
                      value: _smsEnabled,
                      onChanged: _toggleSms,
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Notification Listener Card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              l10n.tr('notificationMonitoring'),
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: Text(
                              l10n.tr('notificationMonitoringSubtitle'),
                            ),
                            value: _notifEnabled,
                            onChanged: _toggleNotification,
                          ),
                          const Divider(height: 16),
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsetsDirectional.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      (_notifListenerGranted
                                              ? WhatMashColors.incomeFor(
                                                  brightness,
                                                )
                                              : WhatMashColors.debtFor(
                                                  brightness,
                                                ))
                                          .withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Text(
                                  _notifListenerGranted
                                      ? l10n.tr('permissionGranted')
                                      : l10n.tr('permissionDenied'),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: _notifListenerGranted
                                        ? WhatMashColors.incomeFor(brightness)
                                        : WhatMashColors.debtFor(brightness),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 40),
                                  ),
                                  onPressed: _openListenerSettings,
                                  icon: const Icon(
                                    Icons.settings_outlined,
                                    size: 16,
                                  ),
                                  label: Text(
                                    l10n.tr('notificationAccessOpen'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest
                                  .withValues(alpha: 0.5),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.info_outline_rounded,
                                  size: 16,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    l10n.tr('restrictedSettingsHint'),
                                    style: theme.textTheme.labelSmall,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),

                  // Quick Presets
                  SectionHeader(title: l10n.tr('quickPresets')),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: BankMonitoringService.presets.map((preset) {
                      return ActionChip(
                        avatar: Icon(
                          preset.sourceType == 'sms'
                              ? Icons.sms_outlined
                              : Icons.notifications_outlined,
                          size: 16,
                        ),
                        label: Text(preset.senderName),
                        onPressed: () => _addPreset(preset),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 18),

                  // Sender Rules List
                  SectionHeader(title: l10n.tr('senderRules')),
                  const SizedBox(height: 8),
                  sendersAsync.when(
                    loading: () => const LinearProgressIndicator(),
                    error: (err, _) => Text('${l10n.tr('error')}: $err'),
                    data: (senders) {
                      if (senders.isEmpty) {
                        return Card(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Center(child: Text(l10n.tr('empty'))),
                          ),
                        );
                      }
                      return Column(
                        children: senders.map((rule) {
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Card(
                              child: ListTile(
                                leading: Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.primaryContainer
                                        .withValues(alpha: 0.55),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(
                                    rule.sourceType == 'sms'
                                        ? Icons.sms_outlined
                                        : Icons.notifications_outlined,
                                    size: 18,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                title: Text(
                                  rule.senderName,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle: Text(
                                  '${rule.sourceType.toUpperCase()} • ${rule.senderIdentifier}',
                                  textDirection: TextDirection.ltr,
                                  style: theme.textTheme.labelSmall,
                                ),
                                onTap: () => _openRuleForm(existing: rule),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Switch(
                                      value: rule.isEnabled,
                                      onChanged: (v) {
                                        ref
                                            .read(bankMonitoringServiceProvider)
                                            .updateSender(
                                              id: rule.id,
                                              isEnabled: v,
                                            );
                                      },
                                    ),
                                    IconButton(
                                      icon: Icon(
                                        Icons.delete_outline_rounded,
                                        color: WhatMashColors.expenseFor(
                                          brightness,
                                        ),
                                        size: 20,
                                      ),
                                      onPressed: () async {
                                        final ok =
                                            await showConfirmDeleteDialog(
                                              context,
                                            );
                                        if (!ok) return;
                                        await ref
                                            .read(bankMonitoringServiceProvider)
                                            .deleteSender(rule.id);
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      );
                    },
                  ),
                ],
              ),
            ),
    );
  }
}

class _SenderRuleSheet extends ConsumerStatefulWidget {
  const _SenderRuleSheet({this.existing});

  final MonitoredBankSender? existing;

  @override
  ConsumerState<_SenderRuleSheet> createState() => _SenderRuleSheetState();
}

class _SenderRuleSheetState extends ConsumerState<_SenderRuleSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _identifierController;
  late String _sourceType;
  int? _bankId;
  int? _accountId;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameController = TextEditingController(text: e?.senderName ?? '');
    _identifierController = TextEditingController(
      text: e?.senderIdentifier ?? '',
    );
    _sourceType = e?.sourceType ?? 'sms';
    _bankId = e?.bankId;
    _accountId = e?.accountId;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _identifierController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final svc = ref.read(bankMonitoringServiceProvider);
      if (widget.existing == null) {
        await svc.addSender(
          sourceType: _sourceType,
          senderName: _nameController.text.trim(),
          senderIdentifier: _identifierController.text.trim(),
          bankId: _bankId,
          accountId: _accountId,
          isEnabled: true,
        );
      } else {
        await svc.updateSender(
          id: widget.existing!.id,
          senderName: _nameController.text.trim(),
          senderIdentifier: _identifierController.text.trim(),
          bankId: _bankId,
          clearBankId: _bankId == null,
          accountId: _accountId,
          clearAccountId: _accountId == null,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop();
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
    final banksAsync = ref.watch(banksProvider);
    final accountsAsync = ref.watch(activeAccountsWithBalancesProvider);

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
                l10n.tr('addSenderRule'),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              if (widget.existing == null) ...[
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'sms', label: Text('SMS')),
                    ButtonSegment(
                      value: 'notification',
                      label: Text('Notification'),
                    ),
                  ],
                  selected: {_sourceType},
                  onSelectionChanged: (sel) =>
                      setState(() => _sourceType = sel.first),
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                controller: _nameController,
                decoration: InputDecoration(labelText: l10n.tr('senderName')),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? l10n.tr('requiredField')
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _identifierController,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: l10n.tr('senderIdentifier'),
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? l10n.tr('requiredField')
                    : null,
              ),
              const SizedBox(height: 12),
              banksAsync.when(
                loading: () => const SizedBox.shrink(),
                error: (_, _) => const SizedBox.shrink(),
                data: (banks) => DropdownButtonFormField<int?>(
                  initialValue: banks.any((b) => b.id == _bankId)
                      ? _bankId
                      : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: '${l10n.tr('bank')} (${l10n.tr('optional')})',
                  ),
                  items: [
                    DropdownMenuItem<int?>(
                      value: null,
                      child: Text(l10n.tr('none')),
                    ),
                    ...banks.map(
                      (b) => DropdownMenuItem<int?>(
                        value: b.id,
                        child: Text(b.name),
                      ),
                    ),
                  ],
                  onChanged: (v) => setState(() {
                    _bankId = v;
                    _accountId = null;
                  }),
                ),
              ),
              const SizedBox(height: 12),
              accountsAsync.when(
                loading: () => const SizedBox.shrink(),
                error: (_, _) => const SizedBox.shrink(),
                data: (accounts) {
                  final filtered = _bankId == null
                      ? accounts
                      : accounts.where((a) => a.bank.id == _bankId).toList();
                  return DropdownButtonFormField<int?>(
                    initialValue:
                        filtered.any((a) => a.account.id == _accountId)
                        ? _accountId
                        : null,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText:
                          '${l10n.tr('linkedAccount')} (${l10n.tr('optional')})',
                    ),
                    items: [
                      DropdownMenuItem<int?>(
                        value: null,
                        child: Text(l10n.tr('none')),
                      ),
                      ...filtered.map(
                        (a) => DropdownMenuItem<int?>(
                          value: a.account.id,
                          child: Text(
                            '${a.bank.name} — ${a.account.name} (${a.currency.code})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                    onChanged: (v) => setState(() => _accountId = v),
                  );
                },
              ),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(l10n.tr('save')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
