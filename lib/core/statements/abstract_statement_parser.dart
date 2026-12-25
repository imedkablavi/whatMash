import 'dart:typed_data';

import 'statement_models.dart';

/// Base contract for modular offline bank statement parsers.
///
/// Every parser reports its own confidence score, unsupported fields, and
/// preserves raw headers/rows so users can remap columns without touching
/// the original file.
abstract class AbstractStatementParser {
  String get parserName;

  /// Supported file formats: 'csv', 'xlsx', 'xls', 'pdf_text', 'pdf_scanned'.
  Set<String> get supportedFormats;

  /// Returns a match score in `[0.0, 1.0]` indicating how confidently this
  /// parser recognizes the given file bytes and optional bank name hint.
  double matchScore({
    required String fileName,
    required Uint8List bytes,
    String? bankNameHint,
  });

  /// Parses raw statement bytes into normalized staged sections & rows.
  ParsedStatementResult parse({
    required String fileName,
    required Uint8List bytes,
    String? bankNameHint,
    ColumnMappingConfig? columnMapping,
  });

  /// Re-parses preserved raw table rows using an explicit user-supplied
  /// [ColumnMappingConfig] without modifying the original document.
  ParsedStatementSection reparseWithMapping({
    required ParsedStatementSection existingSection,
    required ColumnMappingConfig mapping,
  });
}
