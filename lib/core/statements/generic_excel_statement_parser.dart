import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../currency.dart';
import 'abstract_statement_parser.dart';
import 'csv_tokenizer.dart';
import 'generic_csv_statement_parser.dart';
import 'statement_models.dart';
import 'vakifbank_statement_parser.dart';
import 'yapi_kredi_statement_parser.dart';
import 'ziraat_statement_parser.dart';

/// Offline parser for `.xlsx` OOXML workbooks using `archive` and `xml`.
///
/// Legacy `.xls` (OLE2 binary format) is honestly detected and reported with
/// warning `'unsupported_legacy_xls'`.
class GenericExcelStatementParser extends AbstractStatementParser {
  @override
  String get parserName => 'generic_excel_statement_parser';

  @override
  Set<String> get supportedFormats => const {'xlsx', 'xls'};

  static const List<int> _ole2Magic = [
    0xD0,
    0xCF,
    0x11,
    0xE0,
    0xA1,
    0xB1,
    0x1A,
    0xE1,
  ];
  static const List<int> _zipMagic = [0x50, 0x4B, 0x03, 0x04];

  static bool isLegacyXlsBytes(Uint8List bytes) {
    if (bytes.length < _ole2Magic.length) return false;
    for (var i = 0; i < _ole2Magic.length; i++) {
      if (bytes[i] != _ole2Magic[i]) return false;
    }
    return true;
  }

  static bool _isZipBytes(Uint8List bytes) {
    if (bytes.length < _zipMagic.length) return false;
    for (var i = 0; i < _zipMagic.length; i++) {
      if (bytes[i] != _zipMagic[i]) return false;
    }
    return true;
  }

  @override
  double matchScore({
    required String fileName,
    required Uint8List bytes,
    String? bankNameHint,
  }) {
    if (bytes.isEmpty) return 0.0;
    final lower = fileName.toLowerCase();
    if (isLegacyXlsBytes(bytes) || lower.endsWith('.xls')) return 0.90;
    if (lower.endsWith('.xlsx') || _isZipBytes(bytes)) return 0.85;
    return 0.0;
  }

  static const int maxFileBytes = 20 * 1024 * 1024;
  static const int maxArchiveEntries = 256;
  static const int maxUncompressedBytes = 50 * 1024 * 1024;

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
        fileFormat: 'xlsx',
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        warnings: const ['statement_file_too_large'],
        requiresManualMapping: false,
      );
    }
    final lower = fileName.toLowerCase();
    if (isLegacyXlsBytes(bytes) ||
        (lower.endsWith('.xls') && !_isZipBytes(bytes))) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: 'xls',
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        unsupportedFields: const ['legacy_xls_binary_format'],
        warnings: const ['unsupported_legacy_xls'],
        requiresManualMapping: true,
      );
    }

    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: false);
      if (archive.length > maxArchiveEntries) {
        return ParsedStatementResult(
          parserName: parserName,
          fileFormat: 'xlsx',
          confidence: 0.0,
          detectedBankName: bankNameHint,
          sections: const [],
          warnings: const ['xlsx_too_many_entries'],
          requiresManualMapping: false,
        );
      }
      var totalUncompressed = 0;
      for (final file in archive) {
        if (!file.isFile) continue;
        totalUncompressed += file.size;
        if (totalUncompressed > maxUncompressedBytes) {
          return ParsedStatementResult(
            parserName: parserName,
            fileFormat: 'xlsx',
            confidence: 0.0,
            detectedBankName: bankNameHint,
            sections: const [],
            warnings: const ['xlsx_uncompressed_size_exceeded'],
            requiresManualMapping: false,
          );
        }
      }
    } catch (_) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: 'xlsx',
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        warnings: const ['corrupt_or_invalid_xlsx_archive'],
        requiresManualMapping: true,
      );
    }

    final fileIndex = <String, ArchiveFile>{};
    for (final file in archive) {
      if (!file.isFile) continue;
      final norm = file.name
          .replaceAll('\\', '/')
          .replaceFirst(RegExp(r'^/+'), '');
      fileIndex[norm.toLowerCase()] = file;
    }

    String? readXmlEntry(String path) {
      final norm = path.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
      final entry = fileIndex[norm.toLowerCase()];
      if (entry == null) return null;
      final raw = entry.readBytes();
      if (raw == null || raw.isEmpty) return null;
      String decoded;
      try {
        decoded = decodeStatementBytes(raw);
      } catch (_) {
        decoded = utf8.decode(raw, allowMalformed: true);
      }
      if (decoded.startsWith('\uFEFF')) {
        decoded = decoded.substring(1);
      }
      return decoded;
    }

    // 1. Parse shared strings table (optional).
    final sharedStrings = _parseSharedStrings(
      readXmlEntry('xl/sharedStrings.xml'),
    );

    // 2. Enumerate worksheets from workbook.xml + workbook.xml.rels.
    final sheetEntries = _resolveWorksheetEntries(
      workbookXml: readXmlEntry('xl/workbook.xml'),
      relsXml: readXmlEntry('xl/_rels/workbook.xml.rels'),
      fileIndex: fileIndex,
    );

    if (sheetEntries.isEmpty) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: 'xlsx',
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        warnings: const ['no_worksheets_found_in_xlsx'],
        requiresManualMapping: true,
      );
    }

    final sections = <ParsedStatementSection>[];
    final warnings = <String>{};
    String? detectedBank = bankNameHint;
    var anyManualMapping = false;
    var highestBankConfidence = 0.0;

    final ziraat = ZiraatStatementParser();
    final ykb = YapiKrediStatementParser();
    final vakif = VakifBankStatementParser();
    final generic = GenericCsvStatementParser();

    for (final entry in sheetEntries) {
      final xmlText = readXmlEntry(entry.path);
      if (xmlText == null) {
        warnings.add('unreadable_worksheet:${entry.name}');
        continue;
      }

      List<List<String>> rows;
      try {
        rows = _parseWorksheetRows(xmlText, sharedStrings);
      } catch (_) {
        warnings.add('malformed_worksheet_xml:${entry.name}');
        continue;
      }

      if (rows.isEmpty) continue;

      final sampleText = rows.take(25).map((r) => r.join(' ')).join('\n');
      final zScore = ZiraatStatementParser.scoreTextSignature(
        sampleText,
        bankNameHint: bankNameHint,
      );
      final yScore = YapiKrediStatementParser.scoreTextSignature(
        sampleText,
        bankNameHint: bankNameHint,
      );
      final vScore = VakifBankStatementParser.scoreTextSignature(
        sampleText,
        bankNameHint: bankNameHint,
      );

      ParsedStatementResult sheetResult;
      if (zScore >= 0.45 && zScore >= yScore && zScore >= vScore) {
        sheetResult = ziraat.parseTableRows(
          rows,
          fileFormat: 'xlsx',
          columnMapping: sections.isEmpty ? columnMapping : null,
          sectionLabel: entry.name,
        );
      } else if (yScore >= 0.45 && yScore >= zScore && yScore >= vScore) {
        sheetResult = ykb.parseTableRows(
          rows,
          fileFormat: 'xlsx',
          columnMapping: sections.isEmpty ? columnMapping : null,
          sectionLabel: entry.name,
        );
      } else if (vScore >= 0.45 && vScore >= zScore && vScore >= yScore) {
        sheetResult = vakif.parseTableRows(
          rows,
          fileFormat: 'xlsx',
          columnMapping: sections.isEmpty ? columnMapping : null,
          sectionLabel: entry.name,
        );
      } else {
        sheetResult = generic.parseTableRows(
          rows,
          fileFormat: 'xlsx',
          detectedBankName: bankNameHint,
          columnMapping: sections.isEmpty ? columnMapping : null,
          sectionLabel: entry.name,
        );
      }

      if (sheetResult.detectedBankName != null &&
          sheetResult.confidence > highestBankConfidence) {
        detectedBank = sheetResult.detectedBankName;
        highestBankConfidence = sheetResult.confidence;
      } else if (sheetResult.confidence > highestBankConfidence) {
        highestBankConfidence = sheetResult.confidence;
      }

      if (sheetResult.requiresManualMapping) {
        anyManualMapping = true;
      }
      warnings.addAll(sheetResult.warnings);
      sections.addAll(sheetResult.sections);
    }

    if (sections.isEmpty) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: 'xlsx',
        confidence: 0.0,
        detectedBankName: detectedBank,
        sections: const [],
        warnings: warnings.isEmpty
            ? const ['empty_xlsx_workbook']
            : warnings.toList(),
        requiresManualMapping: true,
      );
    }

    final accountIds = sections
        .map((s) => s.detectedAccountIdentifier)
        .whereType<String>()
        .toSet();
    final isAmbiguousMultiAccount =
        sections.length > 1 && accountIds.length < sections.length;

    final confidence = anyManualMapping
        ? (highestBankConfidence > 0.35 ? 0.35 : highestBankConfidence)
        : (isAmbiguousMultiAccount
              ? (highestBankConfidence > 0.78 ? 0.78 : highestBankConfidence)
              : highestBankConfidence);

    return ParsedStatementResult(
      parserName: parserName,
      fileFormat: 'xlsx',
      confidence: confidence,
      detectedBankName: detectedBank,
      sections: sections,
      warnings: warnings.toList(),
      requiresManualMapping: anyManualMapping,
      isAmbiguousMultiAccount: isAmbiguousMultiAccount,
    );
  }

  List<String> _parseSharedStrings(String? xmlText) {
    if (xmlText == null || xmlText.trim().isEmpty) return const [];
    try {
      final doc = XmlDocument.parse(xmlText);
      final out = <String>[];
      for (final si in doc.descendants.whereType<XmlElement>()) {
        if (si.name.local != 'si') continue;
        final buf = StringBuffer();
        // Collect <t> directly inside <si> or inside rich run <r><t>.
        for (final child in si.childElements) {
          if (child.name.local == 't') {
            buf.write(child.innerText);
          } else if (child.name.local == 'r') {
            for (final rc in child.childElements) {
              if (rc.name.local == 't') {
                buf.write(rc.innerText);
              }
            }
          }
        }
        out.add(buf.toString());
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  List<_SheetRef> _resolveWorksheetEntries({
    required String? workbookXml,
    required String? relsXml,
    required Map<String, ArchiveFile> fileIndex,
  }) {
    final relTargets = <String, String>{};
    if (relsXml != null && relsXml.trim().isNotEmpty) {
      try {
        final doc = XmlDocument.parse(relsXml);
        for (final el in doc.descendants.whereType<XmlElement>()) {
          if (el.name.local != 'Relationship') continue;
          final id = el.getAttribute('Id');
          final target = el.getAttribute('Target');
          if (id != null && target != null) {
            final clean = target.replaceAll('\\', '/');
            final resolved = clean.startsWith('/')
                ? clean.substring(1)
                : (clean.toLowerCase().startsWith('xl/') ? clean : 'xl/$clean');
            relTargets[id] = resolved;
          }
        }
      } catch (_) {
        // Fall through to sheet file enumeration fallback below.
      }
    }

    final result = <_SheetRef>[];
    if (workbookXml != null && workbookXml.trim().isNotEmpty) {
      try {
        final doc = XmlDocument.parse(workbookXml);
        for (final el in doc.descendants.whereType<XmlElement>()) {
          if (el.name.local != 'sheet') continue;
          final name = el.getAttribute('name') ?? 'Sheet';
          String? rId;
          for (final attr in el.attributes) {
            if (attr.name.local == 'id') {
              rId = attr.value;
              break;
            }
          }
          if (rId != null && relTargets.containsKey(rId)) {
            final path = relTargets[rId]!;
            if (fileIndex.containsKey(path.toLowerCase())) {
              result.add(_SheetRef(name: name, path: path));
            }
          }
        }
      } catch (_) {
        // Fall back to direct file scan.
      }
    }

    if (result.isEmpty) {
      final fallbackPaths =
          fileIndex.keys
              .where(
                (k) =>
                    k.startsWith('xl/worksheets/sheet') && k.endsWith('.xml'),
              )
              .toList()
            ..sort();
      for (var i = 0; i < fallbackPaths.length; i++) {
        result.add(_SheetRef(name: 'Sheet${i + 1}', path: fallbackPaths[i]));
      }
    }

    return result;
  }

  List<List<String>> _parseWorksheetRows(
    String xmlText,
    List<String> sharedStrings,
  ) {
    final doc = XmlDocument.parse(xmlText);
    final rows = <List<String>>[];

    for (final rowEl in doc.descendants.whereType<XmlElement>()) {
      if (rowEl.name.local != 'row') continue;
      final cellMap = <int, String>{};
      var maxCol = -1;
      var nextSequentialCol = 0;

      for (final cellEl in rowEl.childElements) {
        if (cellEl.name.local != 'c') continue;
        final refAttr = cellEl.getAttribute('r');
        final colIndex = refAttr != null
            ? (_cellRefToColIndex(refAttr) ?? nextSequentialCol)
            : nextSequentialCol;
        nextSequentialCol = colIndex + 1;
        if (colIndex > maxCol) maxCol = colIndex;

        final type = cellEl.getAttribute('t');
        final value = _extractCellValue(cellEl, type, sharedStrings).trim();
        cellMap[colIndex] = value;
      }

      if (maxCol < 0) continue;
      final rowValues = List<String>.filled(maxCol + 1, '');
      cellMap.forEach((col, val) {
        rowValues[col] = val;
      });
      if (rowValues.any((c) => c.isNotEmpty)) {
        rows.add(rowValues);
      }
    }

    return rows;
  }

  String _extractCellValue(
    XmlElement cellEl,
    String? type,
    List<String> sharedStrings,
  ) {
    if (type == 'inlineStr') {
      final buf = StringBuffer();
      for (final child in cellEl.childElements) {
        if (child.name.local == 'is') {
          for (final ic in child.childElements) {
            if (ic.name.local == 't') {
              buf.write(ic.innerText);
            } else if (ic.name.local == 'r') {
              for (final rc in ic.childElements) {
                if (rc.name.local == 't') {
                  buf.write(rc.innerText);
                }
              }
            }
          }
        }
      }
      return buf.toString();
    }

    String? vText;
    for (final child in cellEl.childElements) {
      if (child.name.local == 'v') {
        vText = child.innerText;
        break;
      }
    }
    if (vText == null) return '';

    if (type == 's') {
      final idx = int.tryParse(vText.trim());
      if (idx != null && idx >= 0 && idx < sharedStrings.length) {
        return sharedStrings[idx];
      }
      return '';
    }
    if (type == 'b') {
      return vText.trim() == '1' ? 'TRUE' : 'FALSE';
    }
    if (type == 'n' || type == null || type.isEmpty) {
      return _normalizeNumericCellText(vText.trim());
    }
    // type == 'str', 'e', etc.
    return vText;
  }

  /// Normalizes OOXML numeric cell text (`t="n"` or empty `t`) using pure
  /// string decimal arithmetic (NO floating-point drift).
  ///
  /// - Plain integers (e.g. `500`, `45658`, `123456`) are kept untouched so
  ///   Excel serial dates and numeric reference IDs are never corrupted.
  /// - Decimals with 1–2 fractional digits (e.g. `1537.78`, `-0.2`, `1000.00`)
  ///   are kept untouched so `.` is always unambiguously parsed as decimal.
  /// - Scientific notation (e.g. `1.5e-2`, `1.2e3`) and decimals with >2
  ///   fractional digits (e.g. `1.234`, `1537.7800000000002`) are converted to
  ///   exact 2-decimal notation so `.` is never misread as a thousands separator.
  String _normalizeNumericCellText(String raw) {
    if (raw.isEmpty) return raw;
    final hasExp = raw.contains('e') || raw.contains('E');
    final dotIdx = raw.indexOf('.');
    if (!hasExp) {
      if (dotIdx < 0) return raw;
      final fracLen = raw.length - dotIdx - 1;
      if (fracLen <= 2) return raw;
    }

    final match = RegExp(
      r'^([+\-]?)(\d+)(?:\.(\d+))?(?:[eE]([+\-]?\d+))?$',
    ).firstMatch(raw);
    if (match == null) return raw;

    final sign = match.group(1) == '-' ? '-' : '';
    final intPart = match.group(2)!;
    final fracPart = match.group(3) ?? '';
    final exp = match.group(4) != null ? int.tryParse(match.group(4)!) : 0;
    if (exp == null || exp.abs() > 30) return raw;

    final digits = intPart + fracPart;
    final decimalPos = intPart.length + exp;

    String fullInt;
    String fullFrac;
    if (decimalPos <= 0) {
      fullInt = '0';
      fullFrac = ('0' * (-decimalPos)) + digits;
    } else if (decimalPos >= digits.length) {
      fullInt = digits + ('0' * (decimalPos - digits.length));
      fullFrac = '';
    } else {
      fullInt = digits.substring(0, decimalPos);
      fullFrac = digits.substring(decimalPos);
    }

    // Strip leading zeros from integer part.
    fullInt = fullInt.replaceFirst(RegExp(r'^0+(?=\d)'), '');

    // If fractional part has >2 digits, round half-away-from-zero to 2 digits
    // using exact digit manipulation (never binary float).
    if (fullFrac.length > 2) {
      final roundUp = fullFrac.codeUnitAt(2) >= 0x35; // >= '5'
      final combined = (fullInt + fullFrac.substring(0, 2)).split('');
      if (roundUp) {
        var carry = 1;
        for (var i = combined.length - 1; i >= 0 && carry > 0; i--) {
          final d = combined[i].codeUnitAt(0) - 0x30 + carry;
          if (d >= 10) {
            combined[i] = '0';
            carry = 1;
          } else {
            combined[i] = String.fromCharCode(0x30 + d);
            carry = 0;
          }
        }
        if (carry > 0) {
          combined.insert(0, '1');
        }
      }
      final res = combined.join();
      final splitAt = res.length - 2;
      fullInt = res.substring(0, splitAt);
      fullFrac = res.substring(splitAt);
    } else if (fullFrac.length == 1) {
      fullFrac = '${fullFrac}0';
    } else if (fullFrac.isEmpty) {
      fullFrac = '00';
    }

    final isZero = fullInt == '0' && (fullFrac == '00' || fullFrac.isEmpty);
    final effectiveSign = isZero ? '' : sign;
    return '$effectiveSign$fullInt.$fullFrac';
  }

  int? _cellRefToColIndex(String ref) {
    var col = 0;
    var hasLetters = false;
    for (var i = 0; i < ref.length; i++) {
      final code = ref.codeUnitAt(i);
      if (code >= 0x41 && code <= 0x5A) {
        col = col * 26 + (code - 0x40);
        hasLetters = true;
      } else if (code >= 0x61 && code <= 0x7A) {
        col = col * 26 + (code - 0x60);
        hasLetters = true;
      } else {
        break;
      }
    }
    return hasLetters ? col - 1 : null;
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
      openingBalanceProvenance: existingSection.openingBalanceProvenance,
      inferredOpeningBalanceDate: existingSection.inferredOpeningBalanceDate,
      chainMismatchCount: existingSection.chainMismatchCount,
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

class _SheetRef {
  const _SheetRef({required this.name, required this.path});

  final String name;
  final String path;
}
