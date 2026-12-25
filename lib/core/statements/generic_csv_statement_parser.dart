import 'dart:typed_data';

import '../currency.dart';
import 'abstract_statement_parser.dart';
import 'csv_tokenizer.dart';
import 'statement_models.dart';

/// Fallback offline parser for generic CSV/TSV bank statements in Turkish,
/// Arabic, or English layouts.
class GenericCsvStatementParser extends AbstractStatementParser {
  @override
  String get parserName => 'generic_csv_statement_parser';

  @override
  Set<String> get supportedFormats => const {'csv', 'xlsx'};

  static bool _hasCsvExtension(String fileName) {
    final lower = fileName.toLowerCase();
    return lower.endsWith('.csv') ||
        lower.endsWith('.txt') ||
        lower.endsWith('.tsv');
  }

  static bool _looksLikeBinary(Uint8List bytes) {
    final sampleLen = bytes.length < 512 ? bytes.length : 512;
    for (var i = 0; i < sampleLen; i++) {
      if (bytes[i] == 0x00) return true;
    }
    return false;
  }

  @override
  double matchScore({
    required String fileName,
    required Uint8List bytes,
    String? bankNameHint,
  }) {
    if (bytes.isEmpty) return 0.0;
    if (_hasCsvExtension(fileName)) return 0.30;
    if (_looksLikeBinary(bytes)) return 0.0;
    // Weak fallback for text files with unknown extensions.
    return 0.15;
  }

  static const int maxFileBytes = 20 * 1024 * 1024;
  static const int maxRows = maxCsvRows;
  static const int maxColumns = maxCsvColumns;
  static const int maxFieldLength = maxCsvFieldLength;

  @override
  ParsedStatementResult parse({
    required String fileName,
    required Uint8List bytes,
    String? bankNameHint,
    ColumnMappingConfig? columnMapping,
  }) {
    if (bytes.length > maxFileBytes) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: 'csv',
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        warnings: const ['statement_file_too_large'],
        requiresManualMapping: false,
      );
    }
    final text = decodeStatementBytes(bytes);
    final csvResult = parseCsvRowsBounded(
      text,
      maxRows: maxRows,
      maxColumns: maxColumns,
      maxFieldLength: maxFieldLength,
    );
    if (csvResult.warnings.isNotEmpty) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: 'csv',
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        warnings: csvResult.warnings,
        requiresManualMapping: false,
      );
    }
    return parseTableRows(
      csvResult.rows,
      fileFormat: 'csv',
      detectedBankName: bankNameHint,
      columnMapping: columnMapping,
    );
  }

  /// Parses already-tokenized table rows (reused by XLSX worksheet parsing).
  ParsedStatementResult parseTableRows(
    List<List<String>> rows, {
    required String fileFormat,
    String? detectedBankName,
    ColumnMappingConfig? columnMapping,
    String? sectionLabel,
  }) {
    if (rows.isEmpty) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: fileFormat,
        confidence: 0.0,
        detectedBankName: detectedBankName,
        sections: const [],
        warnings: const ['empty_statement_file'],
        requiresManualMapping: true,
      );
    }

    final fileText = rows.take(25).map((r) => r.join(' ')).join('\n');
    final fileFallbackCurrency = detectCurrencyCode(fileText);

    final blocks = splitMultiAccountTable(rows);
    final sections = <ParsedStatementSection>[];
    final warnings = <String>{};
    var anyUnmappedRequired = false;
    var anyUncertainCurrency = false;

    for (var i = 0; i < blocks.length; i++) {
      final label =
          sectionLabel ?? (blocks.length > 1 ? 'Section ${i + 1}' : null);
      final section = buildSectionFromBlock(
        blockRows: blocks[i],
        sectionLabel: label,
        explicitMapping: i == 0 ? columnMapping : null,
        fallbackCurrency: fileFallbackCurrency,
      );

      final m = section.columnMapping;
      final hasDate = m?.dateColumn != null;
      final hasAmount =
          m?.creditColumn != null ||
          m?.debitColumn != null ||
          m?.signedAmountColumn != null;
      if (!hasDate || !hasAmount) {
        anyUnmappedRequired = true;
      }
      if (section.detectedCurrency == null &&
          section.rows.any((r) => r.currency == null)) {
        anyUncertainCurrency = true;
      }
      warnings.addAll(section.warnings);
      sections.add(section);
    }

    final accountIds = sections
        .map((s) => s.detectedAccountIdentifier)
        .whereType<String>()
        .toSet();
    final isAmbiguousMultiAccount =
        sections.length > 1 && accountIds.length < sections.length;

    double confidence;
    if (anyUnmappedRequired) {
      confidence = 0.25;
    } else if (anyUncertainCurrency || isAmbiguousMultiAccount) {
      confidence = 0.55;
    } else {
      confidence = 0.72;
    }

    return ParsedStatementResult(
      parserName: parserName,
      fileFormat: fileFormat,
      confidence: confidence,
      detectedBankName: detectedBankName,
      sections: sections,
      warnings: warnings.toList(),
      requiresManualMapping: anyUnmappedRequired,
      isAmbiguousMultiAccount: isAmbiguousMultiAccount,
    );
  }

  @override
  ParsedStatementSection reparseWithMapping({
    required ParsedStatementSection existingSection,
    required ColumnMappingConfig mapping,
  }) {
    final currency =
        mapping.defaultCurrency ?? existingSection.detectedCurrency;
    final rows = buildRowsFromRawTable(
      headers: existingSection.headers,
      rawDataRows: existingSection.rawDataRows,
      mapping: mapping,
      defaultCurrency: currency,
    );
    return ParsedStatementSection(
      sectionLabel: existingSection.sectionLabel,
      detectedAccountIdentifier: existingSection.detectedAccountIdentifier,
      detectedCurrency: currency,
      periodStart: existingSection.periodStart,
      periodEnd: existingSection.periodEnd,
      reportedOpeningBalanceMinor: existingSection.reportedOpeningBalanceMinor,
      reportedClosingBalanceMinor: existingSection.reportedClosingBalanceMinor,
      headers: existingSection.headers,
      rawDataRows: existingSection.rawDataRows,
      rows: rows,
      columnMapping: mapping,
      warnings: _recomputeWarnings(mapping, currency, rows),
    );
  }

  List<String> _recomputeWarnings(
    ColumnMappingConfig mapping,
    CurrencyCode? currency,
    List<ParsedStatementRow> rows,
  ) {
    final w = <String>[];
    if (mapping.dateColumn == null) w.add('date_column_not_detected');
    if (mapping.creditColumn == null &&
        mapping.debitColumn == null &&
        mapping.signedAmountColumn == null) {
      w.add('amount_column_not_detected');
    }
    if (currency == null && rows.any((r) => r.currency == null)) {
      w.add('currency_not_detected');
    }
    return w;
  }
}
