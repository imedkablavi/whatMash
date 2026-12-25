import 'dart:typed_data';

import '../currency.dart';
import 'abstract_statement_parser.dart';
import 'csv_tokenizer.dart';
import 'statement_models.dart';

/// Offline parser for Yapı Kredi CSV/table exports.
class YapiKrediStatementParser extends AbstractStatementParser {
  @override
  String get parserName => 'yapi_kredi_statement_parser';

  @override
  Set<String> get supportedFormats => const {'csv', 'xlsx'};

  static bool _hasCsvExtension(String fileName) {
    final lower = fileName.toLowerCase();
    return lower.endsWith('.csv') ||
        lower.endsWith('.txt') ||
        lower.endsWith('.tsv');
  }

  /// Scores how strongly raw text/headers match Yapı Kredi exports.
  static double scoreTextSignature(String text, {String? bankNameHint}) {
    final folded = foldForMatch(text);
    final hint = foldForMatch(bankNameHint ?? '');
    var score = 0.0;

    if (hint.contains('yapi kredi') ||
        hint.contains('yapikredi') ||
        hint == 'ykb') {
      score += 0.55;
    }
    if (folded.contains('yapi kredi') ||
        folded.contains('yapi ve kredi bankasi') ||
        folded.contains('yapikredi')) {
      score += 0.65;
    } else if (RegExp(r'\bykb\b').hasMatch(folded)) {
      score += 0.50;
    }

    var headerSignals = 0;
    if (folded.contains('referans no') || folded.contains('referans')) {
      headerSignals++;
    }
    if (folded.contains('islem tarihi')) headerSignals++;
    if (folded.contains('tutar')) headerSignals++;
    if (folded.contains('bakiye')) headerSignals++;
    if (folded.contains('aciklama')) headerSignals++;
    if (folded.contains('kanal') || folded.contains('islem saati')) {
      headerSignals++;
    }

    if (headerSignals >= 4 && score >= 0.4) {
      score += 0.30;
    }

    return score.clamp(0.0, 1.0);
  }

  @override
  double matchScore({
    required String fileName,
    required Uint8List bytes,
    String? bankNameHint,
  }) {
    if (bytes.isEmpty) return 0.0;
    if (!_hasCsvExtension(fileName)) return 0.0;

    final sampleBytes = bytes.length > 16384
        ? Uint8List.sublistView(bytes, 0, 16384)
        : bytes;
    final text = decodeStatementBytes(sampleBytes);
    final sig = scoreTextSignature(text, bankNameHint: bankNameHint);
    return sig >= 0.45 ? sig : 0.0;
  }

  @override
  ParsedStatementResult parse({
    required String fileName,
    required Uint8List bytes,
    String? bankNameHint,
    ColumnMappingConfig? columnMapping,
  }) {
    final text = decodeStatementBytes(bytes);
    final rows = parseCsvRows(text);
    return parseTableRows(
      rows,
      fileFormat: 'csv',
      columnMapping: columnMapping,
    );
  }

  /// Parses already-tokenized table rows (reused by XLSX worksheet parsing).
  ParsedStatementResult parseTableRows(
    List<List<String>> rows, {
    required String fileFormat,
    ColumnMappingConfig? columnMapping,
    String? sectionLabel,
  }) {
    if (rows.isEmpty) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: fileFormat,
        confidence: 0.0,
        detectedBankName: 'Yapı Kredi',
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

    for (var i = 0; i < blocks.length; i++) {
      final label =
          sectionLabel ??
          (blocks.length > 1 ? 'Yapı Kredi Hesap ${i + 1}' : null);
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
      warnings.addAll(section.warnings);
      sections.add(section);
    }

    final accountIds = sections
        .map((s) => s.detectedAccountIdentifier)
        .whereType<String>()
        .toSet();
    final isAmbiguousMultiAccount =
        sections.length > 1 && accountIds.length < sections.length;

    final confidence = anyUnmappedRequired
        ? 0.45
        : (isAmbiguousMultiAccount ? 0.78 : 0.93);

    return ParsedStatementResult(
      parserName: parserName,
      fileFormat: fileFormat,
      confidence: confidence,
      detectedBankName: 'Yapı Kredi',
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
