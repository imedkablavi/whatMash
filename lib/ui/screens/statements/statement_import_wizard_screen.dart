import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;

import '../../../core/currency.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/statements/statement_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/database/app_database.dart';
import '../../../providers/app_providers.dart';
import '../../../services/statements/statement_import_service.dart';
import '../../widgets/common_widgets.dart';

class StatementImportWizardScreen extends ConsumerStatefulWidget {
  const StatementImportWizardScreen({super.key});

  @override
  ConsumerState<StatementImportWizardScreen> createState() =>
      _StatementImportWizardScreenState();
}

class _StatementImportWizardScreenState
    extends ConsumerState<StatementImportWizardScreen> {
  /// 0 = Select Files, 1 = Bank & Account Mapping, 2 = Identity Validation,
  /// 3 = Analyze, Preview, Review & Atomic Commit.
  int _stage = 0;

  int? _batchId;
  StatementImportBatchDetail? _detail;
  List<Bank> _banks = const [];
  List<Account> _accounts = const [];
  Map<int, DuplicateComparisonItem> _duplicatesByRowId = const {};
  List<RecurringPatternSuggestion> _suggestions = const [];
  final Set<String> _confirmedSuggestionKeys = {};

  /// Local uncommitted bank/account selections — NEVER auto-assigned!
  final Map<int, int?> _pendingBankByFileId = {};
  final Map<int, int?> _pendingAccountByFileId = {};

  bool _busy = false;
  String? _errorText;
  String _rowFilter =
      'all'; // all, pending, uncertain, duplicate, transfer, reversal

  StatementImportService get _service =>
      ref.read(statementImportServiceProvider);

  @override
  void initState() {
    super.initState();
    _loadBanksAndAccounts();
  }

  Future<void> _loadBanksAndAccounts() async {
    final repo = ref.read(bankAccountRepoProvider);
    final banks = await repo.getBanks();
    final accounts = await repo.getAccounts();
    if (!mounted) return;
    setState(() {
      _banks = banks;
      _accounts = accounts;
    });
  }

  Future<void> _refreshBatch({bool loadReviewData = false}) async {
    final batchId = _batchId;
    if (batchId == null) return;
    await _loadBanksAndAccounts();
    final detail = await _service.getBatchDetail(batchId);

    final dupMap = <int, DuplicateComparisonItem>{};
    List<RecurringPatternSuggestion> suggestions = _suggestions;
    if (loadReviewData || _stage == 3) {
      for (final fd in detail.files) {
        if (fd.file.selectedAccountId != null) {
          final dups = await _service.getDuplicateComparisons(fd.file.id);
          for (final d in dups) {
            dupMap[d.stagedRowId] = d;
          }
        }
      }
      suggestions = await _service.getRecurringSuggestions(batchId);
    }

    if (!mounted) return;
    setState(() {
      _detail = detail;
      _duplicatesByRowId = dupMap;
      _suggestions = suggestions;
      for (final fd in detail.files) {
        _pendingBankByFileId.putIfAbsent(
          fd.file.id,
          () => fd.file.selectedBankId,
        );
        _pendingAccountByFileId.putIfAbsent(
          fd.file.id,
          () => fd.file.selectedAccountId,
        );
      }
    });
  }

  Future<void> _pickAndStageFiles() async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: false,
        type: FileType.custom,
        allowedExtensions: const ['csv', 'xlsx', 'xls', 'pdf'],
      );
      if (result == null || result.files.isEmpty) {
        if (mounted) setState(() => _busy = false);
        return;
      }

      const maxBytes = StatementImportService.maxStatementFileBytes;
      final rejectedErrors = <String>[];
      var stagedCount = 0;

      for (final pf in result.files) {
        if (pf.size > maxBytes) {
          rejectedErrors.add(
            '${pf.name}: file exceeds the 20 MB maximum size limit.',
          );
          continue;
        }

        Uint8List? bytes;
        final path = pf.path;
        if (path != null && path.isNotEmpty) {
          final file = File(path);
          if (!await file.exists()) {
            rejectedErrors.add('${pf.name}: file path is unavailable.');
            continue;
          }
          final fileLength = await file.length();
          if (fileLength > maxBytes) {
            rejectedErrors.add(
              '${pf.name}: file exceeds the 20 MB maximum size limit.',
            );
            continue;
          }
          bytes = await file.readAsBytes();
        } else if (pf.bytes != null) {
          if (pf.bytes!.length > maxBytes) {
            rejectedErrors.add(
              '${pf.name}: file exceeds the 20 MB maximum size limit.',
            );
            continue;
          }
          bytes = pf.bytes;
        } else {
          rejectedErrors.add('${pf.name}: file data is unavailable.');
          continue;
        }

        if (bytes == null) {
          rejectedErrors.add('${pf.name}: file data is unavailable.');
          continue;
        }

        var batchId = _batchId;
        batchId ??= await _service.createBatch();
        _batchId = batchId;

        try {
          // Stage WITHOUT auto-assigning bank or account.
          await _service.stageFileBytes(
            batchId: batchId,
            fileName: pf.name,
            bytes: bytes,
          );
          stagedCount++;
        } on AppException catch (e) {
          rejectedErrors.add('${pf.name}: ${e.message}');
        } finally {
          // Release reference before loading the next file sequentially.
          bytes = null;
        }
      }

      if (stagedCount > 0) {
        await _refreshBatch();
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (rejectedErrors.isNotEmpty) {
          _errorText = rejectedErrors.join('\n');
        }
        if (stagedCount > 0 && (_detail?.files ?? const []).isNotEmpty) {
          _stage = 1;
        }
      });
    } on AppException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = '${l10n.tr('error')}: $e';
      });
    }
  }

  Future<void> _assignBankAndAccount({
    required int fileId,
    required int bankId,
    required int accountId,
  }) async {
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await _service.assignFileBankAndAccount(
        fileId: fileId,
        bankId: bankId,
        accountId: accountId,
      );
      _pendingBankByFileId[fileId] = bankId;
      _pendingAccountByFileId[fileId] = accountId;
      await _refreshBatch();
    } on AppException catch (e) {
      if (mounted) setState(() => _errorText = e.message);
    } catch (e) {
      if (mounted) {
        setState(
          () => _errorText = '${AppLocalizations.of(context).tr('error')}: $e',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openInlineAddBankDialog(int fileId) async {
    final l10n = AppLocalizations.of(context);
    final nameCtrl = TextEditingController();
    String type = 'bank';
    final formKey = GlobalKey<FormState>();

    final createdId = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.tr('addBank')),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: nameCtrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: l10n.tr('bankName'),
                    prefixIcon: const Icon(Icons.account_balance_rounded),
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty)
                      ? l10n.tr('requiredField')
                      : null,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: type,
                  decoration: InputDecoration(
                    labelText: l10n.tr('institutionType'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 'bank',
                      child: Text(l10n.tr('typeBank')),
                    ),
                    DropdownMenuItem(
                      value: 'cash',
                      child: Text(l10n.tr('typeCash')),
                    ),
                    DropdownMenuItem(
                      value: 'personal_wallet',
                      child: Text(l10n.tr('typePersonalWallet')),
                    ),
                    DropdownMenuItem(
                      value: 'other',
                      child: Text(l10n.tr('typeOther')),
                    ),
                  ],
                  onChanged: (v) => setDialogState(() => type = v ?? 'bank'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(l10n.tr('cancel')),
            ),
            FilledButton(
              onPressed: () async {
                if (!formKey.currentState!.validate()) return;
                final id = await ref
                    .read(bankAccountRepoProvider)
                    .createBank(name: nameCtrl.text.trim(), type: type);
                if (ctx.mounted) Navigator.of(ctx).pop(id);
              },
              child: Text(l10n.tr('save')),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    if (createdId == null || !mounted) return;
    await _loadBanksAndAccounts();
    setState(() {
      _pendingBankByFileId[fileId] = createdId;
      _pendingAccountByFileId[fileId] = null;
    });
  }

  Future<void> _openInlineAddAccountDialog(int fileId, int bankId) async {
    final l10n = AppLocalizations.of(context);
    final nameCtrl = TextEditingController();
    final maskedCtrl = TextEditingController();
    final identifierCtrl = TextEditingController();
    String accountType = 'current';
    CurrencyCode currency = CurrencyCode.tryCurrency;
    final formKey = GlobalKey<FormState>();

    final createdId = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.tr('addAccount')),
          content: SingleChildScrollView(
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFormField(
                    controller: nameCtrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: l10n.tr('accountName'),
                      prefixIcon: const Icon(Icons.credit_card_rounded),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? l10n.tr('requiredField')
                        : null,
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: accountType,
                    decoration: InputDecoration(
                      labelText: l10n.tr('accountType'),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: 'current',
                        child: Text(l10n.tr('accCurrent')),
                      ),
                      DropdownMenuItem(
                        value: 'savings',
                        child: Text(l10n.tr('accSavings')),
                      ),
                      DropdownMenuItem(
                        value: 'wallet',
                        child: Text(l10n.tr('accWallet')),
                      ),
                      DropdownMenuItem(
                        value: 'cash',
                        child: Text(l10n.tr('accCash')),
                      ),
                      DropdownMenuItem(
                        value: 'credit_card',
                        child: Text(l10n.tr('accCreditCard')),
                      ),
                      DropdownMenuItem(
                        value: 'other',
                        child: Text(l10n.tr('accOther')),
                      ),
                    ],
                    onChanged: (v) =>
                        setDialogState(() => accountType = v ?? 'current'),
                  ),
                  if (accountType == 'credit_card') ...[
                    const SizedBox(height: 8),
                    Text(
                      l10n.tr('creditCardLiabilityNote'),
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: WhatMashColors.debtFor(Theme.of(ctx).brightness),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  SegmentedButton<CurrencyCode>(
                    segments: [
                      ButtonSegment(
                        value: CurrencyCode.tryCurrency,
                        label: const Text('TRY (₺)'),
                      ),
                      ButtonSegment(
                        value: CurrencyCode.usd,
                        label: const Text(r'USD ($)'),
                      ),
                    ],
                    selected: {currency},
                    onSelectionChanged: (s) =>
                        setDialogState(() => currency = s.first),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: maskedCtrl,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      labelText: l10n.tr('maskedAccountNumber'),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: identifierCtrl,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      labelText: l10n.tr('accountIdentifierOptional'),
                      helperText: l10n.tr('accountIdentifierHint'),
                      helperMaxLines: 2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(l10n.tr('cancel')),
            ),
            FilledButton(
              onPressed: () async {
                if (!formKey.currentState!.validate()) return;
                final masked = maskedCtrl.text.trim();
                final ident = identifierCtrl.text.trim();
                final id = await ref
                    .read(bankAccountRepoProvider)
                    .createAccount(
                      bankId: bankId,
                      name: nameCtrl.text.trim(),
                      accountType: accountType,
                      currency: currency,
                      maskedAccountNumber: masked.isEmpty ? null : masked,
                      accountIdentifier: ident.isEmpty ? null : ident,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop(id);
              },
              child: Text(l10n.tr('save')),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    maskedCtrl.dispose();
    identifierCtrl.dispose();
    if (createdId == null || !mounted) return;
    await _assignBankAndAccount(
      fileId: fileId,
      bankId: bankId,
      accountId: createdId,
    );
  }

  Future<void> _openColumnMapperSheet(StatementImportFileDetail fd) async {
    final l10n = AppLocalizations.of(context);
    final headers = fd.rawHeaders;
    if (headers.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('empty'))));
      return;
    }

    final existing = fd.columnMapping ?? const ColumnMappingConfig();
    int? dateCol = existing.dateColumn;
    int? descCol = existing.descriptionColumn;
    int? creditCol = existing.creditColumn;
    int? debitCol = existing.debitColumn;
    int? signedCol = existing.signedAmountColumn;
    int? refCol = existing.referenceColumn;
    int? currCol = existing.currencyColumn;
    int? balCol = existing.runningBalanceColumn;

    final applied = await showModalBottomSheet<ColumnMappingConfig>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          Widget colPicker(
            String label,
            int? value,
            ValueChanged<int?> onChanged,
          ) {
            return Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 10),
              child: DropdownButtonFormField<int?>(
                initialValue:
                    (value != null && value >= 0 && value < headers.length)
                    ? value
                    : null,
                decoration: InputDecoration(labelText: label),
                items: [
                  DropdownMenuItem<int?>(
                    value: null,
                    child: Text(l10n.tr('none')),
                  ),
                  for (var i = 0; i < headers.length; i++)
                    DropdownMenuItem<int?>(
                      value: i,
                      child: Text(
                        '${i + 1}: ${headers[i]}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: onChanged,
              ),
            );
          }

          return SafeArea(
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
                      l10n.tr('manualColumnMapping'),
                      style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    colPicker(
                      l10n.tr('date'),
                      dateCol,
                      (v) => setModalState(() => dateCol = v),
                    ),
                    colPicker(
                      l10n.tr('description'),
                      descCol,
                      (v) => setModalState(() => descCol = v),
                    ),
                    colPicker(
                      l10n.tr('income'),
                      creditCol,
                      (v) => setModalState(() => creditCol = v),
                    ),
                    colPicker(
                      l10n.tr('expense'),
                      debitCol,
                      (v) => setModalState(() => debitCol = v),
                    ),
                    colPicker(
                      l10n.tr('amount'),
                      signedCol,
                      (v) => setModalState(() => signedCol = v),
                    ),
                    colPicker(
                      l10n.tr('reference'),
                      refCol,
                      (v) => setModalState(() => refCol = v),
                    ),
                    colPicker(
                      l10n.tr('currency'),
                      currCol,
                      (v) => setModalState(() => currCol = v),
                    ),
                    colPicker(
                      l10n.tr('currentBalance'),
                      balCol,
                      (v) => setModalState(() => balCol = v),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.of(ctx).pop(
                          ColumnMappingConfig(
                            dateColumn: dateCol,
                            descriptionColumn: descCol,
                            creditColumn: creditCol,
                            debitColumn: debitCol,
                            signedAmountColumn: signedCol,
                            referenceColumn: refCol,
                            currencyColumn: currCol,
                            runningBalanceColumn: balCol,
                            headerRowIndex: existing.headerRowIndex,
                            decimalSeparator: existing.decimalSeparator,
                            defaultCurrency:
                                existing.defaultCurrency ??
                                CurrencyCode.tryParse(fd.file.selectedCurrency),
                          ),
                        );
                      },
                      icon: const Icon(Icons.check_rounded),
                      label: Text(l10n.tr('applyMapping')),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );

    if (applied == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await _service.remapFileColumns(fileId: fd.file.id, mapping: applied);
      await _refreshBatch(loadReviewData: _stage == 3);
    } on AppException catch (e) {
      if (mounted) setState(() => _errorText = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openExceptionalOverrideDialog(
    StatementImportFileDetail fd,
  ) async {
    final l10n = AppLocalizations.of(context);
    final reasonCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('exceptionalOverride')),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.tr('discrepancyStatus'),
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                  color: WhatMashColors.expenseFor(Theme.of(ctx).brightness),
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: reasonCtrl,
                maxLines: 3,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('exceptionalOverrideReason'),
                  alignLabelWithHint: true,
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? l10n.tr('requiredField')
                    : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.tr('cancel')),
          ),
          FilledButton(
            onPressed: () {
              if (!formKey.currentState!.validate()) return;
              Navigator.of(ctx).pop(reasonCtrl.text.trim());
            },
            child: Text(l10n.tr('confirm')),
          ),
        ],
      ),
    );
    reasonCtrl.dispose();
    if (reason == null || !mounted) return;

    setState(() => _busy = true);
    try {
      await _service.confirmExceptionalOverride(
        fileId: fd.file.id,
        reason: reason,
      );
      await _refreshBatch(loadReviewData: true);
    } on AppException catch (e) {
      if (mounted) setState(() => _errorText = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _approveAllSafeRows() async {
    final detail = _detail;
    if (detail == null) return;
    setState(() => _busy = true);
    try {
      for (final fd in detail.files) {
        if (fd.file.selectedAccountId != null) {
          await _service.approveAllSafeRows(fd.file.id);
        }
      }
      await _refreshBatch(loadReviewData: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openClassificationPicker(StatementImportRow row) async {
    final l10n = AppLocalizations.of(context);
    final current = StatementClassification.fromWire(
      row.userClassification ?? row.suggestedClassification,
    );
    final selected = await showModalBottomSheet<StatementClassification>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: DraggableScrollableSheet(
          initialChildSize: 0.65,
          maxChildSize: 0.9,
          minChildSize: 0.4,
          expand: false,
          builder: (ctx, scrollCtrl) => ListView(
            controller: scrollCtrl,
            padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 16),
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(8, 0, 8, 8),
                child: Text(
                  l10n.tr('type'),
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              for (final cls in StatementClassification.values)
                ListTile(
                  leading: Icon(
                    cls == current
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: cls == current
                        ? Theme.of(ctx).colorScheme.primary
                        : null,
                  ),
                  title: Text(_classificationLabel(cls, l10n)),
                  onTap: () => Navigator.of(ctx).pop(cls),
                ),
            ],
          ),
        ),
      ),
    );
    if (selected == null || !mounted) return;
    await _service.updateRowClassification(
      rowId: row.id,
      classification: selected,
    );
    await _refreshBatch(loadReviewData: true);
  }

  Future<void> _openDuplicateResolutionSheet(
    StatementImportRow row,
    DuplicateComparisonItem dup,
  ) async {
    final l10n = AppLocalizations.of(context);
    final df = intl.DateFormat('dd/MM/yyyy');

    final decision = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final b = theme.brightness;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.tr('duplicateSideBySide'),
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _DuplicateComparePane(
                        header: l10n.tr('existingTransaction'),
                        accent: WhatMashColors.transferFor(b),
                        description: dup.existingDescription,
                        dateText: df.format(dup.existingDate),
                        amountMinor: dup.existingAmountMinor,
                        currency: dup.existingCurrency,
                        reference: dup.existingReference,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _DuplicateComparePane(
                        header: l10n.tr('importedTransaction'),
                        accent: WhatMashColors.debtFor(b),
                        description: dup.importedDescription,
                        dateText: dup.importedDate != null
                            ? df.format(dup.importedDate!)
                            : l10n.tr('uncertainBadge'),
                        amountMinor: dup.importedAmountMinor,
                        currency: dup.importedCurrency ?? dup.existingCurrency,
                        reference: dup.importedReference,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => Navigator.of(ctx).pop('keep_existing'),
                  icon: const Icon(Icons.shield_outlined),
                  label: Text(l10n.tr('keepExisting')),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(ctx).pop('import_separate'),
                  icon: const Icon(Icons.add_circle_outline_rounded),
                  label: Text(l10n.tr('importSeparate')),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () =>
                      Navigator.of(ctx).pop('exclude_verified_duplicate'),
                  icon: const Icon(Icons.block_rounded),
                  label: Text(l10n.tr('excludeVerifiedDuplicate')),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (decision == null || !mounted) return;
    await _service.updateRowDuplicateDecision(
      rowId: row.id,
      decision: decision,
    );
    await _refreshBatch(loadReviewData: true);
  }

  Future<void> _openLinkTransferDialog(
    StatementImportRow row,
    StatementImportFile file,
  ) async {
    final l10n = AppLocalizations.of(context);
    final bankById = {for (final b in _banks) b.id: b};
    final eligible = _accounts.where((a) {
      if (a.id == file.selectedAccountId) return false;
      if (file.selectedCurrency != null &&
          a.currency != file.selectedCurrency) {
        return false;
      }
      return true;
    }).toList();

    if (eligible.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('sameAccountError'))));
      return;
    }

    int? selectedId = row.transferDestinationAccountId;
    final chosen = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.tr('linkDestinationAccount')),
          content: DropdownButtonFormField<int>(
            initialValue: eligible.any((a) => a.id == selectedId)
                ? selectedId
                : null,
            decoration: InputDecoration(
              labelText: l10n.tr('destinationAccount'),
            ),
            items: [
              for (final acc in eligible)
                DropdownMenuItem<int>(
                  value: acc.id,
                  child: Text(
                    '${bankById[acc.bankId]?.name ?? ''} • ${acc.name} (${acc.currency})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (v) => setDialogState(() => selectedId = v),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(l10n.tr('cancel')),
            ),
            FilledButton(
              onPressed: selectedId == null
                  ? null
                  : () => Navigator.of(ctx).pop(selectedId),
              child: Text(l10n.tr('confirm')),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    await _service.linkUnmatchedTransfer(
      rowId: row.id,
      destinationAccountId: chosen,
    );
    await _refreshBatch(loadReviewData: true);
  }

  Future<void> _confirmSuggestion(RecurringPatternSuggestion s) async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      await _service.confirmRecurringSuggestion(s);
      if (!mounted) return;
      setState(() => _confirmedSuggestionKeys.add(s.normalizedKey));
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('success'))));
    } on AppException catch (e) {
      if (mounted) setState(() => _errorText = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _commitBatch() async {
    final l10n = AppLocalizations.of(context);
    final detail = _detail;
    if (detail == null) return;

    final hasOverride = detail.files.any(
      (fd) => fd.reconciliation?.status == 'exceptional_override',
    );

    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await _service.commitBatch(
        detail.batch.id,
        allowUnreconciledOverride: hasOverride,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.tr('batchCommittedSuccess'))));
      context.pushReplacement('/statements/batch/${detail.batch.id}');
    } on AppException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = '${l10n.tr('error')}: $e';
      });
    }
  }

  String _classificationLabel(
    StatementClassification cls,
    AppLocalizations l10n,
  ) {
    return switch (cls) {
      StatementClassification.income => l10n.tr('clsIncome'),
      StatementClassification.expense => l10n.tr('clsExpense'),
      StatementClassification.internalTransfer => l10n.tr(
        'clsInternalTransfer',
      ),
      StatementClassification.externalTransfer => l10n.tr(
        'clsExternalTransfer',
      ),
      StatementClassification.subscriptionPayment => l10n.tr(
        'clsSubscriptionPayment',
      ),
      StatementClassification.recurringIncome => l10n.tr('clsRecurringIncome'),
      StatementClassification.recurringExpense => l10n.tr(
        'clsRecurringExpense',
      ),
      StatementClassification.debtRepaymentCandidate => l10n.tr(
        'clsDebtRepaymentCandidate',
      ),
      StatementClassification.refund => l10n.tr('clsRefund'),
      StatementClassification.bankFee => l10n.tr('clsBankFee'),
      StatementClassification.interest => l10n.tr('clsInterest'),
      StatementClassification.cashWithdrawal => l10n.tr('clsCashWithdrawal'),
      StatementClassification.cashDeposit => l10n.tr('clsCashDeposit'),
      StatementClassification.unclassified => l10n.tr('clsUnclassified'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final green = WhatMashColors.incomeFor(theme.brightness);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('statementImportTitle'))),
      body: Column(
        children: [
          // Persistent local privacy banner visible on EVERY step.
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 16, 8),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 12,
                vertical: 9,
              ),
              decoration: BoxDecoration(
                color: green.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: green.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.shield_outlined, size: 18, color: green),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.tr('localProcessingBanner'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // 6-step progress header.
          _SixStepHeader(currentStage: _stage),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          if (_errorText != null)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsetsDirectional.all(10),
                decoration: BoxDecoration(
                  color: WhatMashColors.expenseFor(
                    theme.brightness,
                  ).withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 18,
                      color: WhatMashColors.expenseFor(theme.brightness),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: WhatMashColors.expenseFor(theme.brightness),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 16),
                      onPressed: () => setState(() => _errorText = null),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: switch (_stage) {
              0 => _buildStepSelectFiles(context),
              1 => _buildStepBankAccountMapping(context),
              2 => _buildStepIdentityValidation(context),
              _ => _buildStepPreviewAndCommit(context),
            },
          ),
        ],
      ),
      bottomNavigationBar: _buildBottomFooter(context),
    );
  }

  Widget _buildStepSelectFiles(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsetsDirectional.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsetsDirectional.all(22),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsetsDirectional.all(18),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer.withValues(
                      alpha: 0.55,
                    ),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.upload_file_rounded,
                    size: 40,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  l10n.tr('selectStatementFiles'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.tr('supportedFormatsHint'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _busy ? null : _pickAndStageFiles,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: Text(l10n.tr('selectStatementFiles')),
                ),
              ],
            ),
          ),
        ),
        if ((_detail?.files ?? const []).isNotEmpty) ...[
          const SizedBox(height: 16),
          for (final fd in _detail!.files) ...[
            Card(
              child: ListTile(
                leading: const Icon(Icons.insert_drive_file_outlined),
                title: Text(fd.file.fileName),
                subtitle: Text(
                  '${fd.file.fileFormat.toUpperCase()} • ${fd.rows.length}',
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ],
    );
  }

  Widget _buildStepBankAccountMapping(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final files = _detail?.files ?? const [];

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 16, 24),
      children: [
        OutlinedButton.icon(
          onPressed: _busy ? null : _pickAndStageFiles,
          icon: const Icon(Icons.add_rounded),
          label: Text(l10n.tr('selectStatementFiles')),
        ),
        const SizedBox(height: 12),
        for (final fd in files) ...[
          _buildFileMappingCard(context, fd),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _buildFileMappingCard(
    BuildContext context,
    StatementImportFileDetail fd,
  ) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final file = fd.file;
    final selectedBankId = _pendingBankByFileId[file.id];
    final selectedAccountId = _pendingAccountByFileId[file.id];
    final bankAccounts = selectedBankId == null
        ? const <Account>[]
        : _accounts.where((a) => a.bankId == selectedBankId).toList();
    final selectedAccount = bankAccounts
        .where((a) => a.id == selectedAccountId)
        .firstOrNull;
    final warnings = fd.unsupportedFields;

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.description_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    file.sectionLabel != null && file.sectionLabel!.isNotEmpty
                        ? '${file.fileName} — ${file.sectionLabel}'
                        : file.fileName,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    file.fileFormat.toUpperCase(),
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  '${file.parserName} (${(file.parserConfidence * 100).round()}%)',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                Text(
                  '• ${l10n.tr('extractedRows')}: ${fd.rows.length}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (file.detectedCurrency != null)
                  Text(
                    '• ${file.detectedCurrency}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                if (file.detectedAccountIdentifier != null)
                  Text(
                    '• ${file.detectedAccountIdentifier}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
            if (warnings.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsetsDirectional.all(10),
                decoration: BoxDecoration(
                  color: WhatMashColors.debtFor(b).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 16,
                      color: WhatMashColors.debtFor(b),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        warnings.join(', '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            // Step 2: Which bank issued this statement?
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: DropdownButtonFormField<int?>(
                    key: ValueKey('bank_${file.id}_$selectedBankId'),
                    initialValue: _banks.any((bk) => bk.id == selectedBankId)
                        ? selectedBankId
                        : null,
                    decoration: InputDecoration(
                      labelText: l10n.tr('whichBankIssued'),
                      prefixIcon: const Icon(Icons.account_balance_rounded),
                    ),
                    items: [
                      for (final bank in _banks)
                        DropdownMenuItem<int?>(
                          value: bank.id,
                          child: Text(
                            bank.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (bankId) {
                      setState(() {
                        _pendingBankByFileId[file.id] = bankId;
                        // NEVER auto-assign an account when bank changes.
                        _pendingAccountByFileId[file.id] = null;
                      });
                    },
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: l10n.tr('addBank'),
                  icon: const Icon(Icons.add_business_rounded),
                  onPressed: () => _openInlineAddBankDialog(file.id),
                ),
              ],
            ),
            const SizedBox(height: 12),
            // Step 3: Which account belongs to this statement?
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: DropdownButtonFormField<int?>(
                    key: ValueKey(
                      'acc_${file.id}_${selectedBankId}_$selectedAccountId',
                    ),
                    initialValue:
                        bankAccounts.any((a) => a.id == selectedAccountId)
                        ? selectedAccountId
                        : null,
                    decoration: InputDecoration(
                      labelText: l10n.tr('whichAccountBelongs'),
                      prefixIcon: Icon(
                        selectedAccount?.accountType == 'credit_card'
                            ? Icons.credit_card_rounded
                            : Icons.account_balance_wallet_outlined,
                      ),
                    ),
                    items: [
                      for (final acc in bankAccounts)
                        DropdownMenuItem<int?>(
                          value: acc.id,
                          child: Row(
                            children: [
                              if (acc.accountType == 'credit_card') ...[
                                const Icon(Icons.credit_card_rounded, size: 16),
                                const SizedBox(width: 6),
                              ],
                              Expanded(
                                child: Text(
                                  [
                                    acc.name,
                                    if (acc.maskedAccountNumber != null &&
                                        acc.maskedAccountNumber!
                                            .trim()
                                            .isNotEmpty)
                                      acc.maskedAccountNumber!.trim(),
                                    acc.currency,
                                    if (acc.accountType == 'credit_card')
                                      l10n.tr('accCreditCard'),
                                  ].join(' • '),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    onChanged: selectedBankId == null
                        ? null
                        : (accId) {
                            if (accId != null) {
                              _assignBankAndAccount(
                                fileId: file.id,
                                bankId: selectedBankId,
                                accountId: accId,
                              );
                            }
                          },
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: l10n.tr('addAccount'),
                  icon: const Icon(Icons.add_card_rounded),
                  onPressed: selectedBankId == null
                      ? null
                      : () => _openInlineAddAccountDialog(
                          file.id,
                          selectedBankId,
                        ),
                ),
              ],
            ),
            if (selectedAccount?.accountType == 'credit_card') ...[
              const SizedBox(height: 8),
              Text(
                l10n.tr('creditCardLiabilityNote'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: WhatMashColors.debtFor(b),
                ),
              ),
            ],
            if (fd.rawHeaders.isNotEmpty) ...[
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  onPressed: _busy ? null : () => _openColumnMapperSheet(fd),
                  icon: const Icon(Icons.view_column_rounded, size: 18),
                  label: Text(l10n.tr('manualColumnMapping')),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStepIdentityValidation(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final files = _detail?.files ?? const [];

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 16, 24),
      children: [
        for (final fd in files) ...[
          Builder(
            builder: (context) {
              final file = fd.file;
              final (color, icon, label) = switch (file.accountIdentityStatus) {
                'verified' => (
                  WhatMashColors.incomeFor(b),
                  Icons.verified_user_rounded,
                  l10n.tr('identityVerified'),
                ),
                'conflict' => (
                  WhatMashColors.expenseFor(b),
                  Icons.error_rounded,
                  l10n.tr('identityConflict'),
                ),
                _ => (
                  WhatMashColors.debtFor(b),
                  Icons.warning_amber_rounded,
                  l10n.tr('identityUnverified'),
                ),
              };
              return Card(
                child: Padding(
                  padding: const EdgeInsetsDirectional.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(icon, color: color, size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              file.sectionLabel != null &&
                                      file.sectionLabel!.isNotEmpty
                                  ? '${file.fileName} (${file.sectionLabel})'
                                  : file.fileName,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        [
                          if (fd.bank != null) fd.bank!.name,
                          if (fd.account != null) fd.account!.name,
                          if (fd.account?.maskedAccountNumber != null)
                            fd.account!.maskedAccountNumber!,
                          file.selectedCurrency ?? '',
                        ].where((s) => s.isNotEmpty).join(' • '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsetsDirectional.all(10),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: color.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Text(
                          label,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: color,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (file.detectedAccountIdentifier != null ||
                          file.detectedCurrency != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          [
                            if (file.detectedAccountIdentifier != null)
                              'ID: ${file.detectedAccountIdentifier}',
                            if (file.detectedCurrency != null)
                              '${l10n.tr('currency')}: ${file.detectedCurrency}',
                          ].join(' • '),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _buildStepPreviewAndCommit(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final detail = _detail;
    if (detail == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final p = detail.preview;

    final allRowsWithFile =
        <({StatementImportRow row, StatementImportFileDetail fd})>[];
    for (final fd in detail.files) {
      for (final r in fd.rows) {
        if (_matchesRowFilter(r)) {
          allRowsWithFile.add((row: r, fd: fd));
        }
      }
    }

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 16, 28),
      children: [
        // Preview summary grid.
        Card(
          child: Padding(
            padding: const EdgeInsetsDirectional.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.tr('previewSummary'),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                GridView.count(
                  crossAxisCount: 2,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  childAspectRatio: 2.7,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  children: [
                    _PreviewMetric(
                      l10n.tr('extractedRows'),
                      '${p.totalRows}',
                      theme.colorScheme.primary,
                    ),
                    _PreviewMetric(
                      l10n.tr('incomeCandidates'),
                      '${p.incomeCandidatesCount}',
                      WhatMashColors.incomeFor(b),
                    ),
                    _PreviewMetric(
                      l10n.tr('expenseCandidates'),
                      '${p.expenseCandidatesCount}',
                      WhatMashColors.expenseFor(b),
                    ),
                    _PreviewMetric(
                      l10n.tr('matchedTransfers'),
                      '${p.matchedTransferPairsCount}',
                      WhatMashColors.transferFor(b),
                    ),
                    _PreviewMetric(
                      l10n.tr('unmatchedTransfers'),
                      '${p.unmatchedTransferCandidatesCount}',
                      WhatMashColors.debtFor(b),
                    ),
                    _PreviewMetric(
                      l10n.tr('subscriptionCandidates'),
                      '${p.subscriptionCandidatesCount}',
                      WhatMashColors.transferFor(b),
                    ),
                    _PreviewMetric(
                      l10n.tr('recurringCandidates'),
                      '${p.recurringCandidatesCount}',
                      theme.colorScheme.primary,
                    ),
                    _PreviewMetric(
                      l10n.tr('debtCandidates'),
                      '${p.debtRepaymentCandidatesCount}',
                      WhatMashColors.debtFor(b),
                    ),
                    _PreviewMetric(
                      l10n.tr('uncertainRows'),
                      '${p.uncertainRowsCount}',
                      WhatMashColors.debtFor(b),
                    ),
                    _PreviewMetric(
                      l10n.tr('possibleDuplicates'),
                      '${p.duplicateCandidatesCount}',
                      WhatMashColors.expenseFor(b),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        // Balance reconciliation cards per file.
        for (final fd in detail.files) ...[
          if (fd.reconciliation != null) ...[
            _WizardReconciliationCard(
              fd: fd,
              onOverride: () => _openExceptionalOverrideDialog(fd),
            ),
            const SizedBox(height: 12),
          ],
        ],
        // Recurring suggestions card (never auto-created).
        if (_suggestions.isNotEmpty) ...[
          _RecurringSuggestionsCard(
            suggestions: _suggestions,
            confirmedKeys: _confirmedSuggestionKeys,
            onConfirm: _confirmSuggestion,
          ),
          const SizedBox(height: 14),
        ],
        // Approve All Safe Rows action + row filter chips.
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: _busy ? null : _approveAllSafeRows,
                icon: const Icon(Icons.done_all_rounded),
                label: Text(l10n.tr('approveAllSafe')),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _rowFilterChip('all', l10n.tr('all')),
              const SizedBox(width: 6),
              _rowFilterChip('uncertain', l10n.tr('uncertainBadge')),
              const SizedBox(width: 6),
              _rowFilterChip('duplicate', l10n.tr('possibleDuplicates')),
              const SizedBox(width: 6),
              _rowFilterChip('transfer', l10n.tr('transfer')),
              const SizedBox(width: 6),
              _rowFilterChip('reversal', l10n.tr('reversalBadge')),
            ],
          ),
        ),
        const SizedBox(height: 10),
        for (final item in allRowsWithFile) ...[
          _buildReviewRowCard(context, item.row, item.fd),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  bool _matchesRowFilter(StatementImportRow r) {
    return switch (_rowFilter) {
      'uncertain' => r.isUncertain,
      'duplicate' => r.duplicateStatus != 'none',
      'transfer' =>
        r.transferMatchStatus != 'none' ||
            StatementClassification.fromWire(
                  r.userClassification ?? r.suggestedClassification,
                ) ==
                StatementClassification.internalTransfer,
      'reversal' => r.isReversalOrCancelled,
      _ => true,
    };
  }

  Widget _rowFilterChip(String value, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _rowFilter == value,
      onSelected: (_) => setState(() => _rowFilter = value),
    );
  }

  Widget _buildReviewRowCard(
    BuildContext context,
    StatementImportRow row,
    StatementImportFileDetail fd,
  ) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final df = intl.DateFormat('dd/MM/yyyy');

    final curr = CurrencyCode.fromCode(
      fd.file.selectedCurrency ?? row.currency ?? CurrencyCode.tryCurrency.code,
    );
    final isCredit = (row.creditMinor ?? 0) > 0 && (row.debitMinor ?? 0) == 0;
    final signed = isCredit ? (row.creditMinor ?? 0) : -(row.debitMinor ?? 0);
    final cls = StatementClassification.fromWire(
      row.userClassification ?? row.suggestedClassification,
    );
    final dup = _duplicatesByRowId[row.id];
    final isApproved = row.approvalStatus == 'approved';

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row.rawDescription.isEmpty
                            ? _classificationLabel(cls, l10n)
                            : row.rawDescription,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        row.transactionDate != null
                            ? '${df.format(row.transactionDate!)} • ${curr.code}'
                            : '${l10n.tr('uncertainBadge')} • ${curr.code}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: row.transactionDate == null
                              ? WhatMashColors.debtFor(b)
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                MoneyText(
                  amountMinor: signed,
                  currency: curr,
                  showSign: true,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: isCredit
                        ? WhatMashColors.incomeFor(b)
                        : WhatMashColors.expenseFor(b),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.label_outline_rounded, size: 15),
                  label: Text(_classificationLabel(cls, l10n)),
                  onPressed: () => _openClassificationPicker(row),
                ),
                if (row.isReversalOrCancelled)
                  _StatusTag(
                    label: l10n.tr('reversalBadge'),
                    color: WhatMashColors.expenseFor(b),
                  ),
                if (row.isUncertain)
                  _StatusTag(
                    label: l10n.tr('uncertainBadge'),
                    color: WhatMashColors.debtFor(b),
                  ),
                if (row.transferMatchStatus == 'matched_pair')
                  _StatusTag(
                    label: l10n.tr('matchedTransfers'),
                    color: WhatMashColors.transferFor(b),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilterChip(
                  selected: isApproved,
                  label: Text(
                    isApproved
                        ? l10n.tr('occConfirmed')
                        : l10n.tr('occSkipped'),
                  ),
                  avatar: Icon(
                    isApproved ? Icons.check_rounded : Icons.close_rounded,
                    size: 16,
                  ),
                  onSelected: (val) async {
                    await _service.updateRowApproval(
                      rowId: row.id,
                      approvalStatus: val ? 'approved' : 'excluded',
                    );
                    await _refreshBatch(loadReviewData: true);
                  },
                ),
                if (dup != null)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 36),
                    ),
                    onPressed: () => _openDuplicateResolutionSheet(row, dup),
                    icon: Icon(
                      Icons.difference_outlined,
                      size: 16,
                      color: WhatMashColors.expenseFor(b),
                    ),
                    label: Text(l10n.tr('duplicateSideBySide')),
                  ),
                if (row.transferMatchStatus == 'unmatched_candidate' ||
                    cls == StatementClassification.internalTransfer)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 36),
                    ),
                    onPressed: () => _openLinkTransferDialog(row, fd.file),
                    icon: const Icon(Icons.link_rounded, size: 16),
                    label: Text(l10n.tr('linkDestinationAccount')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomFooter(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final detail = _detail;
    final files = detail?.files ?? const [];

    if (_stage == 0) {
      return const SizedBox.shrink();
    }

    final allMapped =
        files.isNotEmpty &&
        files.every(
          (fd) =>
              fd.file.selectedBankId != null &&
              fd.file.selectedAccountId != null,
        );
    final hasConflict = files.any(
      (fd) => fd.file.accountIdentityStatus == 'conflict',
    );
    final hasDiscrepancy = files.any(
      (fd) => fd.reconciliation?.status == 'discrepancy',
    );
    final unresolvedTransfersCount =
        detail?.preview.unresolvedInternalTransfersCount ?? 0;
    final pendingRowsCount = detail?.preview.pendingReviewRowsCount ?? 0;
    final hasBlockingIssues =
        hasConflict ||
        hasDiscrepancy ||
        unresolvedTransfersCount > 0 ||
        pendingRowsCount > 0;

    return SafeArea(
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 16, 12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border(
            top: BorderSide(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_stage == 3) ...[
              if (unresolvedTransfersCount > 0) ...[
                Text(
                  l10n
                      .tr('unresolvedTransfersBlockMessage')
                      .replaceAll('{count}', '$unresolvedTransfersCount'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: WhatMashColors.expenseFor(theme.brightness),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
              ],
              if (pendingRowsCount > 0) ...[
                Text(
                  l10n
                      .tr('pendingRowsBlockMessage')
                      .replaceAll('{count}', '$pendingRowsCount'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: WhatMashColors.debtFor(theme.brightness),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
              ],
              Text(
                l10n.tr('commitAtomicNote'),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _stage = _stage - 1),
                  child: Text(l10n.tr('cancel')),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: switch (_stage) {
                    1 => FilledButton(
                      onPressed: (!allMapped || _busy)
                          ? null
                          : () => setState(() => _stage = 2),
                      child: Text(l10n.tr('stepValidateIdentity')),
                    ),
                    2 => FilledButton(
                      onPressed: (hasConflict || _busy)
                          ? null
                          : () async {
                              setState(() {
                                _stage = 3;
                                _busy = true;
                              });
                              await _refreshBatch(loadReviewData: true);
                              if (mounted) setState(() => _busy = false);
                            },
                      child: Text(l10n.tr('stepAnalyzePreview')),
                    ),
                    _ => FilledButton.icon(
                      onPressed: (hasBlockingIssues || _busy)
                          ? null
                          : _commitBatch,
                      icon: const Icon(Icons.check_circle_rounded),
                      label: Text(l10n.tr('approveBatch')),
                    ),
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SixStepHeader extends StatelessWidget {
  const _SixStepHeader({required this.currentStage});

  final int currentStage;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    final steps = [
      (l10n.tr('stepSelectFiles'), 0),
      (l10n.tr('stepSelectBank'), 1),
      (l10n.tr('stepSelectAccount'), 1),
      (l10n.tr('stepValidateIdentity'), 2),
      (l10n.tr('stepAnalyzePreview'), 3),
      (l10n.tr('stepConfirmCommit'), 3),
    ];

    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 16),
        itemCount: steps.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final (label, stageIndex) = steps[index];
          final active = currentStage == stageIndex;
          final completed = currentStage > stageIndex;
          final color = active
              ? theme.colorScheme.primary
              : (completed
                    ? WhatMashColors.incomeFor(theme.brightness)
                    : theme.colorScheme.outline);

          return Center(
            child: Container(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 10,
                vertical: 5,
              ),
              decoration: BoxDecoration(
                color: active
                    ? theme.colorScheme.primaryContainer
                    : (completed
                          ? color.withValues(alpha: 0.12)
                          : theme.colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.45)),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: active ? theme.colorScheme.onPrimaryContainer : color,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _PreviewMetric extends StatelessWidget {
  const _PreviewMetric(this.label, this.value, this.color);

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 10,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Text(
            value,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w900,
              color: color,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WizardReconciliationCard extends StatelessWidget {
  const _WizardReconciliationCard({required this.fd, required this.onOverride});

  final StatementImportFileDetail fd;
  final VoidCallback onOverride;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final b = theme.brightness;
    final rec = fd.reconciliation!;
    final curr = CurrencyCode.fromCode(
      fd.file.selectedCurrency ?? CurrencyCode.tryCurrency.code,
    );

    final (statusColor, statusLabel) = switch (rec.status) {
      'reconciled' => (
        WhatMashColors.incomeFor(b),
        l10n.tr('reconciledStatus'),
      ),
      'discrepancy' => (
        WhatMashColors.expenseFor(b),
        l10n.tr('discrepancyStatus'),
      ),
      'exceptional_override' => (
        WhatMashColors.debtFor(b),
        l10n.tr('exceptionalOverride'),
      ),
      _ => (theme.colorScheme.outline, l10n.tr('unavailableStatus')),
    };

    List<int> suspicious = const [];
    try {
      final decoded = jsonDecode(rec.suspiciousRowIndicesJson);
      if (decoded is List) {
        suspicious = decoded.map((e) => (e as num).toInt()).toList();
      }
    } catch (_) {}

    Widget line(String label, int minor, {Color? color, bool sign = false}) {
      return Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            MoneyText(
              amountMinor: minor,
              currency: curr,
              showSign: sign,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${l10n.tr('reconciliationTitle')} • ${fd.file.fileName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                _StatusTag(label: statusLabel, color: statusColor),
              ],
            ),
            const SizedBox(height: 8),
            if (rec.reportedOpeningMinor != null)
              line(l10n.tr('reportedOpening'), rec.reportedOpeningMinor!),
            line(
              l10n.tr('income'),
              rec.totalCreditsMinor,
              color: WhatMashColors.incomeFor(b),
              sign: true,
            ),
            line(
              l10n.tr('expense'),
              -rec.totalDebitsMinor,
              color: WhatMashColors.expenseFor(b),
              sign: true,
            ),
            if (rec.expectedClosingMinor != null)
              line(l10n.tr('expectedClosing'), rec.expectedClosingMinor!),
            if (rec.reportedClosingMinor != null)
              line(l10n.tr('reportedClosing'), rec.reportedClosingMinor!),
            if (rec.differenceMinor != null)
              line(
                l10n.tr('differenceLabel'),
                rec.differenceMinor!,
                color: rec.differenceMinor == 0
                    ? WhatMashColors.incomeFor(b)
                    : WhatMashColors.expenseFor(b),
                sign: true,
              ),
            if (rec.diagnosticNotes.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                rec.diagnosticNotes,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (suspicious.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '# ${suspicious.map((i) => i + 1).join(', ')}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: WhatMashColors.debtFor(b),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            if (rec.status == 'discrepancy') ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: onOverride,
                icon: const Icon(Icons.warning_amber_rounded, size: 18),
                label: Text(l10n.tr('exceptionalOverride')),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RecurringSuggestionsCard extends StatelessWidget {
  const _RecurringSuggestionsCard({
    required this.suggestions,
    required this.confirmedKeys,
    required this.onConfirm,
  });

  final List<RecurringPatternSuggestion> suggestions;
  final Set<String> confirmedKeys;
  final void Function(RecurringPatternSuggestion) onConfirm;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final df = intl.DateFormat('dd/MM/yyyy');

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.tr('recurringSuggestionsTitle'),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 10),
            for (var i = 0; i < suggestions.length; i++) ...[
              if (i > 0) const Divider(height: 16),
              Builder(
                builder: (context) {
                  final s = suggestions[i];
                  final done = confirmedKeys.contains(s.normalizedKey);
                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.description,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${s.suggestedKind} • ${s.estimatedFrequency} • ${s.occurrenceDates.map(df.format).join(', ')}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          MoneyText(
                            amountMinor: s.amountMinor,
                            currency: s.currency,
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          if (done)
                            Icon(
                              Icons.check_circle_rounded,
                              color: WhatMashColors.incomeFor(theme.brightness),
                            )
                          else
                            TextButton(
                              onPressed: () => onConfirm(s),
                              child: Text(l10n.tr('confirm')),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DuplicateComparePane extends StatelessWidget {
  const _DuplicateComparePane({
    required this.header,
    required this.accent,
    required this.description,
    required this.dateText,
    required this.amountMinor,
    required this.currency,
    this.reference,
  });

  final String header;
  final Color accent;
  final String description;
  final String dateText;
  final int amountMinor;
  final CurrencyCode currency;
  final String? reference;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.all(10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            header,
            style: theme.textTheme.labelSmall?.copyWith(
              color: accent,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          MoneyText(
            amountMinor: amountMinor,
            currency: currency,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            dateText,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            description,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
          if (reference != null && reference!.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              reference!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StatusTag extends StatelessWidget {
  const _StatusTag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 8,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
