import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../../services/backup_service.dart';

class BackupRestoreScreen extends ConsumerStatefulWidget {
  const BackupRestoreScreen({super.key});

  @override
  ConsumerState<BackupRestoreScreen> createState() =>
      _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends ConsumerState<BackupRestoreScreen> {
  bool _busy = false;
  bool _hasSafetyBackup = false;
  bool _safetyBackupIsEncrypted = false;

  @override
  void initState() {
    super.initState();
    _checkSafetyBackup();
  }

  Future<void> _checkSafetyBackup() async {
    final file = await ref.read(backupServiceProvider).getSafetyBackupFile();
    if (!mounted) return;
    setState(() {
      _hasSafetyBackup = file != null;
      _safetyBackupIsEncrypted = file != null && file.path.endsWith('.enc');
    });
  }

  Future<String?> _promptPassword({required bool isExport}) async {
    final l10n = AppLocalizations.of(context);
    final controller = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('backupPassword')),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.tr('backupPasswordHint'),
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: controller,
                obscureText: true,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: l10n.tr('backupPassword'),
                ),
                validator: (val) {
                  if (val == null || val.isEmpty) {
                    return l10n.tr('requiredField');
                  }
                  if (isExport && val.length < 6) {
                    return l10n.tr('backupPasswordHint');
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
              Navigator.of(ctx).pop(controller.text);
            },
            child: Text(l10n.tr('confirm')),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _export({required bool encrypted}) async {
    final l10n = AppLocalizations.of(context);
    String? password;
    if (encrypted) {
      password = await _promptPassword(isExport: true);
      if (password == null || !mounted) return;
    }

    setState(() => _busy = true);
    try {
      await ref
          .read(backupServiceProvider)
          .exportToTempFileAndShare(password: password);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('backupExported'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importAndRestore() async {
    final l10n = AppLocalizations.of(context);
    final svc = ref.read(backupServiceProvider);

    setState(() => _busy = true);
    try {
      final raw = await svc.pickBackupFileContent();
      if (raw == null || !mounted) return;

      var isEncrypted = false;
      try {
        final dynamic parsed = jsonDecode(raw.trim());
        if (parsed is Map &&
            parsed['format']?.toString() == BackupService.encryptedFormat) {
          isEncrypted = true;
        }
      } catch (_) {
        // Let validateAndDecodeBackup throw the proper error message.
      }

      String? password;
      if (isEncrypted) {
        setState(() => _busy = false);
        password = await _promptPassword(isExport: false);
        if (password == null || !mounted) return;
        setState(() => _busy = true);
      }

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.tr('confirmOverwriteTitle')),
          content: Text(l10n.tr('confirmOverwriteBody')),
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
              child: Text(l10n.tr('restore')),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      File? safetyFile;
      try {
        final docsDir = await getApplicationDocumentsDirectory();
        safetyFile = File(
          p.join(docsDir.path, BackupService.safetyBackupFileName),
        );
      } catch (_) {}

      await svc.restoreFromRawString(
        raw,
        password: password,
        safetyBackupFile: safetyFile,
      );
      await _checkSafetyBackup();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('backupRestored'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreSafety() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('confirmOverwriteTitle')),
        content: Text(l10n.tr('confirmOverwriteBody')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.tr('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.tr('restore')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await ref.read(backupServiceProvider).restoreSafetyBackup();
      await _checkSafetyBackup();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('backupRestored'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteSafety() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('confirmDeleteTitle')),
        content: Text(l10n.tr('confirmDeleteMessage')),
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
            child: Text(l10n.tr('delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await ref.read(backupServiceProvider).deleteSafetyBackup();
      await _checkSafetyBackup();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } on AppException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('backupAndRestore'))),
      body: ListView(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 36),
        children: [
          // Encryption Transparency Note
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: theme.colorScheme.primary.withValues(alpha: 0.25),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.security_rounded,
                  color: theme.colorScheme.primary,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l10n.tr('backupEncryptionNote'),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          if (_busy) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 14),
          ],

          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _export(encrypted: true),
                    icon: const Icon(Icons.enhanced_encryption_outlined),
                    label: Text(l10n.tr('exportEncryptedBackup')),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _export(encrypted: false),
                    icon: const Icon(Icons.upload_file_outlined),
                    label: Text(l10n.tr('exportPlainBackup')),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    onPressed: _busy ? null : _importAndRestore,
                    icon: const Icon(Icons.download_outlined),
                    label: Text(l10n.tr('importBackup')),
                  ),
                  if (_hasSafetyBackup) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(
                          _safetyBackupIsEncrypted
                              ? Icons.lock_outline_rounded
                              : Icons.warning_amber_rounded,
                          size: 16,
                          color: _safetyBackupIsEncrypted
                              ? theme.colorScheme.primary
                              : WhatMashColors.expenseFor(theme.brightness),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _safetyBackupIsEncrypted
                                ? (l10n.isTurkish
                                      ? 'Güvenlik yedeği şifreli (AES-256-GCM)'
                                      : 'نسخة الأمان مشفرة (AES-256-GCM)')
                                : (l10n.isTurkish
                                      ? 'Eski düz metin güvenlik yedeği (.json)'
                                      : 'نسخة أمان قديمة غير مشفرة (.json)'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: _safetyBackupIsEncrypted
                                  ? theme.colorScheme.primary
                                  : WhatMashColors.expenseFor(theme.brightness),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: l10n.tr('delete'),
                          visualDensity: VisualDensity.compact,
                          onPressed: _busy ? null : _deleteSafety,
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 20,
                            color: WhatMashColors.expenseFor(theme.brightness),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _restoreSafety,
                      icon: const Icon(Icons.restore_rounded),
                      label: Text(l10n.tr('restoreSafetyBackup')),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
