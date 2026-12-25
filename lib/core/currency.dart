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

/// Exact integer minor-unit formatting & parsing helpers.
/// 100 minor units == 1.00 major unit (kuruş / cents).
class MoneyFormatter {
  MoneyFormatter._();

  static final NumberFormat _enGrouped = NumberFormat('#,##0.00', 'en_US');

  /// Formats [amountMinor] as e.g. `₺35,400.00` or `$1,250.00` (always LTR-safe).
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
    final decimalValue = major + (minor / 100.0);
    final formattedNum = _enGrouped.format(decimalValue);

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

  /// Parses user-entered monetary strings cleanly into minor units without
  /// floating-point inaccuracy. Supports both `.` and `,` decimal separators
  /// as well as thousands separators like `1.250,50` or `1,250.50`.
  ///
  /// Returns `null` if the input cannot be parsed cleanly.
  static int? parseToMinor(String rawInput, {bool allowNegative = false}) {
    var input = rawInput.trim();
    if (input.isEmpty) return null;

    // Normalize Arabic-Indic digits if entered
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

    // Strip currency symbols and whitespace
    input = input
        .replaceAll('₺', '')
        .replaceAll(r'$', '')
        .replaceAll(RegExp(r'\b(TRY|TL|USD)\b', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), '')
        .trim();

    if (input.isEmpty) return null;

    var negative = false;
    if (input.startsWith('-')) {
      if (!allowNegative) return null;
      negative = true;
      input = input.substring(1);
    } else if (input.startsWith('+')) {
      input = input.substring(1);
    }

    if (input.isEmpty) return null;
    if (!RegExp(r'^[0-9.,]+$').hasMatch(input)) return null;

    final lastDot = input.lastIndexOf('.');
    final lastComma = input.lastIndexOf(',');
    String normalized;

    if (lastDot >= 0 && lastComma >= 0) {
      // Both present: the rightmost separator is the decimal separator.
      if (lastComma > lastDot) {
        normalized = input.replaceAll('.', '').replaceAll(',', '.');
      } else {
        normalized = input.replaceAll(',', '');
      }
    } else if (lastComma >= 0) {
      final occurrences = ','.allMatches(input).length;
      final afterComma = input.length - lastComma - 1;
      if (occurrences == 1 && afterComma <= 2) {
        normalized = input.replaceAll(',', '.');
      } else if (afterComma == 3) {
        // Likely thousands separator e.g. 1,250
        normalized = input.replaceAll(',', '');
      } else {
        return null;
      }
    } else if (lastDot >= 0) {
      final occurrences = '.'.allMatches(input).length;
      final afterDot = input.length - lastDot - 1;
      if (occurrences == 1 && afterDot <= 2) {
        normalized = input;
      } else if (afterDot == 3) {
        normalized = input.replaceAll('.', '');
      } else if (occurrences == 1 && afterDot > 2) {
        // Round to 2 decimals cleanly using integer rounding below.
        normalized = input;
      } else {
        return null;
      }
    } else {
      normalized = input;
    }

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

    final total = whole * 100 + fracMinor;
    return negative ? -total : total;
  }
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
