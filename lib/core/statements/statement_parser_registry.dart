import 'dart:typed_data';

import 'abstract_statement_parser.dart';
import 'generic_csv_statement_parser.dart';
import 'generic_excel_statement_parser.dart';
import 'pdf_statement_parser.dart';
import 'statement_models.dart';
import 'vakifbank_statement_parser.dart';
import 'yapi_kredi_statement_parser.dart';
import 'ziraat_statement_parser.dart';

/// Registry dispatching offline bank statement files to the best matching parser.
class StatementParserRegistry {
  StatementParserRegistry({List<AbstractStatementParser>? parsers})
    : _parsers =
          parsers ??
          [
            ZiraatStatementParser(),
            YapiKrediStatementParser(),
            VakifBankStatementParser(),
            GenericExcelStatementParser(),
            PdfStatementParser(),
            GenericCsvStatementParser(),
          ];

  final List<AbstractStatementParser> _parsers;

  List<AbstractStatementParser> get parsers => List.unmodifiable(_parsers);

  /// Selects the highest-scoring parser honoring format and optional bank hint.
  /// Never throws uncaught exceptions on malformed files.
  ParsedStatementResult parseFile({
    required String fileName,
    required Uint8List bytes,
    String? bankNameHint,
    ColumnMappingConfig? columnMapping,
  }) {
    if (bytes.isEmpty) {
      return ParsedStatementResult(
        parserName: 'statement_parser_registry',
        fileFormat: _inferFormatFromName(fileName),
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        warnings: const ['empty_file'],
        requiresManualMapping: false,
      );
    }

    AbstractStatementParser? bestParser;
    var bestScore = -1.0;

    for (final parser in _parsers) {
      double score;
      try {
        score = parser.matchScore(
          fileName: fileName,
          bytes: bytes,
          bankNameHint: bankNameHint,
        );
      } catch (_) {
        score = 0.0;
      }
      if (score > bestScore) {
        bestScore = score;
        bestParser = parser;
      }
    }

    if (bestParser == null || bestScore <= 0.0) {
      // Final graceful fallback to GenericCsvStatementParser.
      bestParser = _findByName('generic_csv_statement_parser') ?? _parsers.last;
    }

    try {
      final result = bestParser.parse(
        fileName: fileName,
        bytes: bytes,
        bankNameHint: bankNameHint,
        columnMapping: columnMapping,
      );
      return result;
    } catch (e) {
      // Never propagate uncaught exceptions from malformed input files.
      return ParsedStatementResult(
        parserName: bestParser.parserName,
        fileFormat: _inferFormatFromName(fileName),
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        warnings: ['parser_exception:$e'],
        requiresManualMapping: true,
      );
    }
  }

  /// Re-parses a preserved [ParsedStatementSection] using an explicit user
  /// [ColumnMappingConfig] without touching the original file.
  ParsedStatementSection reparseSectionWithMapping({
    required String parserName,
    required ParsedStatementSection existingSection,
    required ColumnMappingConfig mapping,
  }) {
    final parser =
        _findByName(parserName) ??
        _findByName('generic_csv_statement_parser') ??
        _parsers.last;
    return parser.reparseWithMapping(
      existingSection: existingSection,
      mapping: mapping,
    );
  }

  AbstractStatementParser? _findByName(String name) {
    for (final p in _parsers) {
      if (p.parserName == name) return p;
    }
    return null;
  }

  String _inferFormatFromName(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.xlsx')) return 'xlsx';
    if (lower.endsWith('.xls')) return 'xls';
    if (lower.endsWith('.pdf')) return 'pdf_text';
    return 'csv';
  }
}
