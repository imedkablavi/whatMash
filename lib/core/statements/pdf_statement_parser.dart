import 'dart:io';
import 'dart:typed_data';

import '../currency.dart';
import 'abstract_statement_parser.dart';
import 'csv_tokenizer.dart';
import 'statement_models.dart';

/// Pure Dart offline PDF bank statement text parser.
///
/// Decompresses `/FlateDecode` streams via `dart:io` `zlib.decode` and parses
/// PDF text operators (`Tj`, `TJ`, `Td`, `TD`, `T*`, `Tm`, `'`, `"`).
///
/// Image-only / scanned PDFs are honestly reported as `fileFormat: 'pdf_scanned'`
/// with warning `'scanned_pdf_ocr_unavailable'` because on-device OCR is not
/// bundled.
class PdfStatementParser extends AbstractStatementParser {
  @override
  String get parserName => 'pdf_statement_parser';

  @override
  Set<String> get supportedFormats => const {'pdf_text', 'pdf_scanned'};

  static bool isPdfBytes(Uint8List bytes) {
    final limit = bytes.length < 1024 ? bytes.length : 1024;
    if (limit < 5) return false;
    for (var i = 0; i <= limit - 5; i++) {
      if (bytes[i] == 0x25 && // %
          bytes[i + 1] == 0x50 && // P
          bytes[i + 2] == 0x44 && // D
          bytes[i + 3] == 0x46 && // F
          bytes[i + 4] == 0x2D /* - */ ) {
        return true;
      }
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
    if (isPdfBytes(bytes)) return 0.95;
    if (fileName.toLowerCase().endsWith('.pdf')) return 0.70;
    return 0.0;
  }

  static const int maxPdfFileBytes = 25 * 1024 * 1024;
  static const int maxDecompressedStreamBytes = 5 * 1024 * 1024;
  static const int maxTotalDecompressedBytes = 20 * 1024 * 1024;
  static const int maxStreamCount = 500;
  static const int maxExtractedLines = 50000;
  static const int maxTextFragments = 100000;
  static const int _streamChunkBytes = 4096;

  @override
  ParsedStatementResult parse({
    required String fileName,
    required Uint8List bytes,
    String? bankNameHint,
    ColumnMappingConfig? columnMapping,
  }) {
    if (bytes.length > maxPdfFileBytes) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: 'pdf_text',
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        warnings: const ['statement_file_too_large'],
        requiresManualMapping: false,
      );
    }
    if (!isPdfBytes(bytes)) {
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: 'pdf_text',
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        warnings: const ['invalid_pdf_header'],
        requiresManualMapping: false,
      );
    }

    final extraction = _extractLinesFromPdf(bytes);
    final lines = extraction.lines;
    final combinedText = lines.join('\n');
    final alnumCount = RegExp(
      r'[\p{L}\p{N}]',
      unicode: true,
    ).allMatches(combinedText).length;

    if (lines.isEmpty || alnumCount < 15) {
      if (extraction.warnings.isNotEmpty) {
        return ParsedStatementResult(
          parserName: parserName,
          fileFormat: 'pdf_text',
          confidence: 0.0,
          detectedBankName: bankNameHint,
          sections: const [],
          warnings: extraction.warnings.toList(),
          requiresManualMapping: false,
        );
      }
      return ParsedStatementResult(
        parserName: parserName,
        fileFormat: 'pdf_scanned',
        confidence: 0.0,
        detectedBankName: bankNameHint,
        sections: const [],
        unsupportedFields: const ['image_ocr_text'],
        warnings: const ['scanned_pdf_ocr_unavailable'],
        requiresManualMapping: false,
      );
    }

    final detectedBank = _detectBankName(combinedText) ?? bankNameHint;
    final globalCurrency = detectCurrencyCode(combinedText);
    final blocks = _splitIntoAccountBlocks(lines);

    final sections = <ParsedStatementSection>[];
    final warnings = <String>{...extraction.warnings};
    var totalUncertain = 0;
    var totalRows = 0;

    for (var i = 0; i < blocks.length; i++) {
      final section = _parseTextBlockToSection(
        lines: blocks[i],
        sectionLabel: blocks.length > 1 ? 'PDF Account ${i + 1}' : null,
        fallbackCurrency: globalCurrency,
      );
      totalRows += section.rows.length;
      totalUncertain += section.rows.where((r) => r.isUncertain).length;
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
    if (totalRows == 0) {
      confidence = 0.15;
      warnings.add('no_transaction_lines_detected_in_pdf');
    } else if (totalUncertain == totalRows) {
      confidence = 0.35;
    } else {
      final cleanRatio = (totalRows - totalUncertain) / totalRows;
      confidence = (0.45 + cleanRatio * 0.40).clamp(0.35, 0.85);
      if (isAmbiguousMultiAccount && confidence > 0.72) {
        confidence = 0.72;
      }
    }

    return ParsedStatementResult(
      parserName: parserName,
      fileFormat: 'pdf_text',
      confidence: confidence,
      detectedBankName: detectedBank,
      sections: sections,
      warnings: warnings.toList(),
      requiresManualMapping: totalRows == 0,
      isAmbiguousMultiAccount: isAmbiguousMultiAccount,
    );
  }

  _PdfExtractionResult _extractLinesFromPdf(Uint8List bytes) {
    final allLines = <String>[];
    final warnings = <String>{};
    final streamToken = 'stream'.codeUnits;
    final endStreamToken = 'endstream'.codeUnits;

    var pos = 0;
    var streamCount = 0;
    var totalDecompressedBytes = 0;
    var remainingFragments = maxTextFragments;

    while (pos < bytes.length) {
      final streamIdx = _findBytes(bytes, streamToken, pos);
      if (streamIdx < 0) break;

      // Ensure 'stream' is a standalone keyword, not part of 'endstream'.
      if (streamIdx >= 3 &&
          bytes[streamIdx - 3] == 0x65 && // e
          bytes[streamIdx - 2] == 0x6E && // n
          bytes[streamIdx - 1] == 0x64 /* d */ ) {
        pos = streamIdx + streamToken.length;
        continue;
      }

      var dataStart = streamIdx + streamToken.length;
      if (dataStart < bytes.length &&
          bytes[dataStart] == 0x0D &&
          dataStart + 1 < bytes.length &&
          bytes[dataStart + 1] == 0x0A) {
        dataStart += 2;
      } else if (dataStart < bytes.length &&
          (bytes[dataStart] == 0x0A || bytes[dataStart] == 0x0D)) {
        dataStart += 1;
      } else {
        // Not a real stream keyword (must be followed by EOL).
        pos = streamIdx + streamToken.length;
        continue;
      }

      final endIdx = _findBytes(bytes, endStreamToken, dataStart);
      if (endIdx < 0) break;

      var dataEnd = endIdx;
      while (dataEnd > dataStart &&
          (bytes[dataEnd - 1] == 0x0A || bytes[dataEnd - 1] == 0x0D)) {
        dataEnd--;
      }

      streamCount++;
      if (streamCount > maxStreamCount) {
        warnings.add('pdf_stream_limit_exceeded');
        break;
      }

      // Inspect preceding object dictionary for filter & subtype.
      final dictStart = streamIdx > 2048 ? streamIdx - 2048 : 0;
      final dictText = String.fromCharCodes(
        bytes.sublist(dictStart, streamIdx),
      );
      final isImage =
          dictText.contains('/Subtype /Image') ||
          dictText.contains('/Subtype/Image');
      final isFlate =
          dictText.contains('/FlateDecode') ||
          RegExp(r'/Filter\s*/Fl\b').hasMatch(dictText);
      final hasOtherFilter =
          !isFlate &&
          (dictText.contains('/DCTDecode') ||
              dictText.contains('/JPXDecode') ||
              dictText.contains('/CCITTFaxDecode') ||
              dictText.contains('/ASCIIHexDecode') ||
              dictText.contains('/LZWDecode'));

      pos = endIdx + endStreamToken.length;

      if (isImage || hasOtherFilter || dataEnd <= dataStart) continue;

      final remainingBudget =
          maxTotalDecompressedBytes - totalDecompressedBytes;
      if (remainingBudget <= 0) {
        warnings.add('pdf_decompression_limit_exceeded');
        break;
      }
      final streamBudget = remainingBudget < maxDecompressedStreamBytes
          ? remainingBudget
          : maxDecompressedStreamBytes;

      final rawStream = Uint8List.sublistView(bytes, dataStart, dataEnd);
      Uint8List decoded;
      if (isFlate) {
        try {
          final decompressed = _tryFlateDecode(rawStream, streamBudget);
          if (decompressed == null) continue;
          decoded = decompressed;
        } on _PdfDecompressionLimitExceeded {
          warnings.add('pdf_decompression_limit_exceeded');
          break;
        }
      } else {
        if (rawStream.length > streamBudget) {
          warnings.add('pdf_decompression_limit_exceeded');
          break;
        }
        decoded = rawStream;
      }

      totalDecompressedBytes += decoded.length;

      final content = _bytesToLatin1(decoded);
      if (content.contains('Tj') ||
          content.contains('TJ') ||
          content.contains('BT')) {
        final streamResult = _parseContentStreamText(
          content,
          maxFragments: remainingFragments,
        );
        remainingFragments -= streamResult.fragmentCount;
        if (allLines.length + streamResult.lines.length > maxExtractedLines) {
          final remainingLines = maxExtractedLines - allLines.length;
          if (remainingLines > 0) {
            allLines.addAll(streamResult.lines.take(remainingLines));
          }
          warnings.add('pdf_line_limit_exceeded');
          break;
        }
        allLines.addAll(streamResult.lines);
        if (streamResult.hitFragmentLimit || remainingFragments <= 0) {
          warnings.add('pdf_line_limit_exceeded');
          break;
        }
      }
    }

    return _PdfExtractionResult(lines: allLines, warnings: warnings);
  }

  Uint8List? _tryFlateDecode(Uint8List data, int maxOutputBytes) {
    Uint8List run(ZLibCodec codec) {
      final sink = _PdfBoundedBytesSink(maxOutputBytes);
      final converter = codec.decoder.startChunkedConversion(sink);
      for (var offset = 0; offset < data.length; offset += _streamChunkBytes) {
        final end = offset + _streamChunkBytes < data.length
            ? offset + _streamChunkBytes
            : data.length;
        converter.add(Uint8List.sublistView(data, offset, end));
      }
      converter.close();
      return sink.toBytes();
    }

    try {
      return run(zlib);
    } on _PdfDecompressionLimitExceeded {
      rethrow;
    } catch (_) {
      try {
        return run(ZLibCodec(raw: true));
      } on _PdfDecompressionLimitExceeded {
        rethrow;
      } catch (_) {
        return null;
      }
    }
  }

  int _findBytes(Uint8List haystack, List<int> needle, int start) {
    final max = haystack.length - needle.length;
    for (var i = start; i <= max; i++) {
      var match = true;
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          match = false;
          break;
        }
      }
      if (match) return i;
    }
    return -1;
  }

  String _bytesToLatin1(Uint8List bytes) {
    final buf = StringBuffer();
    for (var i = 0; i < bytes.length; i++) {
      buf.writeCharCode(bytes[i]);
    }
    return buf.toString();
  }

  /// Parses PDF text operators (`BT..ET`, `Tm`, `Td`, `TD`, `TL`, `T*`, `Tj`,
  /// `TJ`, `'`, `"`) and groups fragments into reading-order lines by Y coord.
  _ContentStreamResult _parseContentStreamText(
    String stream, {
    required int maxFragments,
  }) {
    final fragments = <_TextFragment>[];
    var hitFragmentLimit = false;
    var x = 0.0;
    var y = 0.0;
    var leading = 12.0;
    var inText = false;

    final numStack = <double>[];
    String? pendingString;
    List<_ArrayItem>? pendingArray;

    void emit(String text, {double xOffset = 0.0}) {
      if (text.isEmpty || hitFragmentLimit) return;
      if (fragments.length >= maxFragments) {
        hitFragmentLimit = true;
        return;
      }
      fragments.add(_TextFragment(x: x + xOffset, y: y, text: text));
    }

    var i = 0;
    final len = stream.length;

    while (i < len && !hitFragmentLimit) {
      final ch = stream.codeUnitAt(i);

      // Skip whitespace.
      if (ch <= 0x20) {
        i++;
        continue;
      }

      // Skip PDF comments (% ... EOL).
      if (ch == 0x25 /* % */ ) {
        while (i < len &&
            stream.codeUnitAt(i) != 0x0A &&
            stream.codeUnitAt(i) != 0x0D) {
          i++;
        }
        continue;
      }

      // Literal string (...)
      if (ch == 0x28 /* ( */ ) {
        final parsed = _readLiteralString(stream, i);
        pendingString = parsed.text;
        i = parsed.nextIndex;
        continue;
      }

      // Hex string <...> (skip << dictionary delimiters)
      if (ch == 0x3C /* < */ ) {
        if (i + 1 < len && stream.codeUnitAt(i + 1) == 0x3C) {
          i += 2;
          continue;
        }
        final parsed = _readHexString(stream, i);
        pendingString = parsed.text;
        i = parsed.nextIndex;
        continue;
      }

      // Skip >> dictionary delimiter.
      if (ch == 0x3E /* > */ ) {
        i++;
        continue;
      }

      // Array [...] (used by TJ).
      if (ch == 0x5B /* [ */ ) {
        final parsed = _readPdfArray(stream, i);
        pendingArray = parsed.items;
        i = parsed.nextIndex;
        continue;
      }

      // Number token.
      if ((ch >= 0x30 && ch <= 0x39) ||
          ch == 0x2D /* - */ ||
          ch == 0x2B /* + */ ||
          ch == 0x2E /* . */ ) {
        final start = i;
        i++;
        while (i < len) {
          final c = stream.codeUnitAt(i);
          if ((c >= 0x30 && c <= 0x39) || c == 0x2E) {
            i++;
          } else {
            break;
          }
        }
        final val = double.tryParse(stream.substring(start, i));
        if (val != null) {
          numStack.add(val);
        }
        continue;
      }

      // Single-char string show operators: ' and "
      if (ch == 0x27 /* ' */ ) {
        if (inText && pendingString != null) {
          y -= leading;
          emit(pendingString);
        }
        pendingString = null;
        numStack.clear();
        i++;
        continue;
      }
      if (ch == 0x22 /* " */ ) {
        if (inText && pendingString != null) {
          y -= leading;
          emit(pendingString);
        }
        pendingString = null;
        numStack.clear();
        i++;
        continue;
      }

      // Operator / name token.
      if (ch == 0x2F /* / */ ) {
        i++;
        while (i < len &&
            stream.codeUnitAt(i) > 0x20 &&
            !_isDelimiter(stream.codeUnitAt(i))) {
          i++;
        }
        continue;
      }

      final start = i;
      while (i < len &&
          stream.codeUnitAt(i) > 0x20 &&
          !_isDelimiter(stream.codeUnitAt(i))) {
        i++;
      }
      if (i == start) {
        i++;
        continue;
      }
      final op = stream.substring(start, i);

      switch (op) {
        case 'BT':
          inText = true;
          x = 0.0;
          y = 0.0;
          break;
        case 'ET':
          inText = false;
          break;
        case 'TL':
          if (numStack.isNotEmpty) {
            leading = numStack.last;
          }
          break;
        case 'Tm':
          if (numStack.length >= 6) {
            x = numStack[numStack.length - 2];
            y = numStack[numStack.length - 1];
          }
          break;
        case 'Td':
          if (numStack.length >= 2) {
            x += numStack[numStack.length - 2];
            y += numStack[numStack.length - 1];
          }
          break;
        case 'TD':
          if (numStack.length >= 2) {
            final tx = numStack[numStack.length - 2];
            final ty = numStack[numStack.length - 1];
            leading = -ty;
            x += tx;
            y += ty;
          }
          break;
        case 'T*':
          y -= leading;
          break;
        case 'Tj':
          if (inText && pendingString != null) {
            emit(pendingString);
          }
          pendingString = null;
          break;
        case 'TJ':
          if (inText && pendingArray != null) {
            final buf = StringBuffer();
            for (final item in pendingArray) {
              if (item.text != null) {
                buf.write(item.text);
              } else if (item.adjustment != null && item.adjustment! < -150) {
                buf.write(' ');
              }
            }
            emit(buf.toString());
          }
          pendingArray = null;
          break;
      }
      numStack.clear();
    }

    if (fragments.isEmpty) {
      return _ContentStreamResult(
        lines: const [],
        fragmentCount: 0,
        hitFragmentLimit: hitFragmentLimit,
      );
    }

    // Group fragments into lines by Y coordinate (tolerance ±2.5 pt).
    fragments.sort((a, b) {
      final yDiff = b.y - a.y;
      if (yDiff.abs() > 2.5) return yDiff > 0 ? 1 : -1;
      return a.x.compareTo(b.x);
    });

    final groupedLines = <List<_TextFragment>>[];
    for (final frag in fragments) {
      if (groupedLines.isEmpty) {
        groupedLines.add([frag]);
        continue;
      }
      final currentLine = groupedLines.last;
      if ((currentLine.first.y - frag.y).abs() <= 2.5) {
        currentLine.add(frag);
      } else {
        groupedLines.add([frag]);
      }
    }

    final result = <String>[];
    for (final line in groupedLines) {
      line.sort((a, b) => a.x.compareTo(b.x));
      final buf = StringBuffer();
      double? prevX;
      int prevLen = 0;
      for (final frag in line) {
        final piece = frag.text;
        if (buf.isNotEmpty && prevX != null) {
          final estimatedEnd = prevX + (prevLen * 4.5);
          if (frag.x - estimatedEnd > 3.0 &&
              !buf.toString().endsWith(' ') &&
              !piece.startsWith(' ')) {
            buf.write('  ');
          } else if (frag.x - prevX > 1.0 &&
              !buf.toString().endsWith(' ') &&
              !piece.startsWith(' ')) {
            buf.write(' ');
          }
        }
        buf.write(piece);
        prevX = frag.x;
        prevLen = piece.length;
      }
      final cleaned = buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      if (cleaned.isNotEmpty) {
        result.add(cleaned);
      }
    }

    return _ContentStreamResult(
      lines: result,
      fragmentCount: fragments.length,
      hitFragmentLimit: hitFragmentLimit,
    );
  }

  bool _isDelimiter(int code) {
    return code == 0x28 || // (
        code == 0x29 || // )
        code == 0x3C || // <
        code == 0x3E || // >
        code == 0x5B || // [
        code == 0x5D || // ]
        code == 0x2F || // /
        code == 0x25; // %
  }

  _StringParseResult _readLiteralString(String s, int start) {
    final buf = StringBuffer();
    var i = start + 1;
    var depth = 1;
    final len = s.length;

    while (i < len && depth > 0) {
      final ch = s.codeUnitAt(i);
      if (ch == 0x5C /* \ */ ) {
        i++;
        if (i >= len) break;
        final esc = s.codeUnitAt(i);
        if (esc == 0x6E /* n */ ) {
          buf.write('\n');
          i++;
        } else if (esc == 0x72 /* r */ ) {
          buf.write('\r');
          i++;
        } else if (esc == 0x74 /* t */ ) {
          buf.write('\t');
          i++;
        } else if (esc == 0x62 /* b */ ) {
          buf.write('\b');
          i++;
        } else if (esc == 0x66 /* f */ ) {
          buf.write('\f');
          i++;
        } else if (esc == 0x0D) {
          i++;
          if (i < len && s.codeUnitAt(i) == 0x0A) i++;
        } else if (esc == 0x0A) {
          i++;
        } else if (esc >= 0x30 && esc <= 0x37) {
          // Octal escape \ddd (1 to 3 digits).
          var octStr = String.fromCharCode(esc);
          i++;
          for (var k = 0; k < 2 && i < len; k++) {
            final next = s.codeUnitAt(i);
            if (next >= 0x30 && next <= 0x37) {
              octStr += String.fromCharCode(next);
              i++;
            } else {
              break;
            }
          }
          final code = int.tryParse(octStr, radix: 8);
          if (code != null) {
            buf.writeCharCode(code);
          }
        } else {
          buf.writeCharCode(esc);
          i++;
        }
      } else if (ch == 0x28 /* ( */ ) {
        depth++;
        buf.write('(');
        i++;
      } else if (ch == 0x29 /* ) */ ) {
        depth--;
        if (depth > 0) buf.write(')');
        i++;
      } else {
        buf.writeCharCode(ch);
        i++;
      }
    }

    return _StringParseResult(text: buf.toString(), nextIndex: i);
  }

  _StringParseResult _readHexString(String s, int start) {
    final hexBuf = StringBuffer();
    var i = start + 1;
    final len = s.length;
    while (i < len) {
      final ch = s.codeUnitAt(i);
      if (ch == 0x3E /* > */ ) {
        i++;
        break;
      }
      if (ch > 0x20) {
        hexBuf.writeCharCode(ch);
      }
      i++;
    }
    var hex = hexBuf.toString();
    if (hex.length.isOdd) hex = '${hex}0';
    final bytes = <int>[];
    for (var k = 0; k + 1 < hex.length; k += 2) {
      final b = int.tryParse(hex.substring(k, k + 2), radix: 16);
      if (b != null) bytes.add(b);
    }

    String decoded;
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final buf = StringBuffer();
      for (var k = 2; k + 1 < bytes.length; k += 2) {
        buf.writeCharCode((bytes[k] << 8) | bytes[k + 1]);
      }
      decoded = buf.toString();
    } else {
      decoded = decodeStatementBytes(Uint8List.fromList(bytes));
    }
    return _StringParseResult(text: decoded, nextIndex: i);
  }

  _ArrayParseResult _readPdfArray(String s, int start) {
    final items = <_ArrayItem>[];
    var i = start + 1;
    final len = s.length;
    while (i < len) {
      final ch = s.codeUnitAt(i);
      if (ch == 0x5D /* ] */ ) {
        i++;
        break;
      }
      if (ch <= 0x20) {
        i++;
        continue;
      }
      if (ch == 0x28 /* ( */ ) {
        final parsed = _readLiteralString(s, i);
        items.add(_ArrayItem.text(parsed.text));
        i = parsed.nextIndex;
        continue;
      }
      if (ch == 0x3C /* < */ ) {
        final parsed = _readHexString(s, i);
        items.add(_ArrayItem.text(parsed.text));
        i = parsed.nextIndex;
        continue;
      }
      if ((ch >= 0x30 && ch <= 0x39) ||
          ch == 0x2D ||
          ch == 0x2B ||
          ch == 0x2E) {
        final numStart = i;
        i++;
        while (i < len &&
            ((s.codeUnitAt(i) >= 0x30 && s.codeUnitAt(i) <= 0x39) ||
                s.codeUnitAt(i) == 0x2E)) {
          i++;
        }
        final adj = double.tryParse(s.substring(numStart, i));
        if (adj != null) {
          items.add(_ArrayItem.adjustment(adj));
        }
        continue;
      }
      i++;
    }
    return _ArrayParseResult(items: items, nextIndex: i);
  }

  String? _detectBankName(String text) {
    final folded = foldForMatch(text);
    if (folded.contains('ziraat')) return 'Ziraat Bankası';
    if (folded.contains('yapi kredi') ||
        folded.contains('yapikredi') ||
        RegExp(r'\bykb\b').hasMatch(folded)) {
      return 'Yapı Kredi';
    }
    if (folded.contains('vakifbank') ||
        folded.contains('vakif bank') ||
        folded.contains('vakiflar bankasi')) {
      return 'VakıfBank';
    }
    return null;
  }

  List<List<String>> _splitIntoAccountBlocks(List<String> lines) {
    final starts = <int>[];
    var seenTxLine = false;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (_leadingDateRegex.hasMatch(line)) {
        seenTxLine = true;
        continue;
      }
      if (!seenTxLine) continue;
      final folded = foldForMatch(line);
      if ((folded.contains('hesap no') ||
              folded.contains('iban') ||
              folded.contains('account no')) &&
          extractAccountIdentifier(line) != null) {
        if (starts.isEmpty || i - starts.last > 2) {
          starts.add(i);
        }
      }
    }

    if (starts.isEmpty) return [lines];
    final blocks = <List<String>>[];
    var start = 0;
    for (final s in starts) {
      blocks.add(lines.sublist(start, s));
      start = s;
    }
    blocks.add(lines.sublist(start));
    return blocks;
  }

  static final RegExp _leadingDateRegex = RegExp(
    r'^(\d{1,2}[./\-]\d{1,2}[./\-]\d{4}|\d{4}[./\-]\d{1,2}[./\-]\d{1,2})(?:\s+(\d{1,2}:\d{2}(?::\d{2})?))?\s+(.+)$',
  );
  static final RegExp _trailingAmountTokenRegex = RegExp(
    r'(?:^|\s)((?:[+\-−(]?\s*(?:₺|\$|US\$|TRY|TL|USD)?\s*(?:\d{1,3}(?:[.,]\d{3})+|\d+)(?:[.,]\d{1,2})?\s*[)\-+]?)(?:\s*(?:₺|\$|US\$|TRY|TL|USD|BORÇ|BORC|ALACAK|DR|CR|B|A))?)$',
    caseSensitive: false,
  );
  static final RegExp _referenceTailRegex = RegExp(
    r'\s+([A-Z0-9\-\/]{6,20})$',
    caseSensitive: false,
  );

  ParsedStatementSection _parseTextBlockToSection({
    required List<String> lines,
    String? sectionLabel,
    CurrencyCode? fallbackCurrency,
  }) {
    final rowLists = lines.map((l) => [l]).toList();
    final meta = extractSectionMetadata(
      rowLists,
      fallbackCurrency: fallbackCurrency,
    );

    const headers = [
      'Date',
      'Description',
      'Reference',
      'Amount',
      'Balance',
      'RawLine',
    ];
    final rawDataRows = <List<String>>[];
    final parsedTxCandidates = <_PdfTxCandidate>[];

    for (final line in lines) {
      final m = _leadingDateRegex.firstMatch(line);
      if (m == null) continue;

      final datePart = m.group(2) != null
          ? '${m.group(1)} ${m.group(2)}'
          : m.group(1)!;
      var rest = m.group(3)!.trim();

      // Skip obvious balance/summary lines that happen to start with a date.
      if (isSummaryOrBalanceRow([rest])) continue;

      // Peel up to 2 trailing monetary tokens (amount, optional running balance).
      final amounts = <String>[];
      for (var k = 0; k < 2; k++) {
        final am = _trailingAmountTokenRegex.firstMatch(rest);
        if (am == null) break;
        final token = am.group(1)!.trim();
        if (parseSignedMinor(token) == null) break;
        amounts.insert(0, token);
        rest = rest.substring(0, am.start).trim();
      }

      String? amountRaw;
      String? balanceRaw;
      if (amounts.length >= 2) {
        amountRaw = amounts[0];
        balanceRaw = amounts[1];
      } else if (amounts.length == 1) {
        amountRaw = amounts[0];
      }

      // Optional trailing reference code.
      String refRaw = '';
      if (amountRaw != null) {
        final rm = _referenceTailRegex.firstMatch(rest);
        if (rm != null) {
          final candidate = rm.group(1)!;
          if (RegExp(r'\d').hasMatch(candidate)) {
            refRaw = candidate;
            rest = rest.substring(0, rm.start).trim();
          }
        }
      }

      rawDataRows.add([
        datePart,
        rest,
        refRaw,
        amountRaw ?? '',
        balanceRaw ?? '',
        line,
      ]);

      parsedTxCandidates.add(
        _PdfTxCandidate(
          dateRaw: datePart,
          description: rest,
          refRaw: refRaw,
          amountRaw: amountRaw,
          balanceRaw: balanceRaw,
          rawLine: line,
        ),
      );
    }

    // Build rows with strict direction & currency checks.
    final mapping = ColumnMappingConfig(
      dateColumn: 0,
      descriptionColumn: 1,
      referenceColumn: 2,
      signedAmountColumn: 3,
      runningBalanceColumn: 4,
      defaultCurrency: meta.currency,
    );

    final rows = buildRowsFromRawTable(
      headers: headers,
      rawDataRows: rawDataRows,
      mapping: mapping,
      defaultCurrency: meta.currency,
      sectionText: lines.join('\n'),
    );

    // Annotate any lines where no amount token could be peeled cleanly.
    final finalRows = <ParsedStatementRow>[];
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      if (parsedTxCandidates[i].amountRaw == null &&
          !(row.uncertaintyReason ?? '').contains('unparseable')) {
        final reason = row.uncertaintyReason == null
            ? 'unparseable_pdf_line'
            : '${row.uncertaintyReason}; unparseable_pdf_line';
        finalRows.add(
          ParsedStatementRow(
            rowIndex: row.rowIndex,
            transactionDate: row.transactionDate,
            postingDate: row.postingDate,
            rawDescription: row.rawDescription,
            normalizedDescription: row.normalizedDescription,
            referenceId: row.referenceId,
            counterparty: row.counterparty,
            creditMinor: row.creditMinor,
            debitMinor: row.debitMinor,
            currency: row.currency,
            runningBalanceMinor: row.runningBalanceMinor,
            rawCells: row.rawCells,
            isUncertain: true,
            uncertaintyReason: reason,
          ),
        );
      } else {
        finalRows.add(row);
      }
    }

    final dates =
        finalRows.map((r) => r.transactionDate).whereType<DateTime>().toList()
          ..sort();

    final warnings = <String>[];
    if (meta.currency == null && finalRows.any((r) => r.currency == null)) {
      warnings.add('currency_not_detected');
    }

    return ParsedStatementSection(
      sectionLabel: sectionLabel ?? meta.accountIdentifier,
      detectedAccountIdentifier: meta.accountIdentifier,
      detectedCurrency: meta.currency,
      periodStart: meta.periodStart ?? (dates.isNotEmpty ? dates.first : null),
      periodEnd: meta.periodEnd ?? (dates.isNotEmpty ? dates.last : null),
      reportedOpeningBalanceMinor: meta.reportedOpeningBalanceMinor,
      reportedClosingBalanceMinor: meta.reportedClosingBalanceMinor,
      headers: headers,
      rawDataRows: rawDataRows,
      rows: finalRows,
      columnMapping: mapping,
      warnings: warnings,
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
      warnings: currency == null && rows.any((r) => r.currency == null)
          ? const ['currency_not_detected']
          : const [],
    );
  }
}

class _TextFragment {
  const _TextFragment({required this.x, required this.y, required this.text});

  final double x;
  final double y;
  final String text;
}

class _StringParseResult {
  const _StringParseResult({required this.text, required this.nextIndex});

  final String text;
  final int nextIndex;
}

class _ArrayItem {
  const _ArrayItem._({this.text, this.adjustment});

  factory _ArrayItem.text(String t) => _ArrayItem._(text: t);
  factory _ArrayItem.adjustment(double a) => _ArrayItem._(adjustment: a);

  final String? text;
  final double? adjustment;
}

class _ArrayParseResult {
  const _ArrayParseResult({required this.items, required this.nextIndex});

  final List<_ArrayItem> items;
  final int nextIndex;
}

class _PdfTxCandidate {
  const _PdfTxCandidate({
    required this.dateRaw,
    required this.description,
    required this.refRaw,
    required this.amountRaw,
    required this.balanceRaw,
    required this.rawLine,
  });

  final String dateRaw;
  final String description;
  final String refRaw;
  final String? amountRaw;
  final String? balanceRaw;
  final String rawLine;
}

class _PdfExtractionResult {
  const _PdfExtractionResult({required this.lines, required this.warnings});

  final List<String> lines;
  final Set<String> warnings;
}

class _ContentStreamResult {
  const _ContentStreamResult({
    required this.lines,
    required this.fragmentCount,
    required this.hitFragmentLimit,
  });

  final List<String> lines;
  final int fragmentCount;
  final bool hitFragmentLimit;
}

class _PdfDecompressionLimitExceeded implements Exception {
  const _PdfDecompressionLimitExceeded();
}

/// Chunked output sink that aborts PDF stream decompression immediately once
/// output exceeds [maxBytes].
class _PdfBoundedBytesSink implements Sink<List<int>> {
  _PdfBoundedBytesSink(this.maxBytes);

  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _totalBytes = 0;

  @override
  void add(List<int> data) {
    if (data.isEmpty) return;
    if (data.length > maxBytes - _totalBytes) {
      throw const _PdfDecompressionLimitExceeded();
    }
    _totalBytes += data.length;
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List toBytes() => _builder.takeBytes();
}
