import 'package:intl/intl.dart';

/// Supported currencies in WhatMash.
/// Strictly limited to Turkish Lira (TRY) and US Dollar (USD).
enum CurrencyCode {
  tryCurrency('TRY', '₺', 'TRY', 'Türk Lirası', 'الليرة التركية'),
  usd('USD', r'$', 'USD', 'US Dollar', 'الدولار الأمريكي');

  const CurrencyCode(
    this.code,
    this.symbol,
    this.isoCode,
    this.nameTr,
    this.nameAr,
  );

  final String code;
  final String symbol;
  final String isoCode;
  final String nameTr;
  final String nameAr;

  static CurrencyCode fromCode(String value) {
    final normalized = value.trim().toUpperCase();
    switch (normalized) {
      case 'TRY':
      case 'TL':
      case '₺':
        return CurrencyCode.tryCurrency;
      case 'USD':
      case r'$':
        return CurrencyCode.usd;
      default:
        throw ArgumentError.value(
          value,
          'currency',
          'Unsupported currency code',
        );
    }
  }

  static CurrencyCode? tryParse(String? value) {
    if (value == null) return null;
    try {
      return fromCode(value);
    } catch (_) {
      return null;
    }
  }

  String localizedName(String localeCode) =>
      localeCode == 'tr' ? nameTr : nameAr;
}

/// Machine-readable reason why [MoneyFormatter.parseDetailed] rejected an input.
enum MoneyParseError {
  empty,
  invalidCharacters,
  ambiguousSeparator,
  excessPrecision,
  invalidGrouping,
  negativeNotAllowed,
  overflow,
}

/// Structured result of strict locale-aware money parsing into exact minor units.
class MoneyParseResult {
  const MoneyParseResult({this.amountMinor, this.error});

  final int? amountMinor;
  final MoneyParseError? error;

  bool get isValid => amountMinor != null;
}

/// Exact integer minor-unit formatting & parsing helpers.
/// 100 minor units == 1.00 major unit (kuruş / cents).
class MoneyFormatter {
  MoneyFormatter._();

  static final NumberFormat _enGroupedInt = NumberFormat('#,##0', 'en_US');
  static final RegExp _currencyCodePattern = RegExp(
    r'\b(TRY|TL|USD)\b',
    caseSensitive: false,
  );
  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _allowedCharsPattern = RegExp(r'^[0-9.,]+$');
  static final RegExp _dotThousandsPattern = RegExp(
    r'^[1-9]\d{0,2}(?:\.\d{3})+$',
  );
  static final RegExp _commaThousandsPattern = RegExp(
    r'^[1-9]\d{0,2}(?:,\d{3})+$',
  );
  static final RegExp _singleDotThousandsPattern = RegExp(
    r'^[1-9]\d{0,2}\.\d{3}$',
  );
  static final RegExp _singleCommaThousandsPattern = RegExp(
    r'^[1-9]\d{0,2},\d{3}$',
  );
  static final RegExp _digitsOnlyPattern = RegExp(r'^[0-9]+$');

  /// Maximum whole major units allowed so `whole * 100 + fracMinor` never
  /// overflows safe integer bounds (90 trillion major units = 9e15 minor units,
  /// safely below both signed 64-bit int max and IEEE-754 MAX_SAFE_INTEGER).
  static const int _maxWholeMajorUnits = 90000000000000;

  /// Formats [amountMinor] as e.g. `₺35,400.00` or `$1,250.00` (always LTR-safe).
  /// Uses pure integer formatting for [major] and [minor] so large values never
  /// lose precision through IEEE-754 double conversion.
  static String format(
    int amountMinor,
    CurrencyCode currency, {
    bool showSign = false,
    bool showCode = false,
  }) {
    final isNegative = amountMinor < 0;
    final absMinor = amountMinor.abs();
    final major = absMinor ~/ 100;
    final minor = absMinor % 100;
    final formattedNum =
        '${_enGroupedInt.format(major)}.${minor.toString().padLeft(2, '0')}';

    final prefix = isNegative ? '-' : (showSign && amountMinor > 0 ? '+' : '');
    final base = '$prefix${currency.symbol}$formattedNum';
    if (showCode) {
      return '$base ${currency.code}';
    }
    return base;
  }

  /// Formats a numeric input string (for pre-filling form fields), e.g. `1250.50`.
  static String formatForInput(int amountMinor) {
    final isNegative = amountMinor < 0;
    final absMinor = amountMinor.abs();
    final major = absMinor ~/ 100;
    final minor = absMinor % 100;
    final sign = isNegative ? '-' : '';
    return '$sign$major.${minor.toString().padLeft(2, '0')}';
  }

  /// Strict locale-aware parser returning either exact integer minor units or
  /// a structured [MoneyParseError]. Uses integer arithmetic only — never
  /// floating-point multiplication or rounding.
  ///
  /// ### Locale-Aware Money Parsing Policy
  /// 1. **Digit & separator normalization**: Converts Arabic-Indic (`٠-٩`) and
  ///    Persian (`۰-۹`) digits to ASCII `0-9`, Arabic decimal (`٫`) to `.`, and
  ///    Arabic thousands (`٬`) to `,`.
  /// 2. **Currency & whitespace stripping**: Removes `₺`, `$`, word-boundary
  ///    case-insensitive `TRY`, `TL`, `USD`, and all whitespace. Empty result
  ///    fails with [MoneyParseError.empty].
  /// 3. **Sign handling**: Accepts at most one leading `+` or `-`. Rejects
  ///    leading `-` with [MoneyParseError.negativeNotAllowed] when
  ///    [allowNegative] is `false`. Repeated (`--`, `+-`) or internal signs fail
  ///    with [MoneyParseError.invalidCharacters].
  /// 4. **Character allow-list**: Only `[0-9.,]+` remain allowed; anything else
  ///    fails with [MoneyParseError.invalidCharacters].
  /// 5. **Separator disambiguation & grouping validation**:
  ///    - **Both `.` and `,` present**: The rightmost separator is treated as
  ///      the decimal separator (must occur exactly once) and the leftmost as
  ///      the thousands separator. The integer part must match strict 3-digit
  ///      grouping (`^\d{1,3}(?:<sep>\d{3})+$`), else
  ///      [MoneyParseError.invalidGrouping]. Trailing decimal separator fails
  ///      with [MoneyParseError.invalidGrouping].
  ///    - **Multiple occurrences of a single separator** (e.g. `1,234,567` or
  ///      `1.234.567`): Validated as strict 3-digit thousands grouping
  ///      (`^\d{1,3}(?:<sep>\d{3})+$`). Otherwise (e.g. `12.34.56`) fails with
  ///      [MoneyParseError.invalidGrouping].
  ///    - **Single `,` or single `.`**:
  ///      - `0` digits after separator (e.g. `100.`, `100,`) ->
  ///        [MoneyParseError.invalidGrouping].
  ///      - `1–2` digits after separator (e.g. `1250,50`, `28.5`) -> decimal
  ///        separator.
  ///      - `3` digits after separator with `1–3` digits before (e.g. `1.250`,
  ///        `12,345`) -> **ambiguous**: fails with
  ///        [MoneyParseError.ambiguousSeparator] unless
  ///        [allowAmbiguousThousands] is `true` (in which case it is treated as
  ///        thousands separator producing integer major units).
  ///      - `3` digits after separator with `0` or `>3` digits before (e.g.
  ///        `.123`, `1234.567`) or `>3` digits after separator (e.g. `12.3456`)
  ///        -> fails with [MoneyParseError.excessPrecision] unless
  ///        [allowRounding] is `true` (half-up integer rounding on the 3rd
  ///        fractional digit).
  /// 6. **Precision & overflow**: Fractional parts longer than 2 digits fail
  ///    with [MoneyParseError.excessPrecision] unless [allowRounding] is `true`.
  ///    Whole major units exceeding [_maxWholeMajorUnits] or failing
  ///    `int.tryParse` fail with [MoneyParseError.overflow].
  static MoneyParseResult parseDetailed(
    String rawInput, {
    bool allowNegative = false,
    bool allowAmbiguousThousands = false,
    bool allowRounding = false,
  }) {
    var input = rawInput.trim();
    if (input.isEmpty) {
      return const MoneyParseResult(error: MoneyParseError.empty);
    }

    // 1. Normalize Arabic-Indic digits, Persian digits, and Arabic separators.
    const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
    const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
    final buffer = StringBuffer();
    for (final ch in input.split('')) {
      final ai = arabicDigits.indexOf(ch);
      final pi = persianDigits.indexOf(ch);
      if (ai >= 0) {
        buffer.write(ai);
      } else if (pi >= 0) {
        buffer.write(pi);
      } else if (ch == '٫') {
        buffer.write('.');
      } else if (ch == '٬') {
        buffer.write(',');
      } else {
        buffer.write(ch);
      }
    }
    input = buffer.toString();

    // 2. Strip supported currency symbols/codes and whitespace.
    input = input
        .replaceAll('₺', '')
        .replaceAll(r'$', '')
        .replaceAll(_currencyCodePattern, '')
        .replaceAll(_whitespacePattern, '')
        .trim();

    if (input.isEmpty) {
      return const MoneyParseResult(error: MoneyParseError.empty);
    }

    // 3. Handle at most one leading sign.
    var negative = false;
    if (input.startsWith('-')) {
      if (!allowNegative) {
        return const MoneyParseResult(
          error: MoneyParseError.negativeNotAllowed,
        );
      }
      negative = true;
      input = input.substring(1);
    } else if (input.startsWith('+')) {
      input = input.substring(1);
    }

    if (input.isEmpty) {
      return const MoneyParseResult(error: MoneyParseError.empty);
    }

    // 4. Reject any character outside digits, dot, and comma (also catches
    //    duplicate/internal signs like `--`, `+-`, `1-2`).
    if (!_allowedCharsPattern.hasMatch(input)) {
      return const MoneyParseResult(error: MoneyParseError.invalidCharacters);
    }

    // 5. Strict separator disambiguation and thousands-grouping validation.
    final dotCount = '.'.allMatches(input).length;
    final commaCount = ','.allMatches(input).length;
    final lastDot = input.lastIndexOf('.');
    final lastComma = input.lastIndexOf(',');

    String wholeStr;
    String fracStr = '';

    if (dotCount > 0 && commaCount > 0) {
      final decimalIsComma = lastComma > lastDot;
      final decCount = decimalIsComma ? commaCount : dotCount;
      final decIndex = decimalIsComma ? lastComma : lastDot;
      final groupPattern = decimalIsComma
          ? _dotThousandsPattern
          : _commaThousandsPattern;

      if (decCount != 1) {
        return const MoneyParseResult(error: MoneyParseError.invalidGrouping);
      }

      final rawWhole = input.substring(0, decIndex);
      final rawFrac = input.substring(decIndex + 1);
      if (rawFrac.isEmpty || !groupPattern.hasMatch(rawWhole)) {
        return const MoneyParseResult(error: MoneyParseError.invalidGrouping);
      }

      wholeStr = rawWhole.replaceAll(decimalIsComma ? '.' : ',', '');
      fracStr = rawFrac;
    } else if (commaCount > 1) {
      if (!_commaThousandsPattern.hasMatch(input)) {
        return const MoneyParseResult(error: MoneyParseError.invalidGrouping);
      }
      wholeStr = input.replaceAll(',', '');
    } else if (dotCount > 1) {
      if (!_dotThousandsPattern.hasMatch(input)) {
        return const MoneyParseResult(error: MoneyParseError.invalidGrouping);
      }
      wholeStr = input.replaceAll('.', '');
    } else if (commaCount == 1) {
      final afterComma = input.length - lastComma - 1;
      if (afterComma == 0) {
        return const MoneyParseResult(error: MoneyParseError.invalidGrouping);
      } else if (afterComma <= 2) {
        wholeStr = lastComma == 0 ? '0' : input.substring(0, lastComma);
        fracStr = input.substring(lastComma + 1);
      } else if (afterComma == 3 &&
          _singleCommaThousandsPattern.hasMatch(input)) {
        if (!allowAmbiguousThousands) {
          return const MoneyParseResult(
            error: MoneyParseError.ambiguousSeparator,
          );
        }
        wholeStr = input.replaceAll(',', '');
      } else {
        // Either afterComma > 3 or non-groupable 3-digit fraction (e.g. .123 / 1234,567).
        if (!allowRounding) {
          return const MoneyParseResult(error: MoneyParseError.excessPrecision);
        }
        wholeStr = lastComma == 0 ? '0' : input.substring(0, lastComma);
        fracStr = input.substring(lastComma + 1);
      }
    } else if (dotCount == 1) {
      final afterDot = input.length - lastDot - 1;
      if (afterDot == 0) {
        return const MoneyParseResult(error: MoneyParseError.invalidGrouping);
      } else if (afterDot <= 2) {
        wholeStr = lastDot == 0 ? '0' : input.substring(0, lastDot);
        fracStr = input.substring(lastDot + 1);
      } else if (afterDot == 3 && _singleDotThousandsPattern.hasMatch(input)) {
        if (!allowAmbiguousThousands) {
          return const MoneyParseResult(
            error: MoneyParseError.ambiguousSeparator,
          );
        }
        wholeStr = input.replaceAll('.', '');
      } else {
        if (!allowRounding) {
          return const MoneyParseResult(error: MoneyParseError.excessPrecision);
        }
        wholeStr = lastDot == 0 ? '0' : input.substring(0, lastDot);
        fracStr = input.substring(lastDot + 1);
      }
    } else {
      wholeStr = input;
    }

    // 6. Validate digits, overflow, and exact integer minor-unit conversion.
    if (!_digitsOnlyPattern.hasMatch(wholeStr)) {
      return const MoneyParseResult(error: MoneyParseError.invalidCharacters);
    }
    final whole = int.tryParse(wholeStr);
    if (whole == null || whole > _maxWholeMajorUnits) {
      return const MoneyParseResult(error: MoneyParseError.overflow);
    }

    var fracMinor = 0;
    if (fracStr.isNotEmpty) {
      if (!_digitsOnlyPattern.hasMatch(fracStr)) {
        return const MoneyParseResult(error: MoneyParseError.invalidCharacters);
      }
      if (fracStr.length == 1) {
        fracMinor = int.parse(fracStr) * 10;
      } else if (fracStr.length == 2) {
        fracMinor = int.parse(fracStr);
      } else {
        if (!allowRounding) {
          return const MoneyParseResult(error: MoneyParseError.excessPrecision);
        }
        final base = int.parse(fracStr.substring(0, 2));
        final roundDigit = int.parse(fracStr[2]);
        fracMinor = base + (roundDigit >= 5 ? 1 : 0);
      }
    }

    final total = whole * 100 + fracMinor;
    return MoneyParseResult(
      amountMinor: negative && total != 0 ? -total : total,
    );
  }

  /// Parses user-entered monetary strings strictly into exact integer minor
  /// units without floating-point arithmetic.
  ///
  /// Delegates directly to [parseDetailed] and returns `null` on any error.
  /// See [parseDetailed] for the full locale-aware parsing policy.
  static int? parseToMinor(
    String rawInput, {
    bool allowNegative = false,
    bool allowAmbiguousThousands = false,
    bool allowRounding = false,
  }) => parseDetailed(
    rawInput,
    allowNegative: allowNegative,
    allowAmbiguousThousands: allowAmbiguousThousands,
    allowRounding: allowRounding,
  ).amountMinor;
}

/// Strictly separated per-currency totals.
/// Never combines TRY and USD into a single misleading number.
class CurrencyTotals {
  const CurrencyTotals({this.tryMinor = 0, this.usdMinor = 0});

  final int tryMinor;
  final int usdMinor;

  int operator [](CurrencyCode currency) =>
      currency == CurrencyCode.tryCurrency ? tryMinor : usdMinor;

  Map<CurrencyCode, int> toMap() => {
    CurrencyCode.tryCurrency: tryMinor,
    CurrencyCode.usd: usdMinor,
  };

  CurrencyTotals add(CurrencyCode currency, int deltaMinor) {
    if (currency == CurrencyCode.tryCurrency) {
      return CurrencyTotals(
        tryMinor: tryMinor + deltaMinor,
        usdMinor: usdMinor,
      );
    }
    return CurrencyTotals(tryMinor: tryMinor, usdMinor: usdMinor + deltaMinor);
  }

  static CurrencyTotals fromMap(Map<CurrencyCode, int> map) => CurrencyTotals(
    tryMinor: map[CurrencyCode.tryCurrency] ?? 0,
    usdMinor: map[CurrencyCode.usd] ?? 0,
  );

  bool get isEmpty => tryMinor == 0 && usdMinor == 0;
}
