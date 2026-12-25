import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';

class SecuritySettingsScreen extends ConsumerStatefulWidget {
  const SecuritySettingsScreen({super.key});

  @override
  ConsumerState<SecuritySettingsScreen> createState() =>
      _SecuritySettingsScreenState();
}

class _SecuritySettingsScreenState
    extends ConsumerState<SecuritySettingsScreen> {
  bool _pinEnabled = false;
  bool _biometricEnabled = false;
  bool _biometricAvailable = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    setState(() => _loading = true);
    try {
      final svc = ref.read(appLockServiceProvider);
      final pin = await svc.isPinEnabled();
      final bio = await svc.isBiometricEnabled();
      final avail = await svc.isBiometricAvailable();
      if (!mounted) return;
      setState(() {
        _pinEnabled = pin;
        _biometricEnabled = bio;
        _biometricAvailable = avail;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<String?> _showSetPinDialog() async {
    final l10n = AppLocalizations.of(context);
    final pinController = TextEditingController();
    final confirmController = TextEditingController();
    final formKey = GlobalKey<FormState>();
    final pinRegex = RegExp(r'^[0-9]{4,6}$');

    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('setPin')),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: pinController,
                obscureText: true,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                maxLength: 6,
                decoration: InputDecoration(labelText: l10n.tr('setPin')),
                validator: (val) {
                  if (val == null || !pinRegex.hasMatch(val.trim())) {
                    return l10n.tr('pinMinLength');
                  }
                  return null;
                },
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: confirmController,
                obscureText: true,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                maxLength: 6,
                decoration: InputDecoration(labelText: l10n.tr('confirmPin')),
                validator: (val) {
                  if (val?.trim() != pinController.text.trim()) {
                    return l10n.tr('pinMismatch');
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: Text(l10n.tr('cancel')),
          ),
          FilledButton(
            onPressed: () {
              if (!formKey.currentState!.validate()) return;
              Navigator.of(ctx).pop(pinController.text.trim());
            },
            child: Text(l10n.tr('save')),
          ),
        ],
      ),
    );
    pinController.dispose();
    confirmController.dispose();
    return result;
  }

  Future<bool> _verifyCurrentPinDialog() async {
    final l10n = AppLocalizations.of(context);
    final svc = ref.read(appLockServiceProvider);
    final controller = TextEditingController();
    String? errorText;

    final verified = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.tr('enterPin')),
          content: TextField(
            controller: controller,
            obscureText: true,
            keyboardType: TextInputType.number,
            textDirection: TextDirection.ltr,
            maxLength: 6,
            decoration: InputDecoration(
              labelText: l10n.tr('enterPin'),
              errorText: errorText,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.tr('cancel')),
            ),
            FilledButton(
              onPressed: () async {
                final ok = await svc.verifyPin(controller.text.trim());
                if (!ctx.mounted) return;
                if (ok) {
                  Navigator.of(ctx).pop(true);
                } else {
                  setDialogState(() => errorText = l10n.tr('wrongPin'));
                }
              },
              child: Text(l10n.tr('confirm')),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    return verified ?? false;
  }

  Future<void> _togglePin(bool enable) async {
    final l10n = AppLocalizations.of(context);
    final svc = ref.read(appLockServiceProvider);
    if (enable) {
      final newPin = await _showSetPinDialog();
      if (newPin == null || !mounted) return;
      try {
        await svc.setPin(newPin);
        await _loadState();
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
      } on AppException catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } else {
      final verified = await _verifyCurrentPinDialog();
      if (!verified || !mounted) return;
      await svc.disablePin();
      await _loadState();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    }
  }

  Future<void> _changePin() async {
    final l10n = AppLocalizations.of(context);
    final verified = await _verifyCurrentPinDialog();
    if (!verified || !mounted) return;
    final newPin = await _showSetPinDialog();
    if (newPin == null || !mounted) return;
    try {
      await ref.read(appLockServiceProvider).setPin(newPin);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _toggleBiometric(bool enable) async {
    final l10n = AppLocalizations.of(context);
    final svc = ref.read(appLockServiceProvider);
    if (enable && !_biometricAvailable) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('biometricUnavailable'))));
      return;
    }
    await svc.setBiometricEnabled(enable);
    if (mounted) setState(() => _biometricEnabled = enable);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('securitySettings'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 36),
              children: [
                Card(
                  child: Column(
                    children: [
                      SwitchListTile(
                        secondary: Icon(
                          Icons.pin_outlined,
                          color: theme.colorScheme.primary,
                        ),
                        title: Text(
                          l10n.tr('enablePinLock'),
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Text(l10n.tr('pinMinLength')),
                        value: _pinEnabled,
                        onChanged: _togglePin,
                      ),
                      if (_pinEnabled) ...[
                        const Divider(height: 1),
                        ListTile(
                          leading: Icon(
                            Icons.password_rounded,
                            color: WhatMashColors.transferFor(theme.brightness),
                          ),
                          title: Text(l10n.tr('changePin')),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: _changePin,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Card(
                  child: SwitchListTile(
                    secondary: Icon(
                      Icons.fingerprint_rounded,
                      color: _biometricAvailable
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                    title: Text(
                      l10n.tr('enableBiometric'),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    subtitle: Text(
                      _biometricAvailable
                          ? l10n.tr('unlockWithBiometric')
                          : l10n.tr('biometricUnavailable'),
                    ),
                    value: _pinEnabled && _biometricEnabled,
                    onChanged: _pinEnabled ? _toggleBiometric : null,
                  ),
                ),
              ],
            ),
    );
  }
}
