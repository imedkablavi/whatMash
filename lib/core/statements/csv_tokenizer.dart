import 'dart:convert';
import 'dart:typed_data';

import '../currency.dart';
import 'statement_models.dart';

/// Windows-1254 (Turkish) code page mapping for bytes 0x80..0xFF.
const Map<int, int> _windows1254Overrides = {
  0x80: 0x20AC, // €
  0x82: 0x201A, // ‚
  0x83: 0x0192, // ƒ
  0x84: 0x201E, // „
  0x85: 0x2026, // …
  0x86: 0x2020, // †
  0x87: 0x2021, // ‡
  0x88: 0x02C6, // ˆ
  0x89: 0x2030, // ‰
  0x8A: 0x0160, // Š
  0x8B: 0x2039, // ‹
  0x8C: 0x0152, // Œ
  0x91: 0x2018, // ‘
  0x92: 0x2019, // ’
  0x93: 0x201C, // “
  0x94: 0x201D, // ”
  0x95: 0x2022, // •
  0x96: 0x2013, // –
  0x97: 0x2014, // —
  0x98: 0x02DC, // ˜
  0x99: 0x2122, // ™
  0x9A: 0x0161, // š
  0x9B: 0x203A, // ›
  0x9C: 0x0153, // œ
  0x9F: 0x0178, // Ÿ
  0xD0: 0x011E, // Ğ
  0xDD: 0x0130, // İ
  0xDE: 0x015E, // Ş
  0xF0: 0x011F, // ğ
  0xFD: 0x0131, // ı
  0xFE: 0x015F, // ş
};

/// Decodes raw statement bytes into text.
///
/// Strips UTF-8 BOM if present, attempts strict UTF-8 decoding, and falls back
/// to Windows-1254 (Turkish) / Latin-1 so Turkish bank exports (`ğĞşŞıİöÖüÜçÇ`)
/// never get corrupted.
String decodeStatementBytes(Uint8List bytes) {
  if (bytes.isEmpty) return '';

  var offset = 0;
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    offset = 3;
  }

  final payload = offset == 0 ? bytes : Uint8List.sublistView(bytes, offset);

  try {
    return utf8.decode(payload, allowMalformed: false);
  } on FormatException {
    final buffer = StringBuffer();
    for (var i = 0; i < payload.length; i++) {
      final b = payload[i];
      final mapped = b >= 0x80 ? (_windows1254Overrides[b] ?? b) : b;
      buffer.writeCharCode(mapped);
    }
    return buffer.toString();
  }
}

/// Converts Turkish uppercase/lowercase properly (`İ` -> `i`, `I` -> `ı`).
String turkishToLower(String input) {
  if (input.isEmpty) return input;
  final buffer = StringBuffer();
  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    if (ch == 'İ') {
      buffer.write('i');
    } else if (ch == 'I') {
      buffer.write('ı');
    } else {
      buffer.write(ch.toLowerCase());
    }
  }
  return buffer.toString();
}

/// Lowercases and folds Turkish diacritics for resilient header/keyword matching.
String foldForMatch(String input) {
  final lowered = turkishToLower(input);
  return lowered
      .replaceAll('ı', 'i')
      .replaceAll('ğ', 'g')
      .replaceAll('ş', 's')
      .replaceAll('ö', 'o')
      .replaceAll('ü', 'u')
      .replaceAll('ç', 'c')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Normalizes Arabic-Indic and Persian digits and decimal/group separators.
String normalizeDigits(String input) {
  const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
  const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
  final buffer = StringBuffer();
  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    final ai = arabicDigits.indexOf(ch);
    if (ai >= 0) {
      buffer.write(ai);
      continue;
    }
    final pi = persianDigits.indexOf(ch);
    if (pi >= 0) {
      buffer.write(pi);
      continue;
    }
    if (ch == '٫') {
      buffer.write('.');
    } else if (ch == '٬') {
      buffer.write(',');
    } else {
      buffer.write(ch);
    }
  }
  return buffer.toString();
}

/// Counts unquoted occurrences of [delimiter] in a single line.
int _countUnquotedDelimiter(String line, String delimiter) {
  var inQuotes = false;
  var count = 0;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == '"') {
      if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
        i++;
      } else {
        inQuotes = !inQuotes;
      }
    } else if (!inQuotes && ch == delimiter) {
      count++;
    }
  }
  return count;
}

/// Default hard bounds for CSV parsing to prevent OOM on hostile inputs.
const int maxCsvRows = 50000;
const int maxCsvColumns = 128;
const int maxCsvFieldLength = 16384;

/// Output of bounded CSV tokenization.
class CsvParseResult {
  const CsvParseResult({required this.rows, this.warnings = const []});

  final List<List<String>> rows;
  final List<String> warnings;
}

/// Detects the most consistent CSV delimiter (`;`, `,`, or `\t`) across top rows.
///
/// Accounts for Turkish decimal commas (e.g. `1.250,50`) inside `;`- or
/// `\t`-delimited exports by scoring recognized statement headers alongside
/// row consistency and delimiter frequency.
String detectDelimiter(String text) {
  const candidates = [';', '\t', ','];
  final sample = text.length > 65536 ? text.substring(0, 65536) : text;
  final lines = sample
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .take(40)
      .toList();

  if (lines.isEmpty) return ';';

  final decimalCommaInSemicolonLine = RegExp(
    r'\d,\d{1,2}(?:\s*(?:TL|TRY|USD|B|A|DR|CR|BORÇ|BORC|ALACAK))?\s*(?:;|$)',
    caseSensitive: false,
  );
  final decimalCommaInTabLine = RegExp(
    r'\d,\d{1,2}(?:\s*(?:TL|TRY|USD|B|A|DR|CR|BORÇ|BORC|ALACAK))?\s*(?:\t|$)',
    caseSensitive: false,
  );

  var bestDelimiter = ';';
  var bestScore = -1.0;

  for (final delim in candidates) {
    final counts = lines
        .map((l) => _countUnquotedDelimiter(l, delim))
        .where((c) => c > 0)
        .toList();
    if (counts.isEmpty) continue;

    final freq = <int, int>{};
    for (final c in counts) {
      freq[c] = (freq[c] ?? 0) + 1;
    }

    var modeCount = 0;
    var modeFreq = 0;
    freq.forEach((cols, f) {
      if (f > modeFreq || (f == modeFreq && cols > modeCount)) {
        modeFreq = f;
        modeCount = cols;
      }
    });

    // Strongest signal: how well splitting candidate lines produces recognized
    // statement column headers (date, description, amount, balance, etc.).
    var maxHeaderScore = 0;
    for (final line in lines) {
      if (_countUnquotedDelimiter(line, delim) < 1) continue;
      final split = _splitSingleLineRespectingQuotes(line, delim);
      final hScore = scoreHeaderRow(split);
      if (hScore > maxHeaderScore) maxHeaderScore = hScore;
    }

    var decimalCommaBonus = 0.0;
    if (delim == ';') {
      final hits = lines
          .where(
            (l) => l.contains(';') && decimalCommaInSemicolonLine.hasMatch(l),
          )
          .length;
      decimalCommaBonus = hits * 3.0;
    } else if (delim == '\t') {
      final hits = lines
          .where((l) => l.contains('\t') && decimalCommaInTabLine.hasMatch(l))
          .length;
      decimalCommaBonus = hits * 3.0;
    }

    final coverage = counts.length / lines.length;
    final consistency = modeFreq / counts.length;
    final avgCount = counts.reduce((a, b) => a + b) / counts.length;
    final score =
        (maxHeaderScore * 6.0) +
        (modeFreq * 2.5) +
        (consistency * 4.0) +
        (coverage * 6.0) +
        (avgCount * 1.2) +
        decimalCommaBonus;

    if (score > bestScore) {
      bestScore = score;
      bestDelimiter = delim;
    }
  }

  return bestDelimiter;
}

List<String> _splitSingleLineRespectingQuotes(String line, String delimiter) {
  final out = <String>[];
  final buf = StringBuffer();
  var inQuotes = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == '"') {
      if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
        buf.write('"');
        i++;
      } else {
        inQuotes = !inQuotes;
      }
    } else if (!inQuotes && ch == delimiter) {
      out.add(buf.toString().trim());
      buf.clear();
    } else {
      buf.write(ch);
    }
  }
  out.add(buf.toString().trim());
  return out;
}

/// Full RFC-4180 CSV parser supporting quoted fields, escaped quotes (`""`),
/// and embedded newlines. Drops completely empty lines and enforces hard
/// bounds on row count, column count, and field length.
CsvParseResult parseCsvRowsBounded(
  String text, {
  String? delimiter,
  int maxRows = maxCsvRows,
  int maxColumns = maxCsvColumns,
  int maxFieldLength = maxCsvFieldLength,
}) {
  if (text.isEmpty) return const CsvParseResult(rows: []);
  final sep = delimiter ?? detectDelimiter(text);
  final sepUnit = sep.codeUnitAt(0);

  final rows = <List<String>>[];
  var currentRow = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var i = 0;
  final len = text.length;

  void writeCodeUnit(int code) {
    if (field.length >= maxFieldLength) {
      throw const _CsvLimitException('csv_field_limit_exceeded');
    }
    field.writeCharCode(code);
  }

  void finishField() {
    if (currentRow.length >= maxColumns) {
      throw const _CsvLimitException('csv_column_limit_exceeded');
    }
    currentRow.add(field.toString().trim());
    field.clear();
  }

  void finishRow() {
    finishField();
    final hasContent = currentRow.any((cell) => cell.isNotEmpty);
    if (hasContent) {
      if (rows.length >= maxRows) {
        throw const _CsvLimitException('csv_row_limit_exceeded');
      }
      rows.add(currentRow);
    }
    currentRow = <String>[];
  }

  try {
    while (i < len) {
      final code = text.codeUnitAt(i);
      if (inQuotes) {
        if (code == 0x22 /* " */ ) {
          if (i + 1 < len && text.codeUnitAt(i + 1) == 0x22) {
            if (field.length >= maxFieldLength) {
              throw const _CsvLimitException('csv_field_limit_exceeded');
            }
            field.write('"');
            i += 2;
          } else {
            inQuotes = false;
            i++;
          }
        } else {
          writeCodeUnit(code);
          i++;
        }
        continue;
      }

      if (code == 0x22 /* " */ && field.isEmpty) {
        inQuotes = true;
        i++;
      } else if (code == sepUnit) {
        finishField();
        i++;
      } else if (code == 0x0D /* \r */ ) {
        finishRow();
        if (i + 1 < len && text.codeUnitAt(i + 1) == 0x0A /* \n */ ) {
          i += 2;
        } else {
          i++;
        }
      } else if (code == 0x0A /* \n */ ) {
        finishRow();
        i++;
      } else {
        writeCodeUnit(code);
        i++;
      }
    }

    if (field.isNotEmpty || currentRow.isNotEmpty) {
      finishRow();
    }
  } on _CsvLimitException catch (e) {
    return CsvParseResult(rows: const [], warnings: [e.warning]);
  }

  return CsvParseResult(rows: rows);
}

class _CsvLimitException implements Exception {
  const _CsvLimitException(this.warning);
  final String warning;
}

/// Full RFC-4180 CSV parser supporting quoted fields, escaped quotes (`""`),
/// and embedded newlines. Drops completely empty lines.
List<List<String>> parseCsvRows(String text, {String? delimiter}) {
  return parseCsvRowsBounded(text, delimiter: delimiter).rows;
}

final RegExp _dmyRegex = RegExp(
  r'^(\d{1,2})[./\-](\d{1,2})[./\-](\d{4})(?:[\sT]+(\d{1,2}):(\d{2})(?::(\d{2}))?)?$',
);
final RegExp _ymdRegex = RegExp(
  r'^(\d{4})[./\-](\d{1,2})[./\-](\d{1,2})(?:[\sT]+(\d{1,2}):(\d{2})(?::(\d{2}))?)?$',
);
final RegExp _excelSerialRegex = RegExp(r'^(\d{5})(?:\.(\d+))?$');

/// Parses common bank statement date formats and Excel serial numbers.
///
/// Supported:
/// - `DD.MM.YYYY`, `DD/MM/YYYY`, `DD-MM-YYYY` (optional `HH:mm(:ss)`)
/// - `YYYY-MM-DD`, `YYYY/MM/DD`, `YYYY.MM.DD` (optional `HH:mm(:ss)`)
/// - Excel serial numbers (e.g. `45658` or `45658.5`)
///
/// Returns `null` on missing, invalid, or impossible calendar dates.
/// Never fabricates a date.
DateTime? parseStatementDate(String raw) {
  final cleaned = normalizeDigits(raw).trim();
  if (cleaned.isEmpty) return null;

  DateTime? validate(
    int year,
    int month,
    int day,
    int hour,
    int minute,
    int second,
  ) {
    if (year < 1950 || year > 2100) return null;
    if (month < 1 || month > 12) return null;
    if (day < 1 || day > 31) return null;
    if (hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59) {
      return null;
    }
    final dt = DateTime(year, month, day, hour, minute, second);
    if (dt.year != year || dt.month != month || dt.day != day) return null;
    return dt;
  }

  final dmy = _dmyRegex.firstMatch(cleaned);
  if (dmy != null) {
    final day = int.parse(dmy.group(1)!);
    final month = int.parse(dmy.group(2)!);
    final year = int.parse(dmy.group(3)!);
    final hour = dmy.group(4) != null ? int.parse(dmy.group(4)!) : 0;
    final minute = dmy.group(5) != null ? int.parse(dmy.group(5)!) : 0;
    final second = dmy.group(6) != null ? int.parse(dmy.group(6)!) : 0;
    return validate(year, month, day, hour, minute, second);
  }

  final ymd = _ymdRegex.firstMatch(cleaned);
  if (ymd != null) {
    final year = int.parse(ymd.group(1)!);
    final month = int.parse(ymd.group(2)!);
    final day = int.parse(ymd.group(3)!);
    final hour = ymd.group(4) != null ? int.parse(ymd.group(4)!) : 0;
    final minute = ymd.group(5) != null ? int.parse(ymd.group(5)!) : 0;
    final second = ymd.group(6) != null ? int.parse(ymd.group(6)!) : 0;
    return validate(year, month, day, hour, minute, second);
  }

  final serialMatch = _excelSerialRegex.firstMatch(cleaned);
  if (serialMatch != null) {
    final days = int.tryParse(serialMatch.group(1)!);
    if (days == null || days < 20000 || days > 73415) return null;
    // Account for Excel's 1900 leap-year bug (1900-02-29 does not exist).
    final epoch = DateTime.utc(1899, 12, 30);
    final date = epoch.add(Duration(days: days));
    var hour = 0;
    var minute = 0;
    var second = 0;
    final fracStr = serialMatch.group(2);
    if (fracStr != null && fracStr.isNotEmpty) {
      final frac = double.tryParse('0.$fracStr');
      if (frac != null && frac >= 0 && frac < 1) {
        final totalSeconds = (frac * 86400).round();
        hour = (totalSeconds ~/ 3600).clamp(0, 23);
        minute = ((totalSeconds % 3600) ~/ 60).clamp(0, 59);
        second = (totalSeconds % 60).clamp(0, 59);
      }
    }
    return validate(date.year, date.month, date.day, hour, minute, second);
  }

  return null;
}

class _ParsedAmountDetail {
  const _ParsedAmountDetail({
    required this.minor,
    required this.hasExplicitSign,
    required this.isNegativeMarker,
    required this.isPositiveMarker,
  });

  final int minor;
  final bool hasExplicitSign;
  final bool isNegativeMarker;
  final bool isPositiveMarker;
}

final RegExp _currencyStripRegex = RegExp(
  r'(?:US\$|₺|\$|\b(?:TRY|TL|TRL|USD)\b)',
  caseSensitive: false,
);
final RegExp _trailingNegMarkerRegex = RegExp(
  r'(?:\s+|\b)(BORÇ|BORC|DR|DEBIT|ÇIKIŞ|CIKIS|B|D)$',
  caseSensitive: false,
);
final RegExp _leadingNegMarkerRegex = RegExp(
  r'^(BORÇ|BORC|DR|DEBIT|ÇIKIŞ|CIKIS|B|D)(?:\s+|\b)',
  caseSensitive: false,
);
final RegExp _trailingPosMarkerRegex = RegExp(
  r'(?:\s+|\b)(ALACAK|CR|CREDIT|GİRİŞ|GIRIS|A|C)$',
  caseSensitive: false,
);
final RegExp _leadingPosMarkerRegex = RegExp(
  r'^(ALACAK|CR|CREDIT|GİRİŞ|GIRIS|A|C)(?:\s+|\b)',
  caseSensitive: false,
);

_ParsedAmountDetail? _parseAmountDetail(
  String raw, {
  String? decimalSeparator,
}) {
  var s = normalizeDigits(raw)
      .replaceAll('\u00A0', ' ')
      .replaceAll('\u2212', '-') // Unicode minus
      .replaceAll('\u2013', '-') // En dash
      .trim();

  if (s.isEmpty ||
      s == '-' ||
      s == '--' ||
      s == '—' ||
      s.toUpperCase() == 'N/A') {
    return null;
  }

  // Strip currency codes/symbols FIRST so 'USD' doesn't match trailing 'D'.
  s = s
      .replaceAll(_currencyStripRegex, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (s.isEmpty) return null;

  var negMarker = false;
  var posMarker = false;

  // Accounting parentheses: (250.00)
  if (s.startsWith('(') && s.endsWith(')')) {
    negMarker = true;
    s = s.substring(1, s.length - 1).trim();
  }

  // Trailing/leading textual debit/credit markers (use Turkish uppercase safe fold).
  final foldedUpper = foldForMatch(s).toUpperCase();
  // Match against original trimmed string using ASCII-folded helper for reliability.
  String? stripMarker(RegExp re, String target) {
    final m = re.firstMatch(target);
    if (m == null) return null;
    return target.replaceRange(m.start, m.end, '').trim();
  }

  if (foldedUpper.isNotEmpty) {
    final afterTrailNeg = stripMarker(_trailingNegMarkerRegex, foldedUpper);
    if (afterTrailNeg != null) {
      negMarker = true;
      s = afterTrailNeg;
    } else {
      final afterTrailPos = stripMarker(_trailingPosMarkerRegex, foldedUpper);
      if (afterTrailPos != null) {
        posMarker = true;
        s = afterTrailPos;
      } else {
        final afterLeadNeg = stripMarker(_leadingNegMarkerRegex, foldedUpper);
        if (afterLeadNeg != null) {
          negMarker = true;
          s = afterLeadNeg;
        } else {
          final afterLeadPos = stripMarker(_leadingPosMarkerRegex, foldedUpper);
          if (afterLeadPos != null) {
            posMarker = true;
            s = afterLeadPos;
          } else {
            s = foldedUpper;
          }
        }
      }
    }
  }

  s = s.replaceAll(' ', '');
  if (s.isEmpty) return null;

  // Check leading / trailing +/- signs.
  if (s.startsWith('-')) {
    negMarker = true;
    s = s.substring(1);
  } else if (s.startsWith('+')) {
    posMarker = true;
    s = s.substring(1);
  }

  if (s.endsWith('-')) {
    negMarker = true;
    s = s.substring(0, s.length - 1);
  } else if (s.endsWith('+')) {
    posMarker = true;
    s = s.substring(0, s.length - 1);
  }

  // Contradictory sign & marker -> ambiguous!
  if (negMarker && posMarker) return null;
  if (s.isEmpty || !RegExp(r'^[0-9.,]+$').hasMatch(s)) return null;

  final normalized = _normalizeNumericString(
    s,
    decimalSeparator: decimalSeparator,
  );
  if (normalized == null) return null;

  final parts = normalized.split('.');
  if (parts.length > 2) return null;

  final wholeStr = parts[0].isEmpty ? '0' : parts[0];
  if (!RegExp(r'^[0-9]+$').hasMatch(wholeStr)) return null;
  final whole = int.tryParse(wholeStr);
  if (whole == null) return null;

  var fracMinor = 0;
  if (parts.length == 2) {
    final fracStr = parts[1];
    if (!RegExp(r'^[0-9]*$').hasMatch(fracStr)) return null;
    if (fracStr.length == 1) {
      fracMinor = int.parse(fracStr) * 10;
    } else if (fracStr.length == 2) {
      fracMinor = int.parse(fracStr);
    } else if (fracStr.length > 2) {
      final base = int.parse(fracStr.substring(0, 2));
      final roundDigit = int.parse(fracStr[2]);
      fracMinor = base + (roundDigit >= 5 ? 1 : 0);
    }
  }

  // Guard against integer overflow on absurd values.
  if (whole > 90000000000000000) return null;
  final absMinor = whole * 100 + fracMinor;
  final signed = negMarker && absMinor != 0 ? -absMinor : absMinor;

  return _ParsedAmountDetail(
    minor: signed,
    hasExplicitSign: negMarker || posMarker,
    isNegativeMarker: negMarker,
    isPositiveMarker: posMarker,
  );
}

String? _normalizeNumericString(String s, {String? decimalSeparator}) {
  final lastDot = s.lastIndexOf('.');
  final lastComma = s.lastIndexOf(',');

  if (decimalSeparator == ',' || decimalSeparator == '.') {
    final dec = decimalSeparator!;
    final grp = dec == ',' ? '.' : ',';
    if (s.contains(dec)) {
      final decCount = dec.allMatches(s).length;
      if (decCount > 1) return null;
      final split = s.split(dec);
      final intPart = split[0];
      final fracPart = split[1];
      if (fracPart.contains(grp)) return null;
      final cleanedInt = intPart.contains(grp)
          ? _stripValidGrouping(intPart, grp)
          : intPart;
      if (cleanedInt == null) return null;
      return '$cleanedInt.$fracPart';
    } else if (s.contains(grp)) {
      final cleanedInt = _stripValidGrouping(s, grp);
      if (cleanedInt == null) return null;
      return cleanedInt;
    }
    return s;
  }

  if (lastDot >= 0 && lastComma >= 0) {
    final dec = lastComma > lastDot ? ',' : '.';
    final grp = dec == ',' ? '.' : ',';
    if (dec.allMatches(s).length > 1) return null;
    final split = s.split(dec);
    final cleanedInt = _stripValidGrouping(split[0], grp);
    if (cleanedInt == null || split[1].contains(grp)) return null;
    return '$cleanedInt.${split[1]}';
  }

  if (lastComma >= 0) {
    final occurrences = ','.allMatches(s).length;
    final after = s.length - lastComma - 1;
    if (occurrences == 1 && after <= 2) {
      return s.replaceAll(',', '.');
    }
    if (after == 3) {
      return _stripValidGrouping(s, ',');
    }
    return null;
  }

  if (lastDot >= 0) {
    final occurrences = '.'.allMatches(s).length;
    final after = s.length - lastDot - 1;
    if (occurrences == 1 && after <= 2) {
      return s;
    }
    if (after == 3) {
      return _stripValidGrouping(s, '.');
    }
    return null;
  }

  return s;
}

String? _stripValidGrouping(String intPart, String sep) {
  final groups = intPart.split(sep);
  if (groups.isEmpty || groups[0].isEmpty || groups[0].length > 3) return null;
  if (!RegExp(r'^[0-9]+$').hasMatch(groups[0])) return null;
  for (var i = 1; i < groups.length; i++) {
    if (groups[i].length != 3 || !RegExp(r'^[0-9]{3}$').hasMatch(groups[i])) {
      return null;
    }
  }
  return groups.join();
}

/// Parses a monetary string into exact signed integer minor units
/// (100 minor units == 1.00 major unit) without floating-point inaccuracy.
///
/// Supports `1.250,50`, `-2.000,00`, `1,250.50`, `(250.00)`, trailing `-`,
/// `B`/`Borç`/`DR` (negative), `A`/`Alacak`/`CR` (positive), and strips
/// `TRY`/`TL`/`₺`/`USD`/`$`. Returns `null` on blank or ambiguous strings.
int? parseSignedMinor(String raw, {String? decimalSeparator}) {
  return _parseAmountDetail(raw, decimalSeparator: decimalSeparator)?.minor;
}

final RegExp _fullIbanRegex = RegExp(
  r'\b(TR\d{2}(?:\s?\d{4}){5}\s?\d{2})\b',
  caseSensitive: false,
);
final RegExp _maskedIbanRegex = RegExp(
  r'\b(TR\d{0,2}[\*X\.\-]{2,}[\d\*\sX\.\-]{0,24}\d{2,6})\b',
  caseSensitive: false,
);
final RegExp _explicitAccountRegex = RegExp(
  r'(?:hesap\s*(?:no|numarası|numarasi|num)|account\s*(?:no|number|#)|رقم\s*الحساب)\s*[:=\-#]?\s*([A-Z0-9\-\*\/]{4,})',
  caseSensitive: false,
);
final RegExp _maskedAccountRegex = RegExp(
  r'(\*{2,}[\-\s]?\d{3,8}|\d{2,6}\*{2,}\d{3,6}|X{2,}[\-\s]?\d{3,8})',
  caseSensitive: false,
);

/// Extracts a Turkish IBAN, explicit `Hesap No`, or masked account identifier.
String? extractAccountIdentifier(String text) {
  if (text.trim().isEmpty) return null;

  final iban = _fullIbanRegex.firstMatch(text);
  if (iban != null) {
    return iban.group(1)!.replaceAll(RegExp(r'\s+'), '').toUpperCase();
  }

  final explicit = _explicitAccountRegex.firstMatch(text);
  if (explicit != null) {
    final candidate = explicit.group(1)!.trim();
    if (RegExp(r'[\d\*]').hasMatch(candidate)) {
      return candidate.toUpperCase();
    }
  }

  final maskedIban = _maskedIbanRegex.firstMatch(text);
  if (maskedIban != null) {
    return maskedIban.group(1)!.replaceAll(RegExp(r'\s+'), '').toUpperCase();
  }

  final masked = _maskedAccountRegex.firstMatch(text);
  if (masked != null) {
    return masked.group(1)!.replaceAll(RegExp(r'\s+'), '').toUpperCase();
  }

  return null;
}

/// Returns the last 4–6 significant digits of an account identifier for safe
/// comparison across full IBANs and masked account numbers.
String normalizeAccountTail(String id) {
  final digits = id.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) {
    return id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
  }
  if (digits.length >= 6) {
    return digits.substring(digits.length - 6);
  }
  return digits;
}

final RegExp _tryWordRegex = RegExp(
  r'(?:₺|\b(?:TRY|TL|TRL)\b|turk\s*lirasi)',
  caseSensitive: false,
);
final RegExp _usdWordRegex = RegExp(
  r'(?:US\$|\$|\b(?:USD|DOLAR|DOLLAR|DOLARI)\b|abd\s*dolari|amerikan\s*dolari)',
  caseSensitive: false,
);

/// Detects TRY or USD explicitly from [text].
///
/// Returns `null` when absent or when BOTH TRY and USD appear ambiguously.
CurrencyCode? detectCurrencyCode(String text) {
  if (text.trim().isEmpty) return null;
  final folded = foldForMatch(text);
  final hasTry = _tryWordRegex.hasMatch(folded);
  final hasUsd = _usdWordRegex.hasMatch(folded);

  if (hasTry && hasUsd) return null;
  if (hasTry) return CurrencyCode.tryCurrency;
  if (hasUsd) return CurrencyCode.usd;
  return null;
}

/// Normalizes a description for fuzzy duplicate matching: Turkish-aware
/// lowercasing, punctuation stripping, and whitespace collapsing.
String normalizeDescription(String raw) {
  if (raw.trim().isEmpty) return '';
  final lowered = turkishToLower(raw);
  final cleaned = lowered.replaceAll(
    RegExp(r'[^\p{L}\p{N}\s]', unicode: true),
    ' ',
  );
  return cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Detects whether a textual direction indicator means credit or debit.
/// Returns `1` for credit, `-1` for debit, or `0` if ambiguous/unknown.
int parseDirectionToken(String raw) {
  final folded = foldForMatch(raw);
  if (folded.isEmpty) return 0;
  if (folded == 'a' ||
      folded == 'c' ||
      folded == 'cr' ||
      folded == 'credit' ||
      folded == 'alacak' ||
      folded == 'giris' ||
      folded == 'yatirilan' ||
      folded == 'in' ||
      folded == '+' ||
      folded == 'ايداع' ||
      folded == 'إيداع' ||
      folded == 'دائن') {
    return 1;
  }
  if (folded == 'b' ||
      folded == 'd' ||
      folded == 'dr' ||
      folded == 'debit' ||
      folded == 'borc' ||
      folded == 'cikis' ||
      folded == 'cekilen' ||
      folded == 'out' ||
      folded == '-' ||
      folded == 'سحب' ||
      folded == 'مدين') {
    return -1;
  }
  return 0;
}

/// Builds deduplicated cell keys matching [headers] so raw cells are never lost.
List<String> buildRawCellKeys(List<String> headers, int minWidth) {
  final width = headers.length > minWidth ? headers.length : minWidth;
  final seen = <String, int>{};
  final keys = <String>[];
  for (var i = 0; i < width; i++) {
    final base = (i < headers.length && headers[i].trim().isNotEmpty)
        ? headers[i].trim()
        : 'col_${i + 1}';
    final count = (seen[base] ?? 0) + 1;
    seen[base] = count;
    keys.add(count == 1 ? base : '${base}_$count');
  }
  return keys;
}

/// Shared row builder used by CSV, Excel, and bank-specific parsers.
///
/// Preserves original descriptions and `rawCells` so users can manually remap
/// columns without altering the source document. Never silently guesses
/// direction, currency, or amount.
List<ParsedStatementRow> buildRowsFromRawTable({
  required List<String> headers,
  required List<List<String>> rawDataRows,
  required ColumnMappingConfig mapping,
  CurrencyCode? defaultCurrency,
  String? sectionText,
}) {
  final sectionCurrency =
      mapping.defaultCurrency ??
      defaultCurrency ??
      (sectionText != null ? detectCurrencyCode(sectionText) : null);

  // Check whether a signedAmount column actually contains sign information anywhere.
  var signedColHasAnySign = false;
  if (mapping.signedAmountColumn != null && mapping.directionColumn == null) {
    final idx = mapping.signedAmountColumn!;
    for (final row in rawDataRows) {
      if (idx >= 0 && idx < row.length) {
        final detail = _parseAmountDetail(
          row[idx],
          decimalSeparator: mapping.decimalSeparator,
        );
        if (detail != null && detail.hasExplicitSign) {
          signedColHasAnySign = true;
          break;
        }
      }
    }
  }

  String cellAt(List<String> row, int? colIndex) {
    if (colIndex == null || colIndex < 0 || colIndex >= row.length) return '';
    return row[colIndex].trim();
  }

  final result = <ParsedStatementRow>[];
  for (var rowIndex = 0; rowIndex < rawDataRows.length; rowIndex++) {
    final rawRow = rawDataRows[rowIndex];
    final keys = buildRawCellKeys(headers, rawRow.length);
    final rawCells = <String, String>{};
    for (var c = 0; c < rawRow.length; c++) {
      rawCells[keys[c]] = rawRow[c];
    }

    final reasons = <String>[];

    // Dates
    final rawDate = cellAt(rawRow, mapping.dateColumn);
    final transactionDate = rawDate.isNotEmpty
        ? parseStatementDate(rawDate)
        : null;
    if (mapping.dateColumn == null) {
      reasons.add('date_column_unmapped');
    } else if (transactionDate == null) {
      reasons.add(rawDate.isEmpty ? 'missing_date' : 'invalid_date');
    }

    final rawPostingDate = cellAt(rawRow, mapping.postingDateColumn);
    final postingDate = rawPostingDate.isNotEmpty
        ? parseStatementDate(rawPostingDate)
        : null;

    // Text fields
    final rawDescription = cellAt(rawRow, mapping.descriptionColumn);
    final normalizedDesc = normalizeDescription(rawDescription);
    final refRaw = cellAt(rawRow, mapping.referenceColumn);
    final referenceId = refRaw.isEmpty ? null : refRaw;
    final cpRaw = cellAt(rawRow, mapping.counterpartyColumn);
    final counterparty = cpRaw.isEmpty ? null : cpRaw;

    // Amounts & direction
    int? creditMinor;
    int? debitMinor;
    final amountTextsForCurrency = <String>[];

    final hasCreditDebitCols =
        mapping.creditColumn != null || mapping.debitColumn != null;

    if (hasCreditDebitCols) {
      final creditRaw = cellAt(rawRow, mapping.creditColumn);
      final debitRaw = cellAt(rawRow, mapping.debitColumn);
      if (creditRaw.isNotEmpty) amountTextsForCurrency.add(creditRaw);
      if (debitRaw.isNotEmpty) amountTextsForCurrency.add(debitRaw);

      final creditDetail = creditRaw.isEmpty
          ? null
          : _parseAmountDetail(
              creditRaw,
              decimalSeparator: mapping.decimalSeparator,
            );
      final debitDetail = debitRaw.isEmpty
          ? null
          : _parseAmountDetail(
              debitRaw,
              decimalSeparator: mapping.decimalSeparator,
            );

      final creditUnparseable =
          creditRaw.isNotEmpty &&
          creditDetail == null &&
          creditRaw != '-' &&
          creditRaw != '--' &&
          creditRaw != '—';
      final debitUnparseable =
          debitRaw.isNotEmpty &&
          debitDetail == null &&
          debitRaw != '-' &&
          debitRaw != '--' &&
          debitRaw != '—';

      if (creditUnparseable || debitUnparseable) {
        reasons.add('unparseable_amount');
      }

      if (creditDetail != null && creditDetail.minor != 0) {
        if (creditDetail.minor < 0) {
          reasons.add('negative_credit_amount');
          creditMinor = creditDetail.minor;
        } else {
          creditMinor = creditDetail.minor;
        }
      }
      if (debitDetail != null && debitDetail.minor != 0) {
        debitMinor = debitDetail.minor.abs();
      }

      if ((creditMinor ?? 0) > 0 && (debitMinor ?? 0) > 0) {
        reasons.add('both_credit_and_debit_present');
      } else if ((creditMinor == null || creditMinor == 0) &&
          (debitMinor == null || debitMinor == 0)) {
        if (!creditUnparseable && !debitUnparseable) {
          reasons.add('missing_or_zero_amount');
        }
      }
    } else if (mapping.signedAmountColumn != null) {
      final signedRaw = cellAt(rawRow, mapping.signedAmountColumn);
      if (signedRaw.isNotEmpty) amountTextsForCurrency.add(signedRaw);

      if (signedRaw.isEmpty) {
        reasons.add('missing_amount');
      } else {
        final detail = _parseAmountDetail(
          signedRaw,
          decimalSeparator: mapping.decimalSeparator,
        );
        if (detail == null) {
          reasons.add('unparseable_amount');
        } else if (detail.minor == 0) {
          creditMinor = 0;
          debitMinor = 0;
          reasons.add('zero_amount');
        } else {
          final absMinor = detail.minor.abs();
          final dirRaw = cellAt(rawRow, mapping.directionColumn);
          final dir = mapping.directionColumn != null
              ? parseDirectionToken(dirRaw)
              : 0;

          if (mapping.directionColumn != null) {
            if (dir == 0) {
              reasons.add('missing_or_ambiguous_direction');
              if (detail.minor < 0) {
                debitMinor = absMinor;
              }
            } else if (dir < 0) {
              if (detail.isPositiveMarker) {
                reasons.add('conflicting_direction_and_sign');
              } else {
                debitMinor = absMinor;
              }
            } else {
              if (detail.isNegativeMarker) {
                reasons.add('conflicting_direction_and_sign');
              } else {
                creditMinor = absMinor;
              }
            }
          } else {
            if (detail.isNegativeMarker) {
              debitMinor = absMinor;
            } else if (detail.isPositiveMarker || signedColHasAnySign) {
              creditMinor = absMinor;
            } else {
              // Unsigned positive in a column with no signs anywhere.
              reasons.add('ambiguous_direction');
            }
          }
        }
      }
    } else {
      reasons.add('amount_column_unmapped');
    }

    // Running balance
    final balanceRaw = cellAt(rawRow, mapping.runningBalanceColumn);
    final runningBalanceMinor = balanceRaw.isEmpty
        ? null
        : parseSignedMinor(
            balanceRaw,
            decimalSeparator: mapping.decimalSeparator,
          );

    // Currency resolution (never silently guesses).
    CurrencyCode? rowCurrency;
    final currCell = cellAt(rawRow, mapping.currencyColumn);
    if (currCell.isNotEmpty) {
      rowCurrency = detectCurrencyCode(currCell);
      if (rowCurrency == null) {
        reasons.add('ambiguous_or_unsupported_currency');
      }
    } else if (amountTextsForCurrency.isNotEmpty) {
      final detected = amountTextsForCurrency
          .map(detectCurrencyCode)
          .whereType<CurrencyCode>()
          .toSet();
      if (detected.length == 1) {
        rowCurrency = detected.first;
      } else if (detected.length > 1) {
        reasons.add('ambiguous_currency');
      } else {
        rowCurrency = sectionCurrency;
      }
    } else {
      rowCurrency = sectionCurrency;
    }

    if (rowCurrency == null &&
        !reasons.contains('ambiguous_currency') &&
        !reasons.contains('ambiguous_or_unsupported_currency')) {
      reasons.add('missing_currency');
    }

    result.add(
      ParsedStatementRow(
        rowIndex: rowIndex,
        transactionDate: transactionDate,
        postingDate: postingDate,
        rawDescription: rawDescription,
        normalizedDescription: normalizedDesc,
        referenceId: referenceId,
        counterparty: counterparty,
        creditMinor: creditMinor,
        debitMinor: debitMinor,
        currency: rowCurrency,
        runningBalanceMinor: runningBalanceMinor,
        rawCells: rawCells,
        isUncertain: reasons.isNotEmpty,
        uncertaintyReason: reasons.isEmpty ? null : reasons.join('; '),
      ),
    );
  }

  return result;
}

/// Extracted metadata from statement header/footer/preamble text.
class ExtractedSectionMetadata {
  const ExtractedSectionMetadata({
    this.accountIdentifier,
    this.currency,
    this.periodStart,
    this.periodEnd,
    this.reportedOpeningBalanceMinor,
    this.reportedClosingBalanceMinor,
  });

  final String? accountIdentifier;
  final CurrencyCode? currency;
  final DateTime? periodStart;
  final DateTime? periodEnd;
  final int? reportedOpeningBalanceMinor;
  final int? reportedClosingBalanceMinor;
}

final RegExp _dateRangeRegex = RegExp(
  r'(\d{1,2}[./\-]\d{1,2}[./\-]\d{4}|\d{4}[./\-]\d{1,2}[./\-]\d{1,2})\s*[\-–—]\s*(\d{1,2}[./\-]\d{1,2}[./\-]\d{4}|\d{4}[./\-]\d{1,2}[./\-]\d{1,2})',
);
final RegExp _inlineAmountRegex = RegExp(
  r'[+\-−(]?(?:\d{1,3}(?:[.,]\d{3})+|\d+)(?:[.,]\d{1,2})?[)\-+]?(?:\s*(?:TL|TRY|USD|₺|\$|B|A|DR|CR|BORÇ|BORC|ALACAK))?',
  caseSensitive: false,
);

/// Extracts account identifier, currency, period range, and opening/closing
/// balance from table preamble/footer rows.
ExtractedSectionMetadata extractSectionMetadata(
  List<List<String>> rows, {
  CurrencyCode? fallbackCurrency,
}) {
  String? accountId;
  CurrencyCode? currency;
  DateTime? periodStart;
  DateTime? periodEnd;
  int? openingMinor;
  int? closingMinor;

  final combinedText = rows.map((r) => r.join(' ')).join('\n');
  accountId = extractAccountIdentifier(combinedText);
  currency = detectCurrencyCode(combinedText) ?? fallbackCurrency;

  for (final row in rows) {
    final joined = row.join(' ').trim();
    if (joined.isEmpty) continue;
    final folded = foldForMatch(joined);

    if (periodStart == null && periodEnd == null) {
      final range = _dateRangeRegex.firstMatch(joined);
      if (range != null) {
        final s = parseStatementDate(range.group(1)!);
        final e = parseStatementDate(range.group(2)!);
        if (s != null && e != null) {
          periodStart = s;
          periodEnd = e;
        }
      }
    }

    if (openingMinor == null && _isOpeningBalanceLabel(folded)) {
      openingMinor = _extractBalanceFromRow(row);
    }
    if (closingMinor == null && _isClosingBalanceLabel(folded)) {
      closingMinor = _extractBalanceFromRow(row);
    }
  }

  return ExtractedSectionMetadata(
    accountIdentifier: accountId,
    currency: currency,
    periodStart: periodStart,
    periodEnd: periodEnd,
    reportedOpeningBalanceMinor: openingMinor,
    reportedClosingBalanceMinor: closingMinor,
  );
}

bool _isOpeningBalanceLabel(String folded) {
  return folded.contains('devir') ||
      folded.contains('acilis bakiye') ||
      folded.contains('onceki bakiye') ||
      folded.contains('baslangic bakiye') ||
      folded.contains('opening balance') ||
      folded.contains('beginning balance') ||
      folded.contains('brought forward') ||
      folded.contains('الرصيد الافتتاحي');
}

bool _isClosingBalanceLabel(String folded) {
  return folded.contains('kapanis bakiye') ||
      folded.contains('donem sonu bakiye') ||
      folded.contains('guncel bakiye') ||
      folded.contains('son bakiye') ||
      folded.contains('closing balance') ||
      folded.contains('ending balance') ||
      folded.contains('carried forward') ||
      folded.contains('الرصيد الختامي');
}

int? _extractBalanceFromRow(List<String> row) {
  // Prefer dedicated numeric cells from right to left.
  for (var i = row.length - 1; i >= 0; i--) {
    final cell = row[i].trim();
    if (cell.isEmpty) continue;
    final parsed = parseSignedMinor(cell);
    if (parsed != null) return parsed;
  }
  // Fallback: last amount-like token in the joined row.
  final joined = row.join(' ');
  final matches = _inlineAmountRegex.allMatches(joined).toList();
  for (var i = matches.length - 1; i >= 0; i--) {
    final token = matches[i].group(0)!.trim();
    final parsed = parseSignedMinor(token);
    if (parsed != null) return parsed;
  }
  return null;
}

/// True if a table row represents a pure summary/opening/closing balance line
/// rather than a transaction entry.
bool isSummaryOrBalanceRow(List<String> row) {
  final nonEmpty = row.map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
  if (nonEmpty.isEmpty) return true;
  final joined = foldForMatch(nonEmpty.join(' '));
  if (joined.isEmpty) return true;

  if (joined.startsWith('toplam') ||
      joined.startsWith('genel toplam') ||
      joined.startsWith('ara toplam') ||
      joined.startsWith('total') ||
      joined.startsWith('sub total') ||
      joined.startsWith('subtotal') ||
      joined.startsWith('المجموع')) {
    return true;
  }

  // Check if any cell starts with an explicit opening/closing balance label.
  for (final cell in nonEmpty) {
    final c = foldForMatch(cell);
    if (c == 'devir' ||
        c.startsWith('devir ') ||
        c.startsWith('devreden bakiye') ||
        c.startsWith('acilis bakiye') ||
        c.startsWith('onceki bakiye') ||
        c.startsWith('baslangic bakiye') ||
        c.startsWith('kapanis bakiye') ||
        c.startsWith('donem sonu bakiye') ||
        c.startsWith('donem basi bakiye') ||
        c.startsWith('guncel bakiye') ||
        c.startsWith('son bakiye') ||
        c.startsWith('opening balance') ||
        c.startsWith('beginning balance') ||
        c.startsWith('closing balance') ||
        c.startsWith('ending balance') ||
        c.startsWith('brought forward') ||
        c.startsWith('carried forward') ||
        c.startsWith('الرصيد الافتتاحي') ||
        c.startsWith('الرصيد الختامي')) {
      return true;
    }
  }

  // Short metadata-only balance lines (1–2 non-empty cells).
  if (nonEmpty.length <= 2 &&
      (_isOpeningBalanceLabel(joined) || _isClosingBalanceLabel(joined))) {
    return true;
  }

  // Ziraat/bank footer total pairs such as "Borç:-124.053,36" | "Alacak:125.532,16".
  final firstNonEmptyDate = parseStatementDate(nonEmpty.first);
  if (firstNonEmptyDate == null &&
      nonEmpty.every((cell) {
        final c = foldForMatch(cell);
        return c.startsWith('borc:') ||
            c.startsWith('borc :') ||
            c.startsWith('alacak:') ||
            c.startsWith('alacak :') ||
            c.startsWith('toplam:') ||
            c.startsWith('toplam :');
      })) {
    return true;
  }

  // Bank legal disclaimer / address footer lines (no leading date, <= 2 cells).
  if (nonEmpty.length <= 2 && firstNonEmptyDate == null) {
    if (joined.contains('taraflar arasinda') ||
        joined.contains('kesin ve aksi ileri surulemez delil') ||
        joined.startsWith('merkez:') ||
        joined.startsWith('ticaret sicil no:') ||
        joined.startsWith('mersis no:') ||
        joined.startsWith('www.ziraatbank.com.tr')) {
      return true;
    }
  }
  return false;
}

/// Auto-detects column mapping from header cell labels in Turkish, Arabic, or English.
ColumnMappingConfig inferColumnMapping(
  List<String> headers, {
  int headerRowIndex = 0,
  CurrencyCode? defaultCurrency,
}) {
  int? dateCol;
  int? postingDateCol;
  int? descCol;
  int? refCol;
  int? counterpartyCol;
  int? creditCol;
  int? debitCol;
  int? signedCol;
  int? directionCol;
  int? currencyCol;
  int? balanceCol;

  for (var i = 0; i < headers.length; i++) {
    final h = foldForMatch(headers[i]);
    if (h.isEmpty) continue;

    if (postingDateCol == null &&
        (h.contains('valor') ||
            h.contains('valör') ||
            h.contains('value date') ||
            h.contains('posting date') ||
            h.contains('muhasebe tarih'))) {
      postingDateCol = i;
      continue;
    }

    if (dateCol == null &&
        (h == 'tarih' ||
            h.contains('islem tarih') ||
            h.contains('hareket tarih') ||
            h.contains('date') ||
            h.contains('التاريخ') ||
            h.contains('تاريخ'))) {
      dateCol = i;
      continue;
    }

    if (balanceCol == null &&
        (h.contains('bakiye') ||
            h.contains('balance') ||
            h.contains('الرصيد'))) {
      balanceCol = i;
      continue;
    }

    if (creditCol == null &&
        (h.contains('alacak') ||
            h.contains('credit') ||
            h == 'giris' ||
            h.contains('giris tutar') ||
            h.contains('yatirilan') ||
            h.contains('gelen tutar') ||
            h.contains('ايداع') ||
            h.contains('إيداع') ||
            h.contains('دائن'))) {
      creditCol = i;
      continue;
    }

    if (debitCol == null &&
        (h.contains('borc') ||
            h.contains('debit') ||
            h == 'cikis' ||
            h.contains('cikis tutar') ||
            h.contains('cekilen') ||
            h.contains('giden tutar') ||
            h.contains('سحب') ||
            h.contains('مدين'))) {
      debitCol = i;
      continue;
    }

    if (directionCol == null &&
        (h == 'tip' ||
            h == 'yon' ||
            h.contains('borc/alacak') ||
            h.contains('borc / alacak') ||
            h.contains('b/a') ||
            h.contains('dr/cr') ||
            h.contains('islem yonu') ||
            h.contains('islem tipi') ||
            h == 'direction' ||
            h == 'type' ||
            h.contains('النوع'))) {
      directionCol = i;
      continue;
    }

    if (signedCol == null &&
        (h.contains('tutar') ||
            h.contains('amount') ||
            h.contains('miktar') ||
            h.contains('المبلغ'))) {
      signedCol = i;
      continue;
    }

    if (currencyCol == null &&
        (h.contains('doviz') ||
            h.contains('para birim') ||
            h.contains('currency') ||
            h == 'pb' ||
            h == 'ccy' ||
            h.contains('العملة'))) {
      currencyCol = i;
      continue;
    }

    if (refCol == null &&
        (h.contains('referans') ||
            h == 'ref' ||
            h.contains('ref no') ||
            h.contains('dekont') ||
            h.contains('fis no') ||
            h.contains('islem no') ||
            h.contains('belge no') ||
            h.contains('makbuz') ||
            h.contains('reference') ||
            h.contains('المرجع'))) {
      refCol = i;
      continue;
    }

    if (counterpartyCol == null &&
        (h.contains('karsi taraf') ||
            h.contains('alici') ||
            h.contains('gonderen') ||
            h.contains('counterparty') ||
            h.contains('beneficiary') ||
            h.contains('merchant') ||
            h.contains('isyeri') ||
            h.contains('الطرف الآخر'))) {
      counterpartyCol = i;
      continue;
    }

    if (descCol == null &&
        (h.contains('aciklama') ||
            h.contains('detay') ||
            h.contains('description') ||
            h.contains('narration') ||
            h.contains('memo') ||
            h.contains('particular') ||
            h.contains('الوصف') ||
            h.contains('البيان') ||
            h.contains('تفاصيل'))) {
      descCol = i;
      continue;
    }
  }

  return ColumnMappingConfig(
    dateColumn: dateCol,
    postingDateColumn: postingDateCol,
    descriptionColumn: descCol,
    referenceColumn: refCol,
    counterpartyColumn: counterpartyCol,
    creditColumn: creditCol,
    debitColumn: debitCol,
    signedAmountColumn: signedCol,
    directionColumn: directionCol,
    currencyColumn: currencyCol,
    runningBalanceColumn: balanceCol,
    headerRowIndex: headerRowIndex,
    defaultCurrency: defaultCurrency,
  );
}

/// Scores how strongly a row looks like a statement table header.
int scoreHeaderRow(List<String> row) {
  final nonEmpty = row.where((c) => c.trim().isNotEmpty).toList();
  if (nonEmpty.length < 2) return 0;

  final mapping = inferColumnMapping(row);
  var score = 0;
  if (mapping.dateColumn != null) score += 3;
  if (mapping.postingDateColumn != null) score += 1;
  if (mapping.descriptionColumn != null) score += 3;
  if (mapping.creditColumn != null) score += 2;
  if (mapping.debitColumn != null) score += 2;
  if (mapping.signedAmountColumn != null) score += 3;
  if (mapping.runningBalanceColumn != null) score += 2;
  if (mapping.referenceColumn != null) score += 2;
  if (mapping.currencyColumn != null) score += 1;
  if (mapping.counterpartyColumn != null) score += 1;
  return score;
}

/// Finds the best header row index within [rows] (searching top [maxScan]).
int findHeaderRowIndex(List<List<String>> rows, {int maxScan = 35}) {
  var bestIdx = 0;
  var bestScore = 0;
  final limit = rows.length < maxScan ? rows.length : maxScan;
  for (var i = 0; i < limit; i++) {
    final s = scoreHeaderRow(rows[i]);
    if (s > bestScore) {
      bestScore = s;
      bestIdx = i;
    }
  }
  return bestScore >= 4 ? bestIdx : 0;
}

/// Splits a multi-account table into distinct account row blocks whenever a
/// new `Hesap No:` / `IBAN:` metadata line introduces another section.
List<List<List<String>>> splitMultiAccountTable(List<List<String>> rows) {
  if (rows.isEmpty) return const [];

  final starts = <int>[];
  var seenHeader = false;
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    if (scoreHeaderRow(row) >= 5) {
      seenHeader = true;
      continue;
    }
    if (!seenHeader) continue;

    final joined = row.join(' ').trim();
    final folded = foldForMatch(joined);
    final isNewAccountMarker =
        (folded.contains('hesap no') ||
            folded.contains('hesap num') ||
            folded.contains('iban') ||
            folded.contains('account no') ||
            folded.contains('account number')) &&
        extractAccountIdentifier(joined) != null;

    if (isNewAccountMarker) {
      // Only treat as a new section if there's non-trivial data before it.
      if (starts.isEmpty || i - starts.last > 2) {
        starts.add(i);
      }
    }
  }

  if (starts.isEmpty) return [rows];

  final blocks = <List<List<String>>>[];
  var start = 0;
  for (final splitAt in starts) {
    final block = rows.sublist(start, splitAt);
    if (block.any((r) => r.any((c) => c.trim().isNotEmpty))) {
      blocks.add(block);
    }
    start = splitAt;
  }
  final tail = rows.sublist(start);
  if (tail.any((r) => r.any((c) => c.trim().isNotEmpty))) {
    blocks.add(tail);
  }
  return blocks.isEmpty ? [rows] : blocks;
}

/// Builds a [ParsedStatementSection] from a raw table block (preamble + header + data + footer).
ParsedStatementSection buildSectionFromBlock({
  required List<List<String>> blockRows,
  String? sectionLabel,
  ColumnMappingConfig? explicitMapping,
  CurrencyCode? fallbackCurrency,
}) {
  if (blockRows.isEmpty) {
    return ParsedStatementSection(
      sectionLabel: sectionLabel,
      headers: const [],
      rawDataRows: const [],
      rows: const [],
    );
  }

  final headerIdx =
      explicitMapping != null &&
          explicitMapping.headerRowIndex >= 0 &&
          explicitMapping.headerRowIndex < blockRows.length
      ? explicitMapping.headerRowIndex
      : findHeaderRowIndex(blockRows);

  final preamble = headerIdx > 0
      ? blockRows.sublist(0, headerIdx)
      : <List<String>>[];
  final headers = blockRows[headerIdx];
  final candidateBody = headerIdx + 1 < blockRows.length
      ? blockRows.sublist(headerIdx + 1)
      : <List<String>>[];

  final dataRows = <List<String>>[];
  final footerRows = <List<String>>[];
  for (final row in candidateBody) {
    // Capture footer/balance rows separately while preserving real data rows.
    if (isSummaryOrBalanceRow(row)) {
      footerRows.add(row);
      continue;
    }
    dataRows.add(row);
  }

  final metaRows = <List<String>>[...preamble, ...footerRows];
  final meta = extractSectionMetadata(
    metaRows,
    fallbackCurrency: fallbackCurrency,
  );

  final mapping =
      explicitMapping ??
      inferColumnMapping(
        headers,
        headerRowIndex: headerIdx,
        defaultCurrency: meta.currency,
      );

  final effectiveCurrency = mapping.defaultCurrency ?? meta.currency;
  final sectionText = metaRows.map((r) => r.join(' ')).join('\n');

  final rows = buildRowsFromRawTable(
    headers: headers,
    rawDataRows: dataRows,
    mapping: mapping,
    defaultCurrency: effectiveCurrency,
    sectionText: sectionText,
  );

  DateTime? periodStart = meta.periodStart;
  DateTime? periodEnd = meta.periodEnd;
  if (periodStart == null || periodEnd == null) {
    final dates =
        rows.map((r) => r.transactionDate).whereType<DateTime>().toList()
          ..sort();
    if (dates.isNotEmpty) {
      periodStart ??= dates.first;
      periodEnd ??= dates.last;
    }
  }

  final warnings = <String>[];
  if (mapping.dateColumn == null) warnings.add('date_column_not_detected');
  if (mapping.creditColumn == null &&
      mapping.debitColumn == null &&
      mapping.signedAmountColumn == null) {
    warnings.add('amount_column_not_detected');
  }
  if (effectiveCurrency == null && rows.any((r) => r.currency == null)) {
    warnings.add('currency_not_detected');
  }

  // Running-balance chain validation & optional opening/closing inference.
  int? reportedOpening = meta.reportedOpeningBalanceMinor;
  int? reportedClosing = meta.reportedClosingBalanceMinor;
  String openingProvenance = 'unavailable';
  DateTime? inferredOpeningDate;
  var chainMismatchCount = 0;

  final chainRows = rows
      .where(
        (r) =>
            r.runningBalanceMinor != null &&
            ((r.creditMinor ?? 0) > 0 || (r.debitMinor ?? 0) > 0),
      )
      .toList();

  if (chainRows.length >= 2) {
    final firstDate = chainRows.first.transactionDate;
    final lastDate = chainRows.last.transactionDate;
    bool newestFirst;
    if (firstDate != null && lastDate != null && firstDate != lastDate) {
      newestFirst = firstDate.isAfter(lastDate);
    } else {
      final nfMismatches = _countChainMismatches(chainRows, newestFirst: true);
      final ofMismatches = _countChainMismatches(chainRows, newestFirst: false);
      newestFirst = nfMismatches <= ofMismatches;
    }

    chainMismatchCount = _countChainMismatches(
      chainRows,
      newestFirst: newestFirst,
    );

    if (reportedOpening == null && reportedClosing == null) {
      final newestRow = newestFirst ? chainRows.first : chainRows.last;
      final oldestRow = newestFirst ? chainRows.last : chainRows.first;
      final oldestDelta =
          (oldestRow.creditMinor ?? 0) - (oldestRow.debitMinor ?? 0);
      reportedClosing = newestRow.runningBalanceMinor;
      reportedOpening = oldestRow.runningBalanceMinor! - oldestDelta;
      openingProvenance = 'inferred_from_oldest_row';
      inferredOpeningDate = oldestRow.transactionDate;
    } else if (reportedOpening != null) {
      openingProvenance = 'explicit_statement';
    }
  } else if (reportedOpening != null) {
    openingProvenance = 'explicit_statement';
  }

  if (chainMismatchCount > 0) {
    warnings.add('running_balance_chain_mismatch:$chainMismatchCount');
  }

  return ParsedStatementSection(
    sectionLabel: sectionLabel ?? meta.accountIdentifier,
    detectedAccountIdentifier: meta.accountIdentifier,
    detectedCurrency: effectiveCurrency,
    periodStart: periodStart,
    periodEnd: periodEnd,
    reportedOpeningBalanceMinor: reportedOpening,
    reportedClosingBalanceMinor: reportedClosing,
    openingBalanceProvenance: openingProvenance,
    inferredOpeningBalanceDate: inferredOpeningDate,
    chainMismatchCount: chainMismatchCount,
    headers: headers,
    rawDataRows: dataRows,
    rows: rows,
    columnMapping: mapping,
    warnings: warnings,
  );
}

int _countChainMismatches(
  List<ParsedStatementRow> rows, {
  required bool newestFirst,
}) {
  var mismatches = 0;
  for (var i = 0; i < rows.length - 1; i++) {
    if (newestFirst) {
      final newer = rows[i];
      final older = rows[i + 1];
      final newerSigned = (newer.creditMinor ?? 0) - (newer.debitMinor ?? 0);
      if (older.runningBalanceMinor! + newerSigned !=
          newer.runningBalanceMinor!) {
        mismatches++;
      }
    } else {
      final prev = rows[i];
      final curr = rows[i + 1];
      final currSigned = (curr.creditMinor ?? 0) - (curr.debitMinor ?? 0);
      if (prev.runningBalanceMinor! + currSigned != curr.runningBalanceMinor!) {
        mismatches++;
      }
    }
  }
  return mismatches;
}
