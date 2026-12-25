import 'dart:convert';
import 'dart:typed_data';

/// Lightweight pure-Dart PDF 1.4 writer generating multi-page A4 documents
/// (595 × 842 pt) using standard Type1 `Helvetica` and `Helvetica-Bold` fonts.
///
/// Encoding note:
/// Standard PDF Type1 Helvetica supports ASCII/WinAnsi text only. This writer
/// escapes PDF string metacharacters, transliterates Turkish characters
/// (`çğıİöşüÇĞÖŞÜ`) cleanly, strips invisible bidi control characters, and
/// replaces unsupported non-Latin glyphs with `?` so the output PDF is always
/// strictly valid. Use CSV (UTF-8 BOM) or XLSX exports to preserve full UTF-8
/// Arabic and Turkish scripts.
class SimplePdfDocument {
  SimplePdfDocument({
    this.title,
    this.author = 'WhatMash',
    this.marginLeft = 44,
    this.marginRight = 44,
    this.marginTop = 48,
    this.marginBottom = 50,
  });

  /// A4 page width in PostScript points.
  static const double pageWidth = 595;

  /// A4 page height in PostScript points.
  static const double pageHeight = 842;

  final String? title;
  final String author;
  final double marginLeft;
  final double marginRight;
  final double marginTop;
  final double marginBottom;

  final List<StringBuffer> _pages = [];
  double _cursorY = pageHeight;

  double get contentWidth => pageWidth - marginLeft - marginRight;

  void _ensurePage() {
    if (_pages.isEmpty) {
      addPage();
    }
  }

  /// Starts a new blank A4 page and resets the vertical cursor to the top.
  void addPage() {
    _pages.add(StringBuffer());
    _cursorY = pageHeight - marginTop;
  }

  void _ensureSpace(double neededHeight) {
    _ensurePage();
    if (_cursorY - neededHeight < marginBottom) {
      addPage();
    }
  }

  StringBuffer get _currentBuffer {
    _ensurePage();
    return _pages.last;
  }

  /// Adds vertical whitespace in points.
  void addSpacing(double points) {
    if (points <= 0) return;
    _ensurePage();
    if (_cursorY - points < marginBottom) {
      addPage();
    } else {
      _cursorY -= points;
    }
  }

  /// Adds a prominent document title.
  void addTitle(String text, {double fontSize = 18}) {
    final lines = _wrapText(text, fontSize, contentWidth, bold: true);
    final lineHeight = fontSize * 1.3;
    _ensureSpace(lines.length * lineHeight + 6);
    for (final line in lines) {
      _drawText(
        line,
        x: marginLeft,
        y: _cursorY - fontSize,
        fontSize: fontSize,
        bold: true,
        r: 0.06,
        g: 0.46,
        b: 0.43,
      );
      _cursorY -= lineHeight;
    }
    _cursorY -= 4;
  }

  /// Adds a muted subtitle line.
  void addSubtitle(String text, {double fontSize = 10.5}) {
    final lines = _wrapText(text, fontSize, contentWidth);
    final lineHeight = fontSize * 1.35;
    _ensureSpace(lines.length * lineHeight + 4);
    for (final line in lines) {
      _drawText(
        line,
        x: marginLeft,
        y: _cursorY - fontSize,
        fontSize: fontSize,
        r: 0.35,
        g: 0.40,
        b: 0.46,
      );
      _cursorY -= lineHeight;
    }
    _cursorY -= 6;
  }

  /// Adds a bold section header with a subtle bottom rule.
  void addSectionHeader(String text, {double fontSize = 12.5}) {
    final lineHeight = fontSize * 1.35;
    _ensureSpace(lineHeight + 22);
    _cursorY -= 8;
    _drawText(
      sanitizeAscii(text),
      x: marginLeft,
      y: _cursorY - fontSize,
      fontSize: fontSize,
      bold: true,
      r: 0.08,
      g: 0.14,
      b: 0.20,
    );
    _cursorY -= lineHeight + 2;
    _drawLine(
      x1: marginLeft,
      y1: _cursorY,
      x2: pageWidth - marginRight,
      y2: _cursorY,
      lineWidth: 0.75,
      r: 0.06,
      g: 0.46,
      b: 0.43,
    );
    _cursorY -= 8;
  }

  /// Adds a thin horizontal divider line.
  void addDivider({double thickness = 0.5}) {
    _ensureSpace(10);
    _cursorY -= 3;
    _drawLine(
      x1: marginLeft,
      y1: _cursorY,
      x2: pageWidth - marginRight,
      y2: _cursorY,
      lineWidth: thickness,
      r: 0.80,
      g: 0.84,
      b: 0.88,
    );
    _cursorY -= 7;
  }

  /// Adds a key-value row with the key aligned left and value aligned right.
  void addKeyValueRow(
    String key,
    String value, {
    double fontSize = 9.5,
    bool boldValue = false,
  }) {
    final keyMaxWidth = contentWidth * 0.58;
    final valMaxWidth = contentWidth * 0.40;
    final keyLines = _wrapText(key, fontSize, keyMaxWidth);
    final valLines = _wrapText(value, fontSize, valMaxWidth, bold: boldValue);
    final rowLines = keyLines.length > valLines.length
        ? keyLines.length
        : valLines.length;
    final lineHeight = fontSize * 1.4;

    _ensureSpace(rowLines * lineHeight + 2);

    for (var i = 0; i < rowLines; i++) {
      final baselineY = _cursorY - fontSize;
      if (i < keyLines.length) {
        _drawText(
          keyLines[i],
          x: marginLeft,
          y: baselineY,
          fontSize: fontSize,
          r: 0.22,
          g: 0.27,
          b: 0.34,
        );
      }
      if (i < valLines.length) {
        final v = valLines[i];
        final estWidth = _estimateWidth(v, fontSize, bold: boldValue);
        final valX = (pageWidth - marginRight - estWidth).clamp(
          marginLeft + keyMaxWidth + 6,
          pageWidth - marginRight,
        );
        _drawText(
          v,
          x: valX,
          y: baselineY,
          fontSize: fontSize,
          bold: boldValue,
          r: 0.08,
          g: 0.12,
          b: 0.18,
        );
      }
      _cursorY -= lineHeight;
    }
    _cursorY -= 1.5;
  }

  /// Adds simple word-wrapped body text.
  void addParagraph(
    String text, {
    double fontSize = 9.5,
    bool bold = false,
    bool muted = false,
  }) {
    final paragraphs = text.replaceAll('\r\n', '\n').split('\n');
    final lineHeight = fontSize * 1.4;

    for (final para in paragraphs) {
      if (para.trim().isEmpty) {
        addSpacing(lineHeight * 0.5);
        continue;
      }
      final lines = _wrapText(para, fontSize, contentWidth, bold: bold);
      for (final line in lines) {
        _ensureSpace(lineHeight);
        _drawText(
          line,
          x: marginLeft,
          y: _cursorY - fontSize,
          fontSize: fontSize,
          bold: bold,
          r: muted ? 0.42 : 0.15,
          g: muted ? 0.47 : 0.20,
          b: muted ? 0.53 : 0.26,
        );
        _cursorY -= lineHeight;
      }
    }
    _cursorY -= 3;
  }

  /// Compiles the document into valid PDF 1.4 binary bytes with an exact
  /// byte-offset `xref` table, `startxref`, and `%%EOF` trailer.
  Uint8List build() {
    _ensurePage();

    final totalPages = _pages.length;
    final finalizedStreams = <String>[];
    for (var i = 0; i < totalPages; i++) {
      final buf = StringBuffer()..write(_pages[i].toString());
      // Append page footer.
      final footerText =
          'Generated by WhatMash  |  Page ${i + 1} of $totalPages';
      final footerEsc = escapePdfString(footerText);
      buf
        ..writeln('q')
        ..writeln('0.80 0.84 0.88 RG 0.4 w')
        ..writeln(
          '${_fmt(marginLeft)} ${_fmt(marginBottom - 12)} m '
          '${_fmt(pageWidth - marginRight)} ${_fmt(marginBottom - 12)} l S',
        )
        ..writeln('0.45 0.50 0.56 rg')
        ..writeln('BT')
        ..writeln('/F1 8 Tf')
        ..writeln('${_fmt(marginLeft)} ${_fmt(marginBottom - 24)} Td')
        ..writeln('($footerEsc) Tj')
        ..writeln('ET')
        ..writeln('Q');
      finalizedStreams.add(buf.toString());
    }

    // Object numbering:
    // 1: Catalog
    // 2: Pages
    // 3: Font /F1 (Helvetica)
    // 4: Font /F2 (Helvetica-Bold)
    // 5: Info dictionary
    // Then for each page i (0..totalPages-1):
    //   pageObj = 6 + i * 2
    //   contentObj = 7 + i * 2
    final pageObjectIds = <int>[];
    final objects = <int, List<int>>{};

    for (var i = 0; i < totalPages; i++) {
      pageObjectIds.add(6 + i * 2);
    }

    final kidsRef = pageObjectIds.map((id) => '$id 0 R').join(' ');

    objects[1] = latin1.encode('<< /Type /Catalog /Pages 2 0 R >>');
    objects[2] = latin1.encode(
      '<< /Type /Pages /Kids [ $kidsRef ] /Count $totalPages >>',
    );
    objects[3] = latin1.encode(
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica '
      '/Encoding /WinAnsiEncoding >>',
    );
    objects[4] = latin1.encode(
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold '
      '/Encoding /WinAnsiEncoding >>',
    );

    final infoParts = <String>[
      '  /Producer (WhatMash Pure-Dart PDF 1.4 Writer)',
    ];
    if (title != null && title!.trim().isNotEmpty) {
      infoParts.add('  /Title (${escapePdfString(title!)})');
    }
    if (author.trim().isNotEmpty) {
      infoParts.add('  /Author (${escapePdfString(author)})');
    }
    objects[5] = latin1.encode('<<\n${infoParts.join('\n')}\n>>');

    for (var i = 0; i < totalPages; i++) {
      final pageId = 6 + i * 2;
      final contentId = 7 + i * 2;
      final streamBytes = latin1.encode(finalizedStreams[i]);

      objects[pageId] = latin1.encode(
        '<< /Type /Page /Parent 2 0 R '
        '/MediaBox [0 0 ${_fmt(pageWidth)} ${_fmt(pageHeight)}] '
        '/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> '
        '/Contents $contentId 0 R >>',
      );

      final contentBuilder = BytesBuilder(copy: false)
        ..add(latin1.encode('<< /Length ${streamBytes.length} >>\nstream\n'))
        ..add(streamBytes)
        ..add(latin1.encode('\nendstream'));
      objects[contentId] = contentBuilder.toBytes();
    }

    final maxObjId = 5 + totalPages * 2;
    final out = BytesBuilder(copy: false);
    final offsets = List<int>.filled(maxObjId + 1, 0);

    // PDF 1.4 header with binary comment line.
    out.add(const [
      0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34, 0x0A, // %PDF-1.4\n
      0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A, // %<binary>\n
    ]);

    for (var id = 1; id <= maxObjId; id++) {
      offsets[id] = out.length;
      out
        ..add(latin1.encode('$id 0 obj\n'))
        ..add(objects[id]!)
        ..add(latin1.encode('\nendobj\n'));
    }

    final xrefOffset = out.length;
    final xrefBuf = StringBuffer()
      ..writeln('xref')
      ..writeln('0 ${maxObjId + 1}')
      ..write('0000000000 65535 f \n');
    for (var id = 1; id <= maxObjId; id++) {
      xrefBuf
        ..write(offsets[id].toString().padLeft(10, '0'))
        ..write(' 00000 n \n');
    }
    xrefBuf
      ..writeln('trailer')
      ..writeln('<< /Size ${maxObjId + 1} /Root 1 0 R /Info 5 0 R >>')
      ..writeln('startxref')
      ..writeln('$xrefOffset')
      ..writeln('%%EOF');

    out.add(latin1.encode(xrefBuf.toString()));
    return out.toBytes();
  }

  /// Escapes a sanitized ASCII string for safe inclusion inside PDF `(...)`.
  static String escapePdfString(String input) {
    final safe = sanitizeAscii(input);
    return safe
        .replaceAll('\\', r'\\')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)');
  }

  /// Converts [input] into strictly printable ASCII (`0x20..0x7E`),
  /// transliterating Turkish characters and common punctuation while replacing
  /// unsupported non-Latin glyphs with `?`.
  static String sanitizeAscii(String input) {
    final buf = StringBuffer();
    for (final rune in input.runes) {
      switch (rune) {
        // Turkish transliteration
        case 0x00E7: // ç
          buf.write('c');
        case 0x00C7: // Ç
          buf.write('C');
        case 0x011F: // ğ
          buf.write('g');
        case 0x011E: // Ğ
          buf.write('G');
        case 0x0131: // ı
          buf.write('i');
        case 0x0130: // İ
          buf.write('I');
        case 0x00F6: // ö
          buf.write('o');
        case 0x00D6: // Ö
          buf.write('O');
        case 0x015F: // ş
          buf.write('s');
        case 0x015E: // Ş
          buf.write('S');
        case 0x00FC: // ü
          buf.write('u');
        case 0x00DC: // Ü
          buf.write('U');
        // Common currency & punctuation
        case 0x20BA: // ₺
          buf.write('TRY ');
        case 0x20AC: // €
          buf.write('EUR ');
        case 0x00A3: // £
          buf.write('GBP ');
        case 0x2013: // –
        case 0x2014: // —
        case 0x2212: // −
          buf.write('-');
        case 0x2018: // ‘
        case 0x2019: // ’
          buf.write("'");
        case 0x201C: // “
        case 0x201D: // ”
          buf.write('"');
        case 0x2026: // …
          buf.write('...');
        case 0x00D7: // ×
          buf.write('x');
        case 0x2022: // •
          buf.write('*');
        case 0x00A0: // NBSP
        case 0x0009: // tab
        case 0x000A: // LF
          buf.write(' ');
        case 0x000D: // CR
          break;
        // Strip invisible bidi marks & zero-width characters
        case 0x061C:
        case 0x200B:
        case 0x200C:
        case 0x200D:
        case 0x200E:
        case 0x200F:
        case 0x202A:
        case 0x202B:
        case 0x202C:
        case 0x202D:
        case 0x202E:
        case 0xFEFF:
          break;
        default:
          if (rune >= 0x20 && rune <= 0x7E) {
            buf.writeCharCode(rune);
          } else {
            buf.write('?');
          }
      }
    }
    return buf.toString();
  }

  void _drawText(
    String text, {
    required double x,
    required double y,
    required double fontSize,
    bool bold = false,
    double r = 0,
    double g = 0,
    double b = 0,
  }) {
    final fontKey = bold ? '/F2' : '/F1';
    final escaped = escapePdfString(text);
    _currentBuffer
      ..writeln('q')
      ..writeln('${_fmt(r)} ${_fmt(g)} ${_fmt(b)} rg')
      ..writeln('BT')
      ..writeln('$fontKey ${_fmt(fontSize)} Tf')
      ..writeln('${_fmt(x)} ${_fmt(y)} Td')
      ..writeln('($escaped) Tj')
      ..writeln('ET')
      ..writeln('Q');
  }

  void _drawLine({
    required double x1,
    required double y1,
    required double x2,
    required double y2,
    double lineWidth = 0.5,
    double r = 0.7,
    double g = 0.7,
    double b = 0.7,
  }) {
    _currentBuffer
      ..writeln('q')
      ..writeln('${_fmt(r)} ${_fmt(g)} ${_fmt(b)} RG ${_fmt(lineWidth)} w')
      ..writeln('${_fmt(x1)} ${_fmt(y1)} m ${_fmt(x2)} ${_fmt(y2)} l S')
      ..writeln('Q');
  }

  List<String> _wrapText(
    String rawText,
    double fontSize,
    double maxWidth, {
    bool bold = false,
  }) {
    final clean = sanitizeAscii(rawText).trim();
    if (clean.isEmpty) return const [''];

    final words = clean.split(RegExp(r'\s+'));
    final lines = <String>[];
    var current = '';

    for (final word in words) {
      final candidate = current.isEmpty ? word : '$current $word';
      if (_estimateWidth(candidate, fontSize, bold: bold) <= maxWidth) {
        current = candidate;
        continue;
      }

      if (current.isNotEmpty) {
        lines.add(current);
        current = '';
      }

      // Hard-break single words wider than maxWidth.
      if (_estimateWidth(word, fontSize, bold: bold) > maxWidth) {
        final avgCharW = fontSize * (bold ? 0.56 : 0.52);
        final maxChars = (maxWidth / avgCharW).floor().clamp(1, word.length);
        var idx = 0;
        while (idx < word.length) {
          final end = (idx + maxChars).clamp(0, word.length);
          final slice = word.substring(idx, end);
          if (end < word.length) {
            lines.add(slice);
          } else {
            current = slice;
          }
          idx = end;
        }
      } else {
        current = word;
      }
    }

    if (current.isNotEmpty) {
      lines.add(current);
    }
    return lines.isEmpty ? const [''] : lines;
  }

  double _estimateWidth(String text, double fontSize, {bool bold = false}) {
    final factor = bold ? 0.56 : 0.52;
    return text.length * fontSize * factor;
  }

  String _fmt(double value) {
    if (value == value.roundToDouble()) return value.toInt().toString();
    return value.toStringAsFixed(2);
  }
}
