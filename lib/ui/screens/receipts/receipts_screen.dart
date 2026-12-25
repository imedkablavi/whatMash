import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../../services/receipt_service.dart';
import '../../widgets/common_widgets.dart';

enum _LinkFilter { all, linked, unlinked }

class ReceiptsScreen extends ConsumerStatefulWidget {
  const ReceiptsScreen({super.key});

  @override
  ConsumerState<ReceiptsScreen> createState() => _ReceiptsScreenState();
}

class _ReceiptsScreenState extends ConsumerState<ReceiptsScreen> {
  int? _categoryFilter;
  _LinkFilter _linkFilter = _LinkFilter.all;
  int _storageBytes = 0;
  bool _loadingStorage = true;
  bool _busy = false;
  final Map<int, ReceiptIntegrityStatus> _integrityStatus = {};
  final Set<int> _verifyingIds = {};
  final Map<String, Future<File?>> _fileFutureCache = {};

  @override
  void initState() {
    super.initState();
    _refreshStorageUsage();
  }

  Future<void> _refreshStorageUsage() async {
    if (mounted) {
      setState(() => _loadingStorage = true);
    }
    try {
      final bytes = await ref
          .read(receiptServiceProvider)
          .getStorageUsageBytes();
      if (!mounted) return;
      setState(() {
        _storageBytes = bytes;
        _loadingStorage = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingStorage = false);
    }
  }

  Future<void> _capturePhoto() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final capturedPath = await ref
          .read(nativeBridgeProvider)
          .captureReceiptPhoto();
      if (capturedPath == null || capturedPath.trim().isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                l10n.isArabic
                    ? 'تم إلغاء التصوير أو الكاميرا غير متاحة'
                    : 'Fotoğraf çekimi iptal edildi veya kamera kullanılamıyor',
              ),
            ),
          );
        }
        return;
      }
      await ref
          .read(receiptServiceProvider)
          .attachFromFile(
            sourceFile: File(capturedPath),
            categoryId: _categoryFilter,
            receiptDate: DateTime.now(),
          );
      await _refreshStorageUsage();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFile() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'pdf'],
      );
      if (picked == null || picked.files.isEmpty) return;

      final file = picked.files.first;
      final service = ref.read(receiptServiceProvider);
      if (file.path != null && file.path!.isNotEmpty) {
        await service.attachFromFile(
          sourceFile: File(file.path!),
          categoryId: _categoryFilter,
          receiptDate: DateTime.now(),
        );
      } else if (file.bytes != null && file.bytes!.isNotEmpty) {
        await service.attachFromBytes(
          bytes: file.bytes!,
          originalFileName: file.name,
          categoryId: _categoryFilter,
          receiptDate: DateTime.now(),
        );
      } else {
        return;
      }
      await _refreshStorageUsage();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cleanOrphans() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final count = await ref.read(receiptServiceProvider).cleanOrphanFiles();
      await _refreshStorageUsage();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${l10n.tr('orphansCleaned')} ($count)')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verifyIntegrity(ReceiptAttachment receipt) async {
    if (_verifyingIds.contains(receipt.id)) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _verifyingIds.add(receipt.id));
    try {
      final status = await ref
          .read(receiptServiceProvider)
          .verifyIntegrity(receipt.id);
      if (!mounted) return;
      setState(() {
        _integrityStatus[receipt.id] = status;
        _verifyingIds.remove(receipt.id);
      });
      final label = _integrityLabel(status, l10n);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${receipt.fileName}: $label')));
    } catch (e) {
      if (!mounted) return;
      setState(() => _verifyingIds.remove(receipt.id));
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<void> _deleteReceipt(ReceiptAttachment receipt) async {
    final l10n = AppLocalizations.of(context);
    final isLinked = receipt.transactionId != null;

    final confirmed = isLinked
        ? await showConfirmDeleteDialog(
            context,
            title: l10n.tr('confirmDeleteTitle'),
            message: l10n.tr('linkedReceiptDeleteWarning'),
            confirmLabel: l10n.tr('delete'),
          )
        : await showConfirmDeleteDialog(context);

    if (!confirmed || !mounted) return;

    try {
      await ref
          .read(receiptServiceProvider)
          .deleteReceipt(receipt.id, confirmLinkedDeletion: isLinked);
      _integrityStatus.remove(receipt.id);
      _fileFutureCache.removeWhere((k, _) => k.startsWith('${receipt.id}:'));
      await _refreshStorageUsage();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${l10n.tr('error')}: $e')));
    }
  }

  Future<File?> _resolvePreviewFile(ReceiptAttachment receipt) {
    final key =
        '${receipt.id}:${receipt.thumbnailRelativePath ?? ''}:${receipt.relativePath}';
    return _fileFutureCache.putIfAbsent(key, () async {
      final service = ref.read(receiptServiceProvider);
      try {
        final thumb = await service.resolveThumbnailFile(receipt);
        if (thumb != null && await thumb.exists()) {
          return thumb;
        }
        final main = await service.resolveFile(receipt);
        if (await main.exists()) {
          return main;
        }
      } catch (_) {}
      return null;
    });
  }

  void _showAddOptionsSheet() {
    final l10n = AppLocalizations.of(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: Text(l10n.tr('capturePhoto')),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _capturePhoto();
              },
            ),
            ListTile(
              leading: const Icon(Icons.upload_file_rounded),
              title: Text(l10n.tr('importReceiptFile')),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _importFile();
              },
            ),
          ],
        ),
      ),
    );
  }

  String _integrityLabel(ReceiptIntegrityStatus status, AppLocalizations l10n) {
    return switch (status) {
      ReceiptIntegrityStatus.valid => l10n.tr('integrityValid'),
      ReceiptIntegrityStatus.missing => l10n.tr('integrityMissing'),
      ReceiptIntegrityStatus.corrupted => l10n.tr('integrityCorrupted'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final receiptsAsync = ref.watch(receiptsProvider);
    final categories =
        ref.watch(allCategoriesProvider).valueOrNull ?? const <Category>[];
    final categoryMap = {for (final c in categories) c.id: c};
    final activeCategories = categories.where((c) => !c.isArchived).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('receiptsTitle')),
        actions: [
          IconButton(
            tooltip: l10n.tr('capturePhoto'),
            icon: const Icon(Icons.camera_alt_outlined),
            onPressed: _busy ? null : _capturePhoto,
          ),
          IconButton(
            tooltip: l10n.tr('importReceiptFile'),
            icon: const Icon(Icons.upload_file_rounded),
            onPressed: _busy ? null : _importFile,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'fab_receipts_add',
        onPressed: _busy ? null : _showAddOptionsSheet,
        icon: _busy
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.add_a_photo_outlined),
        label: Text(l10n.tr('attachReceipt')),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          _fileFutureCache.clear();
          ref.invalidate(receiptsProvider);
          await _refreshStorageUsage();
        },
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
              sliver: SliverList.list(
                children: [
                  _EncryptionDisclosureBanner(
                    text: l10n.tr('receiptsEncryptionNote'),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primaryContainer
                                  .withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              Icons.folder_outlined,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l10n.tr('storageUsage'),
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Directionality(
                                  textDirection: TextDirection.ltr,
                                  child: Text(
                                    _loadingStorage
                                        ? '...'
                                        : _formatBytes(_storageBytes),
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _busy ? null : _cleanOrphans,
                            icon: const Icon(
                              Icons.cleaning_services_outlined,
                              size: 18,
                            ),
                            label: Text(l10n.tr('cleanOrphans')),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          label: Text(l10n.tr('all')),
                          selected: _linkFilter == _LinkFilter.all,
                          onSelected: (_) =>
                              setState(() => _linkFilter = _LinkFilter.all),
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: Text(l10n.isArabic ? 'مرتبط' : 'Bağlı'),
                          selected: _linkFilter == _LinkFilter.linked,
                          onSelected: (_) =>
                              setState(() => _linkFilter = _LinkFilter.linked),
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: Text(l10n.tr('unlinked')),
                          selected: _linkFilter == _LinkFilter.unlinked,
                          onSelected: (_) => setState(
                            () => _linkFilter = _LinkFilter.unlinked,
                          ),
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  ),
                  if (activeCategories.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          FilterChip(
                            label: Text(l10n.tr('allCategories')),
                            selected: _categoryFilter == null,
                            onSelected: (_) =>
                                setState(() => _categoryFilter = null),
                            visualDensity: VisualDensity.compact,
                          ),
                          for (final cat in activeCategories) ...[
                            const SizedBox(width: 8),
                            FilterChip(
                              label: Text(localizedCategoryName(cat, l10n)),
                              selected: _categoryFilter == cat.id,
                              onSelected: (selected) => setState(() {
                                _categoryFilter = selected ? cat.id : null;
                              }),
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                ],
              ),
            ),
            receiptsAsync.when(
              loading: () => const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (err, _) => SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyStateView(
                  icon: Icons.error_outline_rounded,
                  title: l10n.tr('error'),
                  subtitle: '$err',
                ),
              ),
              data: (rows) {
                final filtered = rows.where((r) {
                  if (_categoryFilter != null &&
                      r.categoryId != _categoryFilter) {
                    return false;
                  }
                  if (_linkFilter == _LinkFilter.linked &&
                      r.transactionId == null) {
                    return false;
                  }
                  if (_linkFilter == _LinkFilter.unlinked &&
                      r.transactionId != null) {
                    return false;
                  }
                  return true;
                }).toList();

                if (filtered.isEmpty) {
                  return SliverFillRemaining(
                    hasScrollBody: false,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(bottom: 72),
                      child: EmptyStateView(
                        icon: Icons.receipt_long_rounded,
                        title: l10n.tr('noReceiptsYet'),
                        actionLabel: l10n.tr('importReceiptFile'),
                        onAction: _importFile,
                      ),
                    ),
                  );
                }

                return SliverPadding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 96),
                  sliver: SliverList.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final receipt = filtered[index];
                      final category = receipt.categoryId != null
                          ? categoryMap[receipt.categoryId!]
                          : null;
                      final status = _integrityStatus[receipt.id];
                      final verifying = _verifyingIds.contains(receipt.id);

                      return _ReceiptCard(
                        receipt: receipt,
                        category: category,
                        integrityStatus: status,
                        verifying: verifying,
                        previewFuture: _isPdf(receipt)
                            ? null
                            : _resolvePreviewFile(receipt),
                        onVerify: () => _verifyIntegrity(receipt),
                        onDelete: () => _deleteReceipt(receipt),
                        l10n: l10n,
                        brightness: b,
                      );
                    },
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  static bool _isPdf(ReceiptAttachment r) {
    return r.mimeType.toLowerCase() == 'application/pdf' ||
        r.fileName.toLowerCase().endsWith('.pdf');
  }
}

class _EncryptionDisclosureBanner extends StatelessWidget {
  const _EncryptionDisclosureBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final amber = WhatMashColors.debtFor(theme.brightness);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 12,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: amber.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: amber.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, size: 20, color: amber),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReceiptCard extends StatelessWidget {
  const _ReceiptCard({
    required this.receipt,
    required this.category,
    required this.integrityStatus,
    required this.verifying,
    required this.previewFuture,
    required this.onVerify,
    required this.onDelete,
    required this.l10n,
    required this.brightness,
  });

  final ReceiptAttachment receipt;
  final Category? category;
  final ReceiptIntegrityStatus? integrityStatus;
  final bool verifying;
  final Future<File?>? previewFuture;
  final VoidCallback onVerify;
  final VoidCallback onDelete;
  final AppLocalizations l10n;
  final Brightness brightness;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final df = intl.DateFormat('dd/MM/yyyy');
    final effectiveDate = receipt.receiptDate ?? receipt.createdAt;
    final isPdf =
        receipt.mimeType.toLowerCase() == 'application/pdf' ||
        receipt.fileName.toLowerCase().endsWith('.pdf');
    final isLinked = receipt.transactionId != null;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 68,
                    height: 68,
                    child: isPdf
                        ? Container(
                            color: WhatMashColors.expenseFor(
                              brightness,
                            ).withValues(alpha: 0.12),
                            child: Icon(
                              Icons.picture_as_pdf_rounded,
                              color: WhatMashColors.expenseFor(brightness),
                              size: 32,
                            ),
                          )
                        : FutureBuilder<File?>(
                            future: previewFuture,
                            builder: (context, snapshot) {
                              final file = snapshot.data;
                              if (file == null) {
                                return Container(
                                  color:
                                      theme.colorScheme.surfaceContainerHighest,
                                  child: Icon(
                                    snapshot.connectionState ==
                                            ConnectionState.waiting
                                        ? Icons.image_outlined
                                        : Icons.broken_image_outlined,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                );
                              }
                              return Image.file(
                                file,
                                cacheWidth: 240,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => Container(
                                  color:
                                      theme.colorScheme.surfaceContainerHighest,
                                  child: Icon(
                                    Icons.broken_image_outlined,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        receipt.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              _formatBytes(receipt.fileSizeBytes),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          Text(
                            ' · ',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              df.format(effectiveDate),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          _SmallBadge(
                            label: isLinked
                                ? '${l10n.isArabic ? 'مرتبط' : 'Bağlı'} #${receipt.transactionId}'
                                : l10n.tr('unlinked'),
                            color: isLinked
                                ? WhatMashColors.transferFor(brightness)
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                          if (category != null)
                            _SmallBadge(
                              label: localizedCategoryName(category!, l10n),
                              color: theme.colorScheme.primary,
                            ),
                          if (integrityStatus != null)
                            _SmallBadge(
                              label: switch (integrityStatus!) {
                                ReceiptIntegrityStatus.valid => l10n.tr(
                                  'integrityValid',
                                ),
                                ReceiptIntegrityStatus.missing => l10n.tr(
                                  'integrityMissing',
                                ),
                                ReceiptIntegrityStatus.corrupted => l10n.tr(
                                  'integrityCorrupted',
                                ),
                              },
                              color: switch (integrityStatus!) {
                                ReceiptIntegrityStatus.valid =>
                                  WhatMashColors.incomeFor(brightness),
                                ReceiptIntegrityStatus.missing =>
                                  WhatMashColors.debtFor(brightness),
                                ReceiptIntegrityStatus.corrupted =>
                                  WhatMashColors.expenseFor(brightness),
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (receipt.notes != null && receipt.notes!.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                receipt.notes!.trim(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: verifying ? null : onVerify,
                  icon: verifying
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.verified_user_outlined, size: 17),
                  label: Text(l10n.tr('verifyIntegrity')),
                ),
                const SizedBox(width: 4),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: WhatMashColors.expenseFor(brightness),
                  ),
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: Text(l10n.tr('delete')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SmallBadge extends StatelessWidget {
  const _SmallBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 7,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
  final mb = kb / 1024;
  return '${mb.toStringAsFixed(2)} MB';
}
